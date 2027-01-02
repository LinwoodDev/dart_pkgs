part of 'remote.dart';

/// An existing journal cannot safely be used with this storage.
class SyncQueueConflict extends StateError {
  SyncQueueConflict(super.message);
}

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
  final versions = <String, RemoteFileVersion>{};
  final changes = BehaviorSubject<List<SyncOperation>>();
  final lock = Lock();
  final downloads = <String, Object>{};
  final resolving = <String>{};
  Future<void>? running;
  Timer? retry;

  _SyncQueue(this.file, this.scope, this.operations);

  static String _scope(RemoteFileSystem fs, [String? variant]) {
    final storage = fs.storage;
    final identity = jsonEncode([
      storage.identifier,
      storage.username,
      fs.config.currentCacheVariant,
      storage
          .buildVariantUri(variant: variant ?? fs.config.currentPathVariant)
          .toString(),
    ]);
    return sha256.convert(utf8.encode(identity)).toString();
  }

  static bool _canMigrate(RemoteFileSystem fs, Object? scope) {
    final migration = fs.config.migrateFromRemoteRoot;
    return migration != null &&
        fs.storage.paths[fs.config.currentPathVariant] == migration.directory &&
        scope == _scope(fs, '');
  }

  static Iterable<SyncOperation> _entries(
    RemoteFileSystem fs,
    Map data,
    String scope,
  ) {
    final entries = (data['operations'] as List)
        .cast<Map<String, dynamic>>()
        .map(SyncOperation.fromJson);
    if (data['scope'] == scope) return entries;
    if (!_canMigrate(fs, data['scope'])) {
      throw SyncQueueConflict(
        'This cache has pending changes for another remote',
      );
    }
    return _importUploads(entries, fs.config.migrateFromRemoteRoot!.accepts);
  }

  static Future<String> cacheDirectory(RemoteFileSystem fs, String root) async {
    final scope = _scope(fs);
    final target = '$root.$scope';
    final oldJournal = File('$root.sync.json');
    return _opening.synchronized(() async {
      // A name alone is not evidence of ownership. Leave unidentified data
      // and other accounts' pending uploads untouched.
      if (!await oldJournal.exists()) return target;
      final data = jsonDecode(await oldJournal.readAsString()) as Map;
      if (data['scope'] != scope && !_canMigrate(fs, data['scope'])) {
        return target;
      }
      if (await File('$target.sync.json').exists()) {
        throw SyncQueueConflict('Cannot merge two local caches');
      }
      // Only queued writes prove ownership of bytes. Neighbouring files
      // could belong to a different account that once used this name.
      // Rename each file atomically and commit the journal last, so an
      // interruption can resume without replacing already moved files.
      for (final op in _entries(fs, data, scope).toList()) {
        if (op.type != SyncOperationType.update &&
            op.type != SyncOperationType.createDir) {
          continue;
        }
        final path = fs.normalizeRelativePath(op.path);
        final destination = p.join(target, path);
        if (!p.isWithin(target, destination)) {
          throw SyncQueueConflict('Invalid cache path: ${op.path}');
        }
        if (op.type == SyncOperationType.createDir) {
          await Directory(destination).create(recursive: true);
          continue;
        }
        final source = File(p.join(root, path));
        if (!await source.exists()) continue;
        if (await File(destination).exists()) {
          throw SyncQueueConflict('Cannot merge two versions of ${op.path}');
        }
        await Directory(p.dirname(destination)).create(recursive: true);
        await source.rename(destination);
      }
      await oldJournal.rename('$target.sync.json');
      return target;
    });
  }

  static Future<_SyncQueue> open(RemoteFileSystem fs, File file) async {
    final scope = _scope(fs);
    return _opening.synchronized(() async {
      final current = _open[file.path]?.target;
      if (current != null && current.scope == scope) return current;
      if (current != null && current.operations.isNotEmpty) {
        throw SyncQueueConflict(
          'This cache has pending changes for another remote',
        );
      }
      final operations = <SyncOperation>[];
      final queue = _SyncQueue(file, scope, operations);
      var migrating = false;
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString()) as Map;
        migrating = data['scope'] != scope;
        if (data['versions'] case final Map versions when !migrating) {
          for (final entry in versions.entries) {
            final version = entry.value;
            queue.versions[entry.key] = RemoteFileVersion(
              version['digest'],
              etag: version['etag'],
            );
          }
        }
        for (final op in _entries(fs, data, scope)) {
          // Previous journals had no revision history. Replaying a blind
          // overwrite could destroy changes made since the last session.
          if (data['versions'] == null &&
              !op.createOnly &&
              op.type == SyncOperationType.update) {
            queue.versions[op.path] = const RemoteFileVersion(null);
          }
          if (op.retryable) op.resetForRetry();
          operations.add(op);
        }
      }
      queue.notify();
      // Commit the new scope atomically before any network request. Never
      // infer additional uploads from the old cache's directory contents.
      if (migrating) await queue.save();
      _open.removeWhere((_, ref) => ref.target == null);
      _open[file.path] = WeakReference(queue);
      return queue;
    });
  }

  static Iterable<SyncOperation> _importUploads(
    Iterable<SyncOperation> entries,
    bool Function(SyncOperation) accepts,
  ) {
    // Transfer only the last local value. Old deletes must not remove
    // another device's files at the new destination.
    final uploads = <String, SyncOperation>{};
    for (final op in entries) {
      if (op.type == SyncOperationType.move || !accepts(op)) {
        throw SyncQueueConflict('Cannot migrate operation on ${op.path}');
      }
      uploads.remove(op.path);
      if (op.type == SyncOperationType.update) {
        uploads[op.path] = SyncOperation(
          op.type,
          op.path,
          createdAt: op.createdAt,
          priority: op.priority,
          createOnly: true,
        );
      }
    }
    return uploads.values;
  }

  void notify() => changes.add(
    List.unmodifiable(
      operations.map((op) => SyncOperation.fromJson(op.toJson())),
    ),
  );

  Future<void> save() async {
    if (operations.isEmpty && versions.isEmpty) {
      if (await file.exists()) await file.delete();
    } else {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode({
          'scope': scope,
          'operations': operations,
          'versions': versions,
        }),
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
      // If the previous delete was conditional, a newer server revision
      // can still occupy the freed name. A replacement must be a create.
      if (last != null &&
          (last.type == SyncOperationType.delete ||
              last.type == SyncOperationType.move) &&
          _containsPath(last.path, op.path)) {
        op.createOnly = true;
      }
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

  void forgetVersions(String path, [String? destination]) {
    for (final old
        in versions.keys.where((key) => _containsPath(path, key)).toList()) {
      final version = versions.remove(old)!;
      if (destination != null) {
        versions[destination + old.substring(path.length)] = version;
      }
    }
  }

  // Pending uploads read the latest bytes from the cache. Move them with
  // the local file, but preserve the order in which server names become free.
  void relocate(String path, String? destination) {
    downloads.removeWhere(
      (key, _) => _containsPath(key, path) || _containsPath(path, key),
    );
    final introduced = operations.lastIndexWhere(
      (op) => (op.path == path && op.createOnly) || op.destination == path,
    );
    // A swap needs its temporary name until the other MOVE has run. Likewise,
    // a child moved out of a directory must survive deletion of its parent.
    bool requiresOriginalMove(SyncOperation op) =>
        (destination != null && op.touches(destination)) ||
        (op.type == SyncOperationType.move &&
            _containsPath(path, op.path) &&
            !_containsPath(path, op.destination!));
    final rewrite =
        introduced >= 0 &&
        (operations[introduced].type == SyncOperationType.update ||
            (!operations[introduced].uncertain &&
                !operations.skip(introduced + 1).any(requiresOriginalMove)));
    String rebase(String value) => _containsPath(path, value)
        ? destination! + value.substring(path.length)
        : value;
    final deferred = <SyncOperation>[];
    final original = operations.toList();
    operations.clear();
    for (final (index, op) in original.indexed) {
      if (index < introduced ||
          !op.paths.any((value) => _containsPath(path, value)) ||
          (!rewrite && op.type != SyncOperationType.update)) {
        operations.add(op);
        continue;
      }
      if (destination == null) {
        // An asset moved into a local directory still has its original
        // server path, but its version follows the local destination.
        if (op.type == SyncOperationType.move &&
            !_containsPath(path, op.path)) {
          add(
            SyncOperation(
              SyncOperationType.delete,
              op.path,
              expected: versions[op.destination],
            ),
          );
        }
        continue;
      }
      final moved = SyncOperation(
        op.type,
        rebase(op.path),
        destination: op.destination == null ? null : rebase(op.destination!),
        createOnly: op.createOnly,
        expected: op.expected,
        priority: op.priority,
      );
      if (moved.path == moved.destination) continue;
      if (rewrite && op.type != SyncOperationType.update) {
        add(moved);
      } else {
        deferred.add(moved);
      }
    }
    if (!rewrite) {
      add(
        SyncOperation(
          destination == null
              ? SyncOperationType.delete
              : SyncOperationType.move,
          path,
          destination: destination,
          expected: destination == null ? versions[path] : null,
        ),
      );
    }
    for (final write in deferred) {
      add(write);
    }
    forgetVersions(path, destination);
  }
}
