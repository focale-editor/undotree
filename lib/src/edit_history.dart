import 'dart:collection';

import 'package:equatable/equatable.dart';
import 'package:meta/meta.dart';

/// The immutable view of an undo history, suitable for a history view.
@immutable
final class UndoTreeState<L> with Equatable {
  /// History with nothing to undo or redo.
  static const UndoTreeState<Never> empty = UndoTreeState<Never>(
    canUndo: false,
    canRedo: false,
    depth: 0,
    cursor: 0,
    retainedBytes: 0,
    entries: [],
    entryIdentifiers: [],
    entryStateIdentifiers: [],
    parentIndices: [],
    activeEntryIndices: {},
    allowsNonLinearHistory: false,
    baseStateIdentifier: 0,
    stateIdentifier: 0,
  );

  /// Whether this history can undo.
  final bool canUndo;

  /// Whether this history can redo.
  final bool canRedo;

  /// Label of the command that Undo would revert.
  final L? undoLabel;

  /// Label of the command that Redo would replay.
  final L? redoLabel;

  /// Optional action label for the latest unbranched command, as selected by the policy.
  final L? freshLabel;

  /// Number of commands currently stored, for diagnostics and tests.
  final int depth;

  /// History index of the current state, with zero representing the base state.
  ///
  /// In a linear history this is also the index of the next command to redo.
  /// In a branched history, [activeEntryIndices] identifies the complete path
  /// applied below the base state.
  final int cursor;

  /// Conservative upper bound of memory retained by commands, in bytes.
  ///
  /// Payloads that share immutable bytes with the live document are charged
  /// in full, which keeps the configured limit safely non-optimistic.
  final int retainedBytes;

  /// Labels of every command currently stored, in creation order.
  ///
  /// A non-linear edit is appended here even when its parent appears earlier.
  final List<L> entries;

  /// Stable session-local identity corresponding to each item in [entries].
  ///
  /// Unlike a history index, an identity survives removal of an unrelated
  /// branch which appeared earlier in creation order.
  final List<int> entryIdentifiers;

  /// Content-state identity corresponding to each item in [entries].
  ///
  /// This changes when a continuous edit is merged into an existing entry,
  /// while [entryIdentifiers] keeps identifying the row itself.
  final List<int> entryStateIdentifiers;

  /// Content-state identity represented by the implicit base row.
  final int baseStateIdentifier;

  /// Content-state identity represented by [cursor].
  final int stateIdentifier;

  /// Parent history index corresponding to each item in [entries].
  ///
  /// Zero denotes the implicit base state. This preserves the real history
  /// lineage when the preceding item in creation order belongs to another
  /// branch.
  final List<int> parentIndices;

  /// One-based history indices forming the currently applied command path.
  final Set<int> activeEntryIndices;

  /// Whether editing an earlier state preserves the other branches.
  final bool allowsNonLinearHistory;

  /// Creates a history state.
  const UndoTreeState({
    required this.canUndo,
    required this.canRedo,
    required this.depth,
    required this.cursor,
    required this.entries,
    required this.entryIdentifiers,
    required this.entryStateIdentifiers,
    required this.parentIndices,
    required this.activeEntryIndices,
    required this.allowsNonLinearHistory,
    required this.baseStateIdentifier,
    required this.stateIdentifier,
    this.retainedBytes = 0,
    this.undoLabel,
    this.redoLabel,
    this.freshLabel,
  });

  /// Whether the state at one-based history [index] contributes to the current state.
  bool isEntryActive(int index) => activeEntryIndices.contains(index);

  /// History index reached by one Undo, or `null` from the base state.
  int? get undoTargetIndex => cursor == 0 ? null : parentIndices[cursor - 1];

  /// Returns the stable target represented by history [index].
  HistoryPosition positionAt(int index) {
    if (index < 0 || index > depth) {
      throw RangeError.range(index, 0, depth, 'index');
    }
    return index == 0
        ? HistoryPosition.base(baseStateIdentifier)
        : HistoryPosition.entry(
            entryIdentifier: entryIdentifiers[index - 1],
            stateIdentifier: entryStateIdentifiers[index - 1],
          );
  }

