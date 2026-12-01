import 'dart:collection';

/// One undo entry: the state *before* a change plus a label.
final class UndoEntry<T> {
  const UndoEntry(this.state, this.label);
  final T state;
  final String label;
}

/// Bounded snapshot-based undo/redo stack for immutable state.
///
/// [checkpoint] is called *before* a change with the current state. Changes
/// with the same non-null `coalesceKey` within [coalesceWindow] (e.g. one
/// knob drag) produce a single entry.
final class UndoStack<T> {
  UndoStack({this.limit = 100, this.coalesceWindow = const Duration(seconds: 2)});

  final int limit;
  final Duration coalesceWindow;

  final ListQueue<UndoEntry<T>> _undo = ListQueue<UndoEntry<T>>();
  final ListQueue<UndoEntry<T>> _redo = ListQueue<UndoEntry<T>>();
  Object? _lastKey;
  Duration? _lastAt;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;
  int get undoDepth => _undo.length;

  /// Records [current] before a change. Returns false when coalesced.
  bool checkpoint(T current, String label, {Object? coalesceKey, Duration? now}) {
    if (coalesceKey != null &&
        coalesceKey == _lastKey &&
        now != null &&
        _lastAt != null &&
        now - _lastAt! <= coalesceWindow &&
        _undo.isNotEmpty) {
      _lastAt = now;
      return false;
    }
    _undo.addLast(UndoEntry<T>(current, label));
    while (_undo.length > limit) {
      _undo.removeFirst();
    }
    _redo.clear();
    _lastKey = coalesceKey;
    _lastAt = now;
    return true;
  }

  /// Returns the state to restore, pushing [current] onto the redo stack.
  UndoEntry<T>? undo(T current) {
    if (_undo.isEmpty) return null;
    final e = _undo.removeLast();
    _redo.addLast(UndoEntry<T>(current, e.label));
    _lastKey = null;
    return e;
  }

  UndoEntry<T>? redo(T current) {
    if (_redo.isEmpty) return null;
    final e = _redo.removeLast();
    _undo.addLast(UndoEntry<T>(current, e.label));
    _lastKey = null;
    return e;
  }

  /// Ends coalescing (next checkpoint always creates an entry).
  void breakCoalescing() => _lastKey = null;

  void clear() {
    _undo.clear();
    _redo.clear();
    _lastKey = null;
  }
}
