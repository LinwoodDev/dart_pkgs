part of 'remote.dart';

bool _containsPath(String parent, String path) =>
    path == parent || path.startsWith(parent == '/' ? '/' : '$parent/');

/// A document can outlive a settings change that rebuilds its file system.
/// Keep a single writer per cache, including during transfers.
class _SyncQueue {
  static final _open = <String, WeakReference<_SyncQueue>>{};
  static final _opening = Lock();

  final File file;
  final String scope;
  final List<SyncOperation> operations;
  final changes = BehaviorSubject<List<SyncOperation>>();
  final lock = Lock();
  final downloads = <String, Object>{};
  Future<void>? running;
  Timer? retry;

  _SyncQueue(this.file, this.scope, this.operations) {
    notify();
  }

  static Future<_SyncQueue> open(RemoteFileSystem fs) async {
    final root = p.normalize(await fs.getDirectory());
    // Outside the document tree so listing, backup and sync never see the log.
    final file = File('$root.sync.json').absolute;
    final storage = fs.storage;
    final identity = jsonEncode([
      storage.identifier,
      storage.username,
      fs.config.currentCacheVariant,
      storage.buildVariantUri(variant: fs.config.currentPathVariant).toString(),
    ]);
    final scope = sha256.convert(utf8.encode(identity)).toString();
    return _opening.synchronized(() async {
      final current = _open[file.path]?.target;
      if (current != null && current.scope == scope) return current;
      if (current != null && current.operations.isNotEmpty) {
        throw StateError('This cache has pending changes for another remote');
      }
      final operations = <SyncOperation>[];
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString()) as Map;
        if (data['scope'] != scope) {
          throw StateError('This cache has pending changes for another remote');
        }
        for (final entry in data['operations'] as List) {
          final op = SyncOperation.fromJson(entry);
          if (op.retryable) op.resetForRetry();
          operations.add(op);
        }
      }
      final queue = _SyncQueue(file, scope, operations);
      _open.removeWhere((_, ref) => ref.target == null);
      _open[file.path] = WeakReference(queue);
      return queue;
    });
  }

  void notify() => changes.add(
    List.unmodifiable(
      operations.map((op) => SyncOperation.fromJson(op.toJson())),
    ),
  );

  Future<void> save() async {
    if (operations.isEmpty) {
      if (await file.exists()) await file.delete();
    } else {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode({'scope': scope, 'operations': operations}),
        flush: true,
      );
      await temp.rename(file.path);
    }
    notify();
  }

  bool covers(String path) =>
      operations.any((op) => op.paths.any((root) => _containsPath(root, path)));

  bool touches(String path) => operations.any((op) => op.touches(path));

  // A later operation must never overtake a failed MOVE, create or delete
  // on the same subtree. Unrelated paths can still make progress.
  SyncOperation? next(void Function() onRetry) {
    DateTime? wake;
    final blocked = <SyncOperation>[];
    for (final op in operations) {
      if (!blocked.any((earlier) => op.paths.any(earlier.touches))) {
        if (op.status == SyncOperationStatus.pending || op.shouldRetryNow) {
          return op;
        }
        // Keep the deadline from this scan. If it passes before the timer
        // is installed it must fire immediately, not disappear from the queue.
        if (op.status == SyncOperationStatus.failed) {
          final due = op.lastAttempt!.add(op.retryDelay);
          if (wake == null || due.isBefore(wake)) wake = due;
        }
      }
      blocked.add(op);
    }
    if (wake != null) retry = Timer(wake.difference(DateTime.now()), onRetry);
    return null;
  }

  void add(SyncOperation op) {
    downloads.removeWhere((path, _) => op.touches(path));
    if (op.type == SyncOperationType.update) {
      final last = operations.lastWhereOrNull(
        (other) => other.touches(op.path),
      );
      if (last != null &&
          last.type == SyncOperationType.update &&
          last.path == op.path &&
          last.status != SyncOperationStatus.inProgress) {
        // The cache already contains the latest bytes. Keep the original
        // create precondition even if autosave ran before the first upload.
        if (last.retryable) last.resetForRetry();
        return;
      }
    }
    operations.add(op);
  }

  // Pending writes read their bytes from the cache. Relocate them with the
  // local file so they run after its MOVE, including children of a directory.
  void relocate(String path, String? destination) {
    // A name introduced by an unsent create or move only exists locally.
    // Do not redirect older operations on a previous item at that name.
    final introduced = operations.lastIndexWhere(
      (op) => (op.path == path && op.createOnly) || op.destination == path,
    );
    var index = -1;
    final writes = <SyncOperation>[];
    downloads.removeWhere(
      (key, _) => _containsPath(key, path) || _containsPath(path, key),
    );
    operations.removeWhere((op) {
      index++;
      if (index < introduced) return false;
      if (introduced < 0 &&
          op.type != SyncOperationType.update &&
          op.type != SyncOperationType.createDir) {
        return false;
      }
      if (!op.paths.any((value) => _containsPath(path, value))) return false;
      writes.add(op);
      return true;
    });
    if (introduced < 0) {
      add(
        SyncOperation(
          destination == null
              ? SyncOperationType.delete
              : SyncOperationType.move,
          path,
          destination: destination,
        ),
      );
    }
    String rebase(String value) => _containsPath(path, value)
        ? destination! + value.substring(path.length)
        : value;
    for (final op in writes) {
      if (destination == null) {
        // An existing asset moved into a new local directory still has its
        // original server path until the MOVE has been sent.
        if (op.type == SyncOperationType.move &&
            !_containsPath(path, op.path)) {
          add(SyncOperation(SyncOperationType.delete, op.path));
        }
      } else {
        add(
          SyncOperation(
            op.type,
            rebase(op.path),
            destination: op.destination == null
                ? null
                : rebase(op.destination!),
            createOnly: op.createOnly,
            priority: op.priority,
          ),
        );
      }
    }
  }
}
