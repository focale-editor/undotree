import 'dart:async';

import 'package:test/test.dart';
import 'package:undotree/undotree.dart';

/// Measures command ownership independently of a document type.
final class _Policy extends UndoPolicy<int, String> {
  /// Recorded releases in callback order.
  final List<int> released = [];

  /// Combines consecutive pushes until sealed.
  bool merging = false;

  @override
  String label(int command) => 'Add $command';

  @override
  String? freshLabel(int command) => command.isEven ? 'Adjust $command' : null;

  @override
  int? merge(int previous, int next) => merging ? previous + next : null;

  @override
  bool isNoOp(int command) => command == 0;

  @override
  void seal(int command) => merging = false;

  @override
  void dispose(int command) => released.add(command);

  @override
  int memoryBytes(int command) => 16;
}

/// Exercises linear and branching history, limits and navigation.
void main() {
  late _Policy policy;
  late UndoTree<int, String> history;
  setUp(() {
    policy = _Policy();
    history = UndoTree(policy: policy, allowsNonLinearHistory: true);
  });
  test('follow-up labels reflect the current reusable command and survive navigation', () {
    expect(history.state.freshLabel, isNull);
    history.push(1);
    expect(history.state.freshLabel, isNull);
    history.push(2);
    final UndoTreeState<String> latest = history.state;
    expect(latest.freshLabel, 'Adjust 2');
    history.undoSync<int>(3, (command, value) => value - command);
    expect(history.state.freshLabel, isNull);
    history.redoSync<int>(1, (command, value) => value + command);
    expect(history.state.freshLabel, latest.freshLabel);
    history.clear();
    expect(history.state.freshLabel, isNull);
  });

  test('siblings stay navigable through the common ancestor', () {
    history
      ..push(2)
      ..push(4);
    final HistoryPosition tip = history.currentPosition;
    expect(history.undoSync<int>(6, (command, document) => document - command), 2);
    history.push(1);
    expect(history.state.parentIndices, [0, 1, 1]);
    expect(history.navigateSync<int>(history.indexOfPosition(tip)!, 3, revert: (command, document) => document - command, apply: (command, document) => document + command), 6);
    expect(history.state.activeEntryIndices, {1, 2});
    expect(() => history.state.entries.clear(), throwsUnsupportedError);
    history
      ..allowsNonLinearHistory = false
      ..push(8);
    expect(policy.released, [1]);
    expect(history.commands, [2, 4, 8]);
  });
  test('merge keeps the entry but replaces its content identity', () {
    policy.merging = true;
    history.push(2);
    final HistoryPosition old = history.currentPosition;
    history.push(5);
    expect(history.indexOfPosition(old), isNull);
    expect(history.currentPosition.entryIdentifier, old.entryIdentifier);
    expect(history.state.undoLabel, 'Add 7');
    expect(policy.released, [2, 5]);
    history.push(-7);
    expect(history.state.canUndo, isFalse);
    history
      ..push(4)
      ..sealCurrent()
      ..push(3);
    expect(history.state.depth, 2);
  });
  test('budget rebases the oldest edit and releases retained commands once', () {
    history
      ..push(2)
      ..push(4)
      ..push(5)
      ..maxBytes = 2 * (UndoTree.commandOverheadBytes + 16);
    expect(history.commands, [4, 5]);
    expect(history.state.parentIndices, [0, 1]);
    expect(policy.released, [2]);
    history.clear();
    expect(history.retainedBytes, 0);
    expect(policy.released, [2, 4, 5]);
  });
  test('a failed callback leaves a usable tree, busy writes are rejected', () async {
    history.push(5);
    final Completer<int> result = Completer();
    final Future<int?> pending = history.undo<int>(5, (command, document) => result.future);
    expect(() => history.push(1), throwsStateError);
    expect(history.clear, throwsStateError);
    result.completeError(StateError('revert failed'));
    await expectLater(pending, throwsStateError);
    expect(history.state.cursor, 1);
    expect(await history.undo<int>(5, (command, document) async => document - command), 0);
    expect(await history.redo<int>(0, (command, document) async => document + command), 5);
  });
  test('navigation reports each completed step, even on partial failure', () async {
    history
      ..push(1)
      ..push(2)
      ..push(4);
    final List<int> seen = [];
    await expectLater(
      history.navigate<int>(
        0,
        7,
        revert: (command, document) async => command == 2 ? throw StateError('failed') : document - command,
        apply: (command, document) async => document + command,
        onMoved: seen.add,
      ),
      throwsStateError,
    );
    expect(seen, [3]);
    expect(history.state.cursor, 2);
    expect(history.navigateSync<int>(0, 3, revert: (command, document) => document - command, apply: (command, document) => document + command), 0);
  });
  test('entry bound and reset preserve explicit ownership', () {
    final UndoTree<int, String> limited = UndoTree(policy: policy, maxEntries: 1);
    limited
      ..push(1)
      ..push(2);
    expect(limited.commands, [2]);
    final HistoryPosition tip = limited.currentPosition;
    limited.reset();
    expect(limited.indexOfPosition(tip), isNull);
    expect(policy.released, [1, 2]);
  });

  test('a push after undo starts a new entry instead of merging', () {
    final _Policy policy = _Policy()..merging = true;
    final UndoTree<int, String> history = UndoTree(policy: policy)
      ..push(1)
      ..push(2);
    expect(history.state.entries, ['Add 3']);
    policy.merging = false;
    history.push(5);
    expect(history.undoSync<int>(8, (command, document) => document - command), 3);
    policy.merging = true;
    history.push(4);
    expect(history.state.entries, ['Add 3', 'Add 4']);
    expect(history.cursor, 2);
  });
}
