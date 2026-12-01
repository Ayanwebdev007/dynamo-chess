import 'dart:math';
import 'models.dart';
import 'board.dart';
import 'rules_engine.dart';

class AIEngine {
  static const int _infinity = 1000000;
  
  // Enhanced Piece Values
  static const Map<PieceType, int> _pieceValues = {
    PieceType.pawn: 100,
    PieceType.knight: 320,
    PieceType.bishop: 330,
    PieceType.rook: 500,
    PieceType.missile: 600, // Very powerful in Dynamo
    PieceType.queen: 900,
    PieceType.king: 20000,
  };

  // Piece-Square Tables (Simplified for 10x10)
  // Higher values encourage pieces to move to those squares
  static const List<List<int>> _pawnPST = [
    [0,  0,  0,  0,  0,  0,  0,  0,  0,  0],
    [50, 50, 50, 50, 50, 50, 50, 50, 50, 50],
    [10, 10, 20, 30, 30, 30, 30, 20, 10, 10],
    [5,  5, 10, 25, 25, 25, 25, 10,  5,  5],
    [0,  0,  0, 20, 20, 20, 20,  0,  0,  0],
    [5, -5,-10,  0,  0,  0,  0,-10, -5,  5],
    [5, 10, 10,-20,-20,-20,-20, 10, 10,  5],
    [0,  0,  0,  0,  0,  0,  0,  0,  0,  0],
    [0,  0,  0,  0,  0,  0,  0,  0,  0,  0],
    [0,  0,  0,  0,  0,  0,  0,  0,  0,  0],
  ];

  static DynamoBoard _cloneBoard(DynamoBoard board) {
    DynamoBoard clone = DynamoBoard();
    for (int y = 0; y < 10; y++) {
      for (int x = 0; x < 10; x++) {
        final p = board.grid[y][x];
        clone.grid[y][x] = p != null ? DynamoPiece(type: p.type, color: p.color) : null;
      }
    }
    return clone;
  }

  /// Main entry point for the AI to pick a move
  static Future<Move?> getBestMove(DynamoBoard board, PlayerColor aiColor, int depth, {MoveRecord? lastMove}) async {
    Move? bestMove;
    int bestValue = -_infinity - 100000;
    
    final allMoves = _getAllLegalMoves(board, aiColor, lastMove: lastMove);
    if (allMoves.isEmpty) return null;

    // Move Ordering: Evaluate captures first to improve pruning
    allMoves.sort((a, b) {
      final aTarget = board.getPiece(a.end);
      final bTarget = board.getPiece(b.end);
      if (aTarget != null && bTarget == null) return -1;
      if (aTarget == null && bTarget != null) return 1;
      return 0;
    });

    // Clone board so UI doesn't render simulated states
    DynamoBoard simBoard = _cloneBoard(board);

    List<Move> bestMoves = [];

    for (var move in allMoves) {
      final undo = _applySimMove(simBoard, move);
      
      // Calculate without async overhead to keep it blazing fast
      int boardValue = _minimax(simBoard, depth - 1, -_infinity, _infinity, false, aiColor);
      
      // Yield to UI thread ONLY at the top level to prevent freezing the clock
      await Future.delayed(Duration.zero);
      
      _revertSimMove(simBoard, move, undo);
      
      if (boardValue > bestValue) {
        bestValue = boardValue;
        bestMoves = [move];
      } else if (boardValue == bestValue) {
        bestMoves.add(move);
      }
    }
    
    if (bestMoves.isNotEmpty) {
      bestMove = bestMoves[Random().nextInt(bestMoves.length)];
    }
    
    return bestMove;
  }

  static ({DynamoPiece? moved, DynamoPiece? captured, Position? epPos, DynamoPiece? epPawn, Position? rookStart, Position? rookEnd, DynamoPiece? rook}) _applySimMove(
    DynamoBoard board,
    Move move,
  ) {
    final moved = board.getPiece(move.start);
    final captured = board.getPiece(move.end);
    Position? epPos;
    DynamoPiece? epPawn;
    Position? rookStart;
    Position? rookEnd;
    DynamoPiece? rook;

    if (moved != null && moved.type == PieceType.pawn && move.start.x != move.end.x && captured == null) {
      // En passant: remove opponent pawn on the same rank as start or adjacent
      for (int y = 0; y < 10; y++) {
        final candidate = board.getPiece(Position(move.end.x, y));
        if (candidate != null && candidate.type == PieceType.pawn && candidate.color != moved.color) {
          if ((y - move.start.y).abs() <= 2) {
            epPos = Position(move.end.x, y);
            epPawn = candidate;
            board.setPiece(epPos, null);
            break;
          }
        }
      }
    } else if (moved != null && moved.type == PieceType.king && (move.end.x - move.start.x).abs() == 3) {
      final isKingside = move.end.x > move.start.x;
      rookStart = Position(isKingside ? 9 : 0, move.start.y);
      rookEnd = Position(isKingside ? 7 : 3, move.start.y);
      rook = board.getPiece(rookStart);
      if (rook != null) {
        board.setPiece(rookEnd, rook);
        board.setPiece(rookStart, null);
      }
    }

    final placed = (moved != null && moved.type == PieceType.pawn && (move.end.y == 0 || move.end.y == 9))
        ? DynamoPiece(type: PieceType.queen, color: moved.color)
        : moved;
    board.setPiece(move.end, placed);
    board.setPiece(move.start, null);

    return (moved: moved, captured: captured, epPos: epPos, epPawn: epPawn, rookStart: rookStart, rookEnd: rookEnd, rook: rook);
  }