  @override
  List<Object?> get props => [
    canUndo,
    canRedo,
    undoLabel,
    redoLabel,
    freshLabel,
    depth,
    cursor,
    retainedBytes,
    entries,
    entryIdentifiers,
    entryStateIdentifiers,
    baseStateIdentifier,
    stateIdentifier,
    parentIndices,
    activeEntryIndices,
    allowsNonLinearHistory,
  ];
}

/// One exact content state in a mutable history topology.
@immutable
final class HistoryPosition with Equatable {
  /// Stable row identity, or `null` for the implicit base state.
  final int? entryIdentifier;

  /// Stable identity of the content represented by this position.
  final int stateIdentifier;

  /// Identifies an ordinary history entry.
  const HistoryPosition.entry({
    required this.entryIdentifier,
    required this.stateIdentifier,
  });

  /// Identifies the current implicit base state.
  const HistoryPosition.base(this.stateIdentifier) : entryIdentifier = null;

  @override
  List<Object?> get props => [entryIdentifier, stateIdentifier];
}

/// A bounded undo/redo tree.
///
/// The stack owns commands, not document snapshots: a command knows how to
/// reverse itself, which is what keeps a small edit from copying the whole
/// document into history. Nodes form a tree only when non-linear history is
/// enabled; the default mode continues to expose an ordinary linear stack.
class UndoTree<C, L> {
  /// Default upper bound of retained command memory, in bytes.
  static const int defaultMaxBytes = 512 * 1024 * 1024;

  /// Approximation for the small Dart objects and strings of a structural
  /// command. Large buffers report their exact size through
  /// the content-specific policy.
  static const int commandOverheadBytes = 256;

  /// Upper bound for bytes used by this history stack.
  int _maxBytes;

  /// Maximum number of retained commands, or null for a byte limit alone.
  final int? maxEntries;

  /// Whether the retained graph may contain sibling branches.
  bool _hasBranches = false;

  /// History indices reused until the tree topology changes.
  Map<_HistoryNode<C>, int>? _historyIndices;

  /// Stable identities reused independently of navigation and command weights.
  List<int>? _identifiers;

  /// Content identities reused independently of navigation and weights.
  List<int>? _stateIdentifiers;

  /// Parent indices reused independently of navigation and command weights.
  List<int>? _parentIndices;

  /// Last complete state and its cursor/redo identities.
  UndoTreeState<L>? _cachedState;

  /// Active node represented by the cached presentation.
  _HistoryNode<C>? _cachedActive;

  /// Redo node represented by the cached presentation.
  _HistoryNode<C>? _cachedRedo;

  /// Whether new edits retain branches which do not contain the current state.
  bool allowsNonLinearHistory;

  /// Content-specific labels, merge policy and resource ownership.
  final UndoPolicy<C, L> policy;

  /// Commands in creation order.
  final ListQueue<_HistoryNode<C>> _nodes = ListQueue();

  /// Commands whose parent is the implicit base state.
  final List<_HistoryNode<C>> _rootChildren = [];

  /// Child selected by Redo while the base state is current.
  _HistoryNode<C>? _rootPreferredChild;

  /// Last command on the path represented by the live document.
  _HistoryNode<C>? _active;

  /// Monotonic identity assigned to the next command node.
  int _nextNodeIdentifier = 0;

  /// Monotonic identity assigned to every distinct resulting content state.
  int _nextStateIdentifier = 1;

  /// Identity represented by the current implicit base state.
  int _baseStateIdentifier = 0;

  /// Incremental total updated when a command changes ownership or is removed.
  int _retainedBytes = 0;

  /// Immutable labels shared by states until the command sequence changes.
  List<L>? _labels;

  /// Rejects reentrant writes while a transition is being applied.
  bool _moving = false;

  /// Command recorded by the latest [push], cleared by any navigation.
  ///
  /// Only this command may absorb the next push: after Undo, Redo or a jump,
  /// a new edit always starts its own entry.
  _HistoryNode<C>? _lastPushed;

  /// Creates a history with content-specific payload ownership.
  UndoTree({
    required this.policy,
    int maxBytes = defaultMaxBytes,
    this.maxEntries,
    this.allowsNonLinearHistory = false,
  }) : _maxBytes = maxBytes {
    if (maxEntries != null && maxEntries! < 0) {
      throw ArgumentError.value(maxEntries, 'maxEntries');
    }
    if (maxBytes < 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes');
    }
  }

