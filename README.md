<p align="center">
  <img src="screenshots/overview.png" alt="UndoTree package illustration" width="180">
</p>

# UndoTree

UndoTree records reversible edits in Dart. Keep a familiar undo stack or let users revisit alternative edits after undoing and branching. Your application supplies the document and the code that applies each change.

## Supported features

- Linear undo and redo or a tree of alternative histories.
- Synchronous and asynchronous movement through the lowest common ancestor.
- Stable positions, labels, parent indices and preferred redo paths.
- Merging, resource disposal and limits by entry count or memory usage.

## Getting started

```sh
dart pub add undotree
```

Run this complete example with the Dart VM.

```dart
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
```

See the [usage guide](docs/usage.md) for details and limits.

## Example

Run the [example](example/undotree_example.dart) from a local checkout.

```sh
dart pub get
dart run example/undotree_example.dart
```

See the [contributing guidelines](CONTRIBUTING.md) for development setup and checks.

---

Built for **[Focale](https://focale-editor.app)**, an advanced local image editor. Discover what these packages make possible in a real creative workflow.
