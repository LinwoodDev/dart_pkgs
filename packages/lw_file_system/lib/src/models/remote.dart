import 'package:lw_file_system/lw_file_system.dart';

enum FileSyncStatus { localLatest, remoteLatest, synced, conflict, offline }

typedef SyncFileSummary = ({FileSyncStatus? status, int pending, bool failed});

class SyncFile {
  static const Duration _modifiedTolerance = Duration(seconds: 2);

  final bool isDirectory;

  /// Only set when the server confirmed a collection. Its contents are
  /// synchronized individually, even when it has no modification date.
  final bool? directoryCached;
  final FileSyncStatus? revisionStatus;
  final AssetLocation location;
  final DateTime? localLastModified, syncedLastModified, remoteLastModified;

  const SyncFile({
    required this.isDirectory,
    this.directoryCached,
    this.revisionStatus,
    required this.location,
    required this.localLastModified,
    required this.syncedLastModified,
    this.remoteLastModified,
  });

  /// Include queued paths such as deletes, even without a cached file.
  static Map<String, SyncFile?> indexByPath(
    Iterable<SyncFile> files,
    Iterable<SyncOperation> operations,
  ) => {
    for (final op in operations)
      if (op.status != SyncOperationStatus.completed)
        op.destination ?? op.path: null,
    for (final file in files) file.path: file,
  };

  /// Summarize one filesystem, optionally restricted to a file or subtree.
  /// A missing status means no evidence, or transfers in both directions.
  static SyncFileSummary aggregateStatus(
    Iterable<SyncFile> files,
    Iterable<SyncOperation> operations, {
    String? path,
    bool isDirectory = false,
  }) {
    final target = path == null
        ? null
        : universalPathContext.canonicalize(path);
    final prefix = target == '/' ? '/' : '$target/';
    bool matches(String value) =>
        target == null ||
        value == target ||
        (isDirectory && value.startsWith(prefix));
    final statuses = <FileSyncStatus>{};
    final pending = <String>{};
    for (final file in files) {
      if (!matches(file.path)) continue;
      statuses.add(file.status);
      if (file.needsSync) pending.add(file.path);
    }
    var failed = false;
    for (final op in operations) {
      if (op.status == SyncOperationStatus.completed) continue;
      if (target != null && !op.touches(target)) continue;
      if (op.isConflict) {
        pending.add(op.path);
        statuses.add(FileSyncStatus.conflict);
        continue;
      }
      failed |= op.hasError;
      pending.add(op.destination ?? op.path);
      statuses.add(FileSyncStatus.localLatest);
    }
    if (statuses.length > 1) statuses.remove(FileSyncStatus.synced);
    final status = statuses.contains(FileSyncStatus.conflict)
        ? FileSyncStatus.conflict
        : statuses.contains(FileSyncStatus.offline)
        ? FileSyncStatus.offline
        : statuses.singleOrNull;
    return (status: status, pending: pending.length, failed: failed);
  }

  FileSyncStatus get status {
    bool isAfter(DateTime value, DateTime other) =>
        value.difference(other) > _modifiedTolerance;
    bool sameModified(DateTime value, DateTime other) =>
        value.difference(other).abs() <= _modifiedTolerance;

    if (revisionStatus case final status?) return status;
    if (directoryCached case final cached?) {
      return cached ? FileSyncStatus.synced : FileSyncStatus.remoteLatest;
    }
    if (remoteLastModified == null) {
      return FileSyncStatus.offline;
    }
    if (localLastModified == null) {
      return FileSyncStatus.remoteLatest;
    }

    if (sameModified(localLastModified!, remoteLastModified!)) {
      return FileSyncStatus.synced;
    }

    if (syncedLastModified == null) {
      return isAfter(localLastModified!, remoteLastModified!)
          ? FileSyncStatus.localLatest
          : FileSyncStatus.remoteLatest;
    }

    final localChanged = isAfter(localLastModified!, syncedLastModified!);
    final remoteChanged = isAfter(remoteLastModified!, syncedLastModified!);

    if (isDirectory && !localChanged && !remoteChanged) {
      return FileSyncStatus.synced;
    }

    if (localChanged && remoteChanged) {
      if (!isDirectory &&
          !sameModified(localLastModified!, remoteLastModified!)) {
        return FileSyncStatus.conflict;
      }
    }

    if (isAfter(localLastModified!, remoteLastModified!)) {
      return FileSyncStatus.localLatest;
    }
    if (isAfter(remoteLastModified!, localLastModified!)) {
      return FileSyncStatus.remoteLatest;
    }

    return FileSyncStatus.synced;
  }

  String get path => location.path;

  /// Whether this file needs syncing
  bool get needsSync =>
      status == FileSyncStatus.localLatest ||
      status == FileSyncStatus.remoteLatest ||
      status == FileSyncStatus.conflict;

  /// Whether this file has a conflict
  bool get hasConflict => status == FileSyncStatus.conflict;

  /// Whether this file is synced
  bool get isSynced => status == FileSyncStatus.synced;

  /// Whether this file is offline
  bool get isOffline => status == FileSyncStatus.offline;

  /// Time since last local modification
  Duration? get timeSinceLocalModified => localLastModified != null
      ? DateTime.now().difference(localLastModified!)
      : null;

  /// Time since last remote modification
  Duration? get timeSinceRemoteModified => remoteLastModified != null
      ? DateTime.now().difference(remoteLastModified!)
      : null;

  /// Time since last sync
  Duration? get timeSinceSync => syncedLastModified != null
      ? DateTime.now().difference(syncedLastModified!)
      : null;

  /// Copy with new values
  SyncFile copyWith({
    bool? isDirectory,
    AssetLocation? location,
    DateTime? localLastModified,
    DateTime? syncedLastModified,
    DateTime? remoteLastModified,
  }) {
    return SyncFile(
      isDirectory: isDirectory ?? this.isDirectory,
      directoryCached: directoryCached,
      revisionStatus: revisionStatus,
      location: location ?? this.location,
      localLastModified: localLastModified ?? this.localLastModified,
      syncedLastModified: syncedLastModified ?? this.syncedLastModified,
      remoteLastModified: remoteLastModified ?? this.remoteLastModified,
    );
  }

  @override
  String toString() =>
      'SyncFile(path: $path, status: $status, isDirectory: $isDirectory)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SyncFile &&
          runtimeType == other.runtimeType &&
          location == other.location;

  @override
  int get hashCode => location.hashCode;
}