  /// Returns the upper byte bound for this history stack.
  int get maxBytes => _maxBytes;

  /// Replaces the upper byte bound for this history stack.
  set maxBytes(int value) {
    _requireIdle();
    if (value < 0) {
      throw ArgumentError.value(value, 'maxBytes', 'must not be negative');
    }
    _maxBytes = value;
    _trim();
  }

  /// Conservative estimate of the bytes held by all retained commands.
  int get retainedBytes => _retainedBytes;

  /// History index of the current state, with zero representing the base state.
  int get cursor => _active == null ? 0 : _indices[_active!]!;

  /// Stable identity of the content currently represented by the stack.
  int get currentStateIdentifier => _active?.stateIdentifier ?? _baseStateIdentifier;

  /// Stable position of the content currently represented by the stack.
  HistoryPosition get currentPosition => switch (_active) {
    final _HistoryNode<C> node => HistoryPosition.entry(
      entryIdentifier: node.identifier,
      stateIdentifier: node.stateIdentifier,
    ),
    null => HistoryPosition.base(_baseStateIdentifier),
  };

  /// Latest unbranched command available for content-specific reuse.
  C? get freshCommand => _active != null && identical(_active, _nodes.lastOrNull) && _active!.children.isEmpty ? _active!.command : null;

  /// Stable identity of the fresh command.
  int? get freshCommandIdentifier => freshCommand == null ? null : _active!.identifier;

  /// Applied command, independent of whether later redo states exist.
  C? get currentCommand => _active?.command;

  /// Retained transitions in history order, without copying their payloads.
  Iterable<C> get commands => _nodes.map((node) => node.command);

  /// Builds creation-order indices only once per topology revision.
  Map<_HistoryNode<C>, int> get _indices => _historyIndices ??= {
    for (int index = 0; index < _nodes.length; index++) _nodes.elementAt(index): index + 1,
  };

  /// Invalidates graph-derived arrays after insertion, removal or reparenting.
  void _invalidateProjection() {
    _historyIndices = null;
    _identifiers = null;
    _stateIdentifiers = null;
    _parentIndices = null;
    _labels = null;
    _cachedState = null;
  }

  /// Returns an immutable presentation state for this history stack.
  UndoTreeState<L> get state {
    final _HistoryNode<C>? redo = _redoCandidate(_active);
    final UndoTreeState<L>? previous = _cachedState;
    if (previous != null &&
        identical(_cachedActive, _active) &&
        identical(_cachedRedo, redo) &&
        previous.retainedBytes == retainedBytes &&
        previous.allowsNonLinearHistory == allowsNonLinearHistory &&
        identical(previous.entries, _labels)) {
      return previous;
    }
    final Map<_HistoryNode<C>, int> indices = _indices;
    final Set<int> activeEntryIndices = {};
    _HistoryNode<C>? node = _active;
    while (node != null) {
      activeEntryIndices.add(indices[node]!);
      node = node.parent;
    }
    _cachedActive = _active;
    _cachedRedo = redo;
    return _cachedState = UndoTreeState(
      canUndo: _active != null,
      canRedo: redo != null,
      undoLabel: _active == null ? null : policy.label(_active!.command),
      redoLabel: redo == null ? null : policy.label(redo.command),
      freshLabel: switch (freshCommand) {
        null => null,
        final C command => policy.freshLabel(command),
      },
      depth: _nodes.length,
      cursor: _active == null ? 0 : indices[_active!]!,
      retainedBytes: retainedBytes,
      entries: _labels ??= List.unmodifiable([
        for (final _HistoryNode<C> entry in _nodes) policy.label(entry.command),
      ]),
      entryIdentifiers: _identifiers ??= List.unmodifiable([
        for (final _HistoryNode<C> entry in _nodes) entry.identifier,
      ]),
      entryStateIdentifiers: _stateIdentifiers ??= List.unmodifiable([
        for (final _HistoryNode<C> entry in _nodes) entry.stateIdentifier,
      ]),
      parentIndices: _parentIndices ??= List.unmodifiable([
        for (final _HistoryNode<C> entry in _nodes)
          if (entry.parent == null) 0 else indices[entry.parent]!,
      ]),
      activeEntryIndices: Set.unmodifiable(activeEntryIndices),
      allowsNonLinearHistory: allowsNonLinearHistory,
      baseStateIdentifier: _baseStateIdentifier,
      stateIdentifier: currentStateIdentifier,
    );
  }

