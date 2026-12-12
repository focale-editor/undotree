<p align="center">
  <img src="screenshots/overview.png" alt="UndoTree package illustration" width="180">
</p>

# UndoTree

UndoTree is an undo history for Dart applications. It can behave like a familiar undo stack, or keep alternative edits as branches so that users can return to work they undid.

The history never touches your document. You apply each command yourself, and UndoTree tells you which commands to revert or reapply as the user moves through the history. It is written in pure Dart, so it works in Flutter applications, on the server and in command-line tools.

## Supported features

- Linear undo and redo, or a tree that keeps every alternative created after an undo.
- Navigation to any entry, synchronously or asynchronously, through the closest common ancestor.
- Stable positions, labels and parent indices for drawing a history panel, with a preferred redo path in each branch.
- Policies that merge consecutive edits, release the resources of discarded commands and cap the history by entry count or memory.

## Installation

Add UndoTree to a Dart project:

```sh
dart pub add undotree
```

For a Flutter project, use `flutter pub add undotree` instead.

## Usage

This complete program adds numbers to a counter, undoes the last addition, makes a different one, then returns to the first branch:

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

It prints `Value 5, parents [0, 1, 1]`: the additions of 3 and 7 both follow the addition of 2. In an application, a command describes an edit, and the `revert` and `apply` callbacks update your document.

## More documentation

- [Usage guide](docs/usage.md): recording and merging changes, asynchronous navigation, memory limits and follow-up commands.
- [API reference](https://pub.dev/documentation/undotree/latest/)

## Example and development

The [example](example/undotree_example.dart) contains the program above. Run it from a local checkout:

```sh
dart pub get
dart run example/undotree_example.dart
```

See the [contributing guidelines](CONTRIBUTING.md) for development setup and checks.

---

Built for **[Focale](https://focale-editor.app)**, an advanced local image editor. Discover what these packages make possible in a real creative workflow.
