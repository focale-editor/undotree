# Using UndoTree

## Recording changes

Apply a command to your own document before calling `push`. A push after undo discards the old future in linear mode. Set `allowsNonLinearHistory` to true to retain it. Use `state` to render the tree. Resolve a saved `currentPosition` using `indexOfPosition` each time. Merging and trimming can invalidate a previously saved position.

Subclass `UndoPolicy` to choose labels and coalesce updates. Return null from `merge` to keep commands separate. A merged command can reuse one of the inputs or be a new object. The tree calls `dispose` for replaced objects and when a command leaves history. Avoid sharing disposable payloads between independent entries. A policy can implement `seal` to prevent further merging after a gesture. Only the command from the previous `push` can merge: after undo, redo or navigation, the next push always starts a new entry. Keep callbacks synchronous, non-throwing and free of mutations to the tree.

## Navigation and limits

Undo and redo return null if no move is possible. An asynchronous navigation commits each successful step. A failure leaves the cursor on the last completed step. Use `onMoved` to keep the host document synchronized. Await movement before pushing another change or navigating again.

The default byte budget is 512 MiB. The estimate includes a fixed cost per entry and the extra bytes reported by `memoryBytes`. Supply `maxEntries` to also cap the command count. The document itself remains the caller's responsibility.

## Follow-up commands

Override `UndoPolicy.freshLabel` to identify a command that still accepts a follow-up edit. Read `UndoTreeState.freshLabel` to label the action in your interface. A null value keeps the action unavailable. The normal undo label remains independent.