  /// Records [command] as already applied, merging it into the previous push
  /// when both agree.
  ///
  /// A command reached through undo, redo or navigation never absorbs a new
  /// push, even when the policy has not sealed it.
  ///
  /// Merging is what makes a continuous interaction produce a single history
  /// entry; the caller does not have to detect interaction boundaries.
  void push(C command) {
    _requireIdle();
    if (!allowsNonLinearHistory && (_hasBranches || !identical(_active, _nodes.lastOrNull))) {
      _discardInactiveBranches();
    }

    final _HistoryNode<C>? current = _active;
    if (current != null && identical(current, _lastPushed) && current.children.isEmpty) {
      final C previous = current.command;
      final L previousLabel = policy.label(previous);
      final C? merged = policy.merge(previous, command);
      if (merged != null) {
        if (policy.label(merged) != previousLabel) {
          _labels = null;
        }
        current.command = merged;
        current.stateIdentifier = _nextStateIdentifier++;
        _cachedState = null;
        _stateIdentifiers = null;
        _refreshWeight(current);
        if (!identical(previous, merged)) {
          policy.dispose(previous);
        }
        if (!identical(command, merged) && !identical(command, previous)) {
          policy.dispose(command);
        }
        if (policy.isNoOp(merged)) {
          _active = current.parent;
          _lastPushed = null;
          _disposeLeaf(current);
        }
        _trim();
        return;
      }
    }

    final _HistoryNode<C> node = _HistoryNode<C>(
      identifier: _nextNodeIdentifier++,
      stateIdentifier: _nextStateIdentifier++,
      command: command,
      parent: _active,
      weight: _commandBytes(command),
    );
    final List<_HistoryNode<C>> siblings = _childrenOf(_active);
    _hasBranches = _hasBranches || siblings.isNotEmpty;
    siblings.add(node);
    _invalidateProjection();
    _setPreferredChild(_active, node);
    _nodes.add(node);
    _retainedBytes += node.weight;
    _active = node;
    _lastPushed = node;
    _trim();
  }

  /// Prevents the next [push] from merging into the current top entry.
  ///
  /// Called when an interaction ends, so two consecutive but unrelated drags
  /// stay distinguishable.
  void sealCurrent() {
    _requireIdle();
    if (_active != null) {
      policy.seal(_active!.command);
    }
  }

  /// Editors must await their previous navigation before changing history.
  void _requireIdle() {
    if (_moving) {
      throw StateError('A history transition is already in progress.');
    }
  }

  /// Reverts the current command and selects its parent state.
  Future<T?> undo<T>(
    T document,
    Future<T> Function(C, T) revert,
  ) async {
    _requireIdle();
    _moving = true;
    try {
      final _HistoryNode<C>? node = _active;
      if (node == null) {
        return null;
      }
      final T result = await revert(node.command, document);
      _didUndo(node);
      return result;
    } finally {
      _moving = false;
    }
  }

  /// Replays the preferred child command of the current state.
  Future<T?> redo<T>(
    T document,
    Future<T> Function(C, T) apply,
  ) async {
    _requireIdle();
    _moving = true;
    try {
      final _HistoryNode<C>? node = _redoCandidate(_active);
      if (node == null) {
        return null;
      }
      final T result = await apply(node.command, document);
      _didRedo(node);
      return result;
    } finally {
      _moving = false;
    }
  }

  /// Reverts a resource-free command without changing synchronous callers.
  T? undoSync<T>(T document, T Function(C, T) revert) {
    _requireIdle();
    _moving = true;
    try {
      final _HistoryNode<C>? node = _active;
      if (node == null) {
        return null;
      }
      final T result = revert(node.command, document);
      _didUndo(node);
      return result;
    } finally {
      _moving = false;
    }
  }

  /// Replays a resource-free command through the same topology as async edits.
  T? redoSync<T>(T document, T Function(C, T) apply) {
    _requireIdle();
    _moving = true;
    try {
      final _HistoryNode<C>? node = _redoCandidate(_active);
      if (node == null) {
        return null;
      }
      final T result = apply(node.command, document);
      _didRedo(node);
      return result;
    } finally {
      _moving = false;
    }
  }

