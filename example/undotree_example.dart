import 'package:undotree/undotree.dart';

/// Labels reversible changes to a counter.
final class CounterPolicy extends UndoPolicy<int, String> {
  @override
  String label(int command) => 'Add $command';
}

/// Creates two alternatives after the same edit, then revisits the first.
void main() {
  final UndoTree<int, String> edits = UndoTree(policy: CounterPolicy(), allowsNonLinearHistory: true);
  edits
    ..push(2)
    ..push(3);
  final HistoryPosition first = edits.currentPosition;
  final int base = edits.undoSync<int>(5, (delta, value) => value - delta)!;
  edits.push(7);
  final int result = edits.navigateSync<int>(edits.indexOfPosition(first)!, base + 7, revert: (delta, value) => value - delta, apply: (delta, value) => value + delta);
  print('Value $result, parents ${edits.state.parentIndices}');
}