  static void _revertSimMove(
    DynamoBoard board,
    Move move,
    ({DynamoPiece? moved, DynamoPiece? captured, Position? epPos, DynamoPiece? epPawn, Position? rookStart, Position? rookEnd, DynamoPiece? rook}) undo,
  ) {
    board.setPiece(move.start, undo.moved);
    board.setPiece(move.end, undo.captured);
    if (undo.epPos != null) {
      board.setPiece(undo.epPos!, undo.epPawn);
    }
    if (undo.rookStart != null && undo.rookEnd != null && undo.rook != null) {
      board.setPiece(undo.rookStart!, undo.rook);
      board.setPiece(undo.rookEnd!, null);
    }
  }

  static int _minimax(DynamoBoard board, int depth, int alpha, int beta, bool isMaximizing, PlayerColor aiColor) {
    if (depth <= 0) {
      return _evaluateBoard(board, aiColor);
    }

    final currentPlayerColor = isMaximizing ? aiColor : (aiColor == PlayerColor.white ? PlayerColor.black : PlayerColor.white);
    final moves = _getAllLegalMoves(board, currentPlayerColor);

    if (moves.isEmpty) {
      if (RulesEngine.isCheck(currentPlayerColor, board)) {
        return isMaximizing ? -(_infinity + depth) : (_infinity + depth); // Checkmate
      }
      return 0; // Stalemate
    }

    if (isMaximizing) {
      int maxEval = -_infinity - 100000;
      for (var move in moves) {
        final undo = _applySimMove(board, move);
        int eval = _minimax(board, depth - 1, alpha, beta, false, aiColor);
        _revertSimMove(board, move, undo);
        
        maxEval = max(maxEval, eval);
        alpha = max(alpha, eval);
        if (beta <= alpha) break;
      }
      return maxEval;
    } else {
      int minEval = _infinity + 100000;
      for (var move in moves) {
        final undo = _applySimMove(board, move);
        int eval = _minimax(board, depth - 1, alpha, beta, true, aiColor);
        _revertSimMove(board, move, undo);
        
        minEval = min(minEval, eval);
        beta = min(beta, eval);
        if (beta <= alpha) break;
      }
      return minEval;
    }
  }

  static int _evaluateBoard(DynamoBoard board, PlayerColor aiColor) {
    int totalEvaluation = 0;
    
    for (int y = 0; y < 10; y++) {
      for (int x = 0; x < 10; x++) {
        final pos = Position(x, y);
        final piece = board.getPiece(pos);
        if (piece != null) {
          int val = _pieceValues[piece.type] ?? 0;
          
          // PST Bonuses
          if (piece.type == PieceType.pawn) {
            val += piece.color == PlayerColor.white ? _pawnPST[y][x] : _pawnPST[9-y][x];
          }

          // Center Control
          double dist = sqrt(pow(x - 4.5, 2) + pow(y - 4.5, 2));
          val += (10 * (7 - dist)).toInt(); 

          if (piece.color == aiColor) {
            totalEvaluation += val;
          } else {
            totalEvaluation -= val;
          }
        }
      }
    }
    return totalEvaluation;
  }

  static List<Move> _getAllLegalMoves(DynamoBoard board, PlayerColor color, {MoveRecord? lastMove}) {
    final List<Move> moves = [];
    for (int y = 0; y < 10; y++) {
      for (int x = 0; x < 10; x++) {
        final start = Position(x, y);
        final piece = board.getPiece(start);
        if (piece != null && piece.color == color) {
          final legalEnds = RulesEngine.getLegalMoves(start, board, lastMove: lastMove);
          for (var end in legalEnds) {
            moves.add(Move(start: start, end: end));
          }
        }
      }
    }
    return moves;
  }
}

class Move {
  final Position start;
  final Position end;
  Move({required this.start, required this.end});
}