  /// Publishes a successfully reverted command.
  void _didUndo(_HistoryNode<C> node) {
    _lastPushed = null;
    _refreshWeight(node);
    _setPreferredChild(node.parent, node);
    _active = node.parent;
    _trim();
  }

  /// Publishes a successfully replayed command.
  void _didRedo(_HistoryNode<C> node) {
    _lastPushed = null;
    _refreshWeight(node);
    _setPreferredChild(node.parent, node);
    _active = node;
    _trim();
  }

  /// Moves [document] to history state [index] through the commands' common
  /// ancestor.
  ///
  /// [onMoved] receives every successfully produced intermediate document.
  /// Temporary readers set [updateRedoPreference] to false so inspecting a
  /// branch does not change which command the user's next Redo will select.
  Future<T> navigate<T>(
    int index,
    T document, {
    required Future<T> Function(C, T) revert,
    required Future<T> Function(C, T) apply,
    void Function(T document)? onMoved,
    bool updateRedoPreference = true,
    bool trim = true,
  }) async {
    _requireIdle();
    _moving = true;
    try {
      T current = document;
      try {
        for (final (_HistoryNode<C> node, bool forward) in _navigationPath(index)) {
          current = forward ? await apply(node.command, current) : await revert(node.command, current);
          _didNavigate(node, forward, updateRedoPreference);
          onMoved?.call(current);
        }
        return current;
      } finally {
        if (trim) {
          _trim();
        }
      }
    } finally {
      _moving = false;
    }
  }

  /// Navigates immutable snapshots through exactly the same branch topology.
  T navigateSync<T>(int index, T document, {required T Function(C, T) revert, required T Function(C, T) apply}) {
    _requireIdle();
    _moving = true;
    try {
      T current = document;
      try {
        for (final (_HistoryNode<C> node, bool forward) in _navigationPath(index)) {
          current = forward ? apply(node.command, current) : revert(node.command, current);
          _didNavigate(node, forward, true);
        }
        return current;
      } finally {
        _trim();
      }
    } finally {
      _moving = false;
    }
  }

  /// Captures inverse/forward steps through the two states' common ancestor.
  List<(_HistoryNode<C>, bool)> _navigationPath(int index) {
    if (index < 0 || index > _nodes.length) {
      throw RangeError.range(index, 0, _nodes.length, 'index');
    }
    final _HistoryNode<C>? target = index == 0 ? null : _nodes.elementAt(index - 1);
    final Set<_HistoryNode<C>> ancestors = {};
    _HistoryNode<C>? ancestor = target;
    while (ancestor != null) {
      ancestors.add(ancestor);
      ancestor = ancestor.parent;
    }
    final List<(_HistoryNode<C>, bool)> steps = [];
    _HistoryNode<C>? current = _active;
    while (current != null && !ancestors.contains(current)) {
      steps.add((current, false));
      current = current.parent;
    }
    final List<_HistoryNode<C>> forward = [];
    _HistoryNode<C>? next = target;
    while (next != current) {
      if (next == null) {
        throw StateError('History target does not share the current root');
      }
      forward.add(next);
      next = next.parent;
    }
    return [...steps, for (final _HistoryNode<C> node in forward.reversed) (node, true)];
  }

  /// Publishes one successful transition, preserving optional redo preferences.
  void _didNavigate(_HistoryNode<C> node, bool forward, bool updateRedoPreference) {
    _lastPushed = null;
    _refreshWeight(node);
    if (updateRedoPreference) {
      _setPreferredChild(node.parent, node);
    }
    _active = forward ? node : node.parent;
  }

  /// Resolves [position] to its current history index, or `null` if it was lost.
  int? indexOfPosition(HistoryPosition position) {
    final int? entryIdentifier = position.entryIdentifier;
    if (entryIdentifier == null) {
      return position.stateIdentifier == _baseStateIdentifier ? 0 : null;
    }
    int index = 1;
    for (final _HistoryNode<C> node in _nodes) {
      if (node.identifier == entryIdentifier && node.stateIdentifier == position.stateIdentifier) {
        return index;
      }
      index++;
    }
    return null;
  }

  /// Resolves a retained entry identity to its current history index.
  int? indexOfIdentifier(int identifier) {
    int index = 1;
    for (final _HistoryNode<C> node in _nodes) {
      if (node.identifier == identifier) {
        return index;
      }
      index++;
    }
    return null;
  }

  /// Applies pending memory and entry bounds after an untrimmed read.
  void trim() {
    _requireIdle();
    _trim();
  }

  /// Drops every entry and releases the resources they held.
  void clear() {
    _requireIdle();
    _baseStateIdentifier = currentStateIdentifier;
    _clearNodes();
  }

  /// Drops every entry and assigns a fresh identity to a newly adopted state.
  void reset() {
    _requireIdle();
    _clearNodes();
    _baseStateIdentifier = _nextStateIdentifier++;
    _cachedState = null;
  }

  /// Releases every command while retaining the selected base identity.
  void _clearNodes() {
    for (final _HistoryNode<C> node in _nodes) {
      policy.dispose(node.command);
    }
    _nodes.clear();
    _rootChildren.clear();
    _rootPreferredChild = null;
    _active = null;
    _lastPushed = null;
    _retainedBytes = 0;
    _hasBranches = false;
    _invalidateProjection();
  }

  /// Removes every branch which is not part of the current root-to-leaf path.
  void _discardInactiveBranches() {
    _hasBranches = false;
    final List<_HistoryNode<C>> path = [];
    _HistoryNode<C>? node = _active;
    while (node != null) {
      path.add(node);
      node = node.parent;
    }
    final List<_HistoryNode<C>> orderedPath = path.reversed.toList();
    _HistoryNode<C>? parent;
    for (int depth = 0; depth <= orderedPath.length; depth++) {
      final _HistoryNode<C>? retained = depth < orderedPath.length ? orderedPath[depth] : null;
      final List<_HistoryNode<C>> children = List.of(_childrenOf(parent));
      for (final _HistoryNode<C> child in children) {
        if (!identical(child, retained)) {
          _disposeSubtree(child);
        }
      }
      if (retained == null) {
        break;
      }
      _setPreferredChild(parent, retained);
      parent = retained;
    }
  }

  /// Reconciles the command whose execute, undo, or merge changed ownership.
  void _refreshWeight(_HistoryNode<C> node) {
    final int weight = _commandBytes(node.command);
    _retainedBytes += weight - node.weight;
    node.weight = weight;
  }

  /// Trims commands without leaving a child detached from the state it expects.
  void _trim() {
    while ((_retainedBytes > _maxBytes || (maxEntries != null && _nodes.length > maxEntries!)) && _nodes.isNotEmpty) {
      if (_active != null) {
        _rebaseOldestAppliedNode();
      } else {
        final _HistoryNode<C> leaf = _nodes.lastWhere(
          (node) => node.children.isEmpty,
        );
        _disposeLeaf(leaf);
      }
    }
  }

  /// Makes the first applied command's result the new implicit base state.
  void _rebaseOldestAppliedNode() {
    _HistoryNode<C> first = !_hasBranches && _rootChildren.length == 1 ? _rootChildren.single : _active!;
    while (first.parent != null) {
      first = first.parent!;
    }

    for (final _HistoryNode<C> sibling in List.of(_rootChildren)) {
      if (!identical(sibling, first)) {
        _disposeSubtree(sibling);
      }
    }

    final List<_HistoryNode<C>> promoted = List.of(first.children);
    _baseStateIdentifier = first.stateIdentifier;
    final _HistoryNode<C>? preferred = first.preferredChild;
    _rootChildren.remove(first);
    first.children.clear();
    for (final _HistoryNode<C> child in promoted) {
      child.parent = null;
    }
    _rootChildren.addAll(promoted);
    _rootPreferredChild = promoted.contains(preferred) ? preferred : promoted.lastOrNull;
    if (identical(_active, first)) {
      _active = null;
    }
    _disposeDetachedNode(first);
  }

  /// Releases [node] and all descendants, which must be outside the active path.
  void _disposeSubtree(_HistoryNode<C> node) {
    final List<(_HistoryNode<C>, bool)> pending = [(node, false)];
    while (pending.isNotEmpty) {
      final (_HistoryNode<C> current, bool visited) = pending.removeLast();
      if (visited) {
        _disposeLeaf(current);
      } else {
        pending.add((current, true));
        for (final _HistoryNode<C> child in current.children.reversed) {
          pending.add((child, false));
        }
      }
    }
  }

  /// Releases one childless [node] and removes it from its parent's choices.
  void _disposeLeaf(_HistoryNode<C> node) {
    if (node.children.isNotEmpty) {
      throw StateError('Only a childless history node can be removed directly');
    }
    final List<_HistoryNode<C>> siblings = _childrenOf(node.parent);
    siblings.remove(node);
    if (identical(_preferredChild(node.parent), node)) {
      _setPreferredChild(node.parent, siblings.lastOrNull);
    }
    _disposeDetachedNode(node);
  }

  /// Releases one node which has already been detached from the tree.
  void _disposeDetachedNode(_HistoryNode<C> node) {
    if (identical(_lastPushed, node)) {
      _lastPushed = null;
    }
    _retainedBytes -= node.weight;
    if (identical(_nodes.first, node)) {
      _nodes.removeFirst();
    } else if (identical(_nodes.last, node)) {
      _nodes.removeLast();
    } else {
      _nodes.remove(node);
    }
    policy.dispose(node.command);
    _invalidateProjection();
  }

  /// Returns the mutable child collection belonging to [parent].
  List<_HistoryNode<C>> _childrenOf(_HistoryNode<C>? parent) => parent?.children ?? _rootChildren;

  /// Returns the child which Redo should follow from [parent].
  _HistoryNode<C>? _preferredChild(_HistoryNode<C>? parent) => parent?.preferredChild ?? _rootPreferredChild;

  /// Stores the child which Redo should follow from [parent].
  void _setPreferredChild(_HistoryNode<C>? parent, _HistoryNode<C>? child) {
    if (parent == null) {
      _rootPreferredChild = child;
    } else {
      parent.preferredChild = child;
    }
  }

  /// Resolves a valid Redo child for [parent].
  _HistoryNode<C>? _redoCandidate(_HistoryNode<C>? parent) {
    final List<_HistoryNode<C>> children = _childrenOf(parent);
    final _HistoryNode<C>? preferred = _preferredChild(parent);
    return children.contains(preferred) ? preferred : children.lastOrNull;
  }

  /// Returns the conservative byte weight of [command].
  int _commandBytes(C command) => commandOverheadBytes + policy.memoryBytes(command);
}

/// One command and its relationship to other retained history states.
final class _HistoryNode<C> {
  /// Stable identity used by observers which must survive index shifts.
  final int identifier;

  /// Identity of the content produced by [command].
  int stateIdentifier;

  /// Reversible transition from [parent] to this node.
  C command;

  /// Previous state, or `null` when the command follows the implicit base.
  _HistoryNode<C>? parent;

  /// Alternative next states created from this state.
  final List<_HistoryNode<C>> children = [];

  /// Child selected by an ordinary Redo operation.
  _HistoryNode<C>? preferredChild;

  /// Last conservative byte weight reported by [command].
  int weight;

  /// Creates one retained history transition.
  _HistoryNode({
    required this.identifier,
    required this.stateIdentifier,
    required this.command,
    required this.parent,
    required this.weight,
  });
}

/// Content-specific ownership and merging, independent of history topology.
abstract class UndoPolicy<C, L> {
  /// Creates a history payload policy.
  const UndoPolicy();

  /// Closes the continuous editing window.
  void seal(C command) {}

  /// Releases resources which are no longer reachable through history.
  void dispose(C command) {}

  /// Label displayed for a transition.
  L label(C command);

  /// Returns a label for a command-specific follow-up action, if one is available.
  ///
  /// The tree only asks about its current [UndoTree.freshCommand]. Returning
  /// null keeps the action unavailable without affecting undo or redo.
  L? freshLabel(C command) => null;

  /// Combines continuous edits while retaining resource ownership.
  C? merge(C previous, C next) => null;

  /// Whether a merged transition returned to its original state.
  bool isNoOp(C command) => false;

  /// Extra payload memory beyond the fixed command overhead.
  int memoryBytes(C command) => 0;
}
