import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:lw_file_system/lw_file_system.dart' hide FileSystemEntity;
import 'package:path/path.dart' as p;
import 'package:rxdart/rxdart.dart';
import 'package:synchronized/synchronized.dart';

part 'remote_queue.dart';

extension RemoteStorageIdentity on RemoteStorage {
  /// Whether a running sync can keep using this storage's configuration.
  bool hasSameSyncConfiguration(ExternalStorage other) =>
      other is RemoteStorage &&
      identifier == other.identifier &&
      url == other.url &&
      username == other.username &&
      certificateSha1 == other.certificateSha1 &&
      lastSynced == other.lastSynced &&
      mapEquals(paths, other.paths) &&
      const DeepCollectionEquality().equals(pinnedPaths, other.pinnedPaths);

  /// Local identity independent of mutable settings such as pins and icons.
  /// The display name alone can be reused for a different account.
  String get connectionKey => sha256
      .convert(
        utf8.encode(jsonEncode([identifier, username, url, getBasePath()])),
      )
      .toString();
}

/// Version of the bytes actually read or acknowledged by the server.
/// The digest also binds an open editor to its original content.
class RemoteFileVersion {
  /// Null only for edits recovered from a journal without a known base.
  final String? digest;
  final String? etag;

  const RemoteFileVersion(this.digest, {this.etag});

  factory RemoteFileVersion.fromBytes(Uint8List data, {String? etag}) =>
      RemoteFileVersion(sha512256.convert(data).toString(), etag: etag);

  Map<String, String> toJson() => {'digest': ?digest, 'etag': ?etag};
}

class VersionedRemoteFile extends RawFileSystemFile {
  final RemoteFileVersion version;

  VersionedRemoteFile(
    super.location, {
    required Uint8List data,
    String? etag,
    super.lastModified,
    super.creationTime,
    super.size,
  }) : version = RemoteFileVersion.fromBytes(data, etag: etag),
       super(data: data);
}

/// Types of network errors that can occur
enum NetworkErrorType {
  /// Connection failed (no network, host unreachable)
  connection,

  /// Request timed out
  timeout,

  /// SSL/TLS certificate error
  ssl,

  /// Authentication failed
  authentication,

  /// Server error (5xx)
  server,

  /// Client error (4xx)
  client,

  /// Unknown error
  unknown,
}

/// Exception thrown when a network operation fails
class NetworkException implements Exception {
  final String message;
  final NetworkErrorType type;
  final Object? originalException;
  final int? statusCode;

  const NetworkException(
    this.message, {
    this.type = NetworkErrorType.unknown,
    this.originalException,
    this.statusCode,
  });

  /// Whether this error is likely recoverable by retrying
  bool get isRecoverable => switch (type) {
    NetworkErrorType.connection => true,
    NetworkErrorType.timeout => true,
    NetworkErrorType.server => true,
    NetworkErrorType.authentication => false,
    NetworkErrorType.ssl => false,
    NetworkErrorType.client => statusCode == 423 || statusCode == 429,
    NetworkErrorType.unknown => true,
  };

  @override
  String toString() => 'NetworkException: $message (type: $type)';
}

class NotModifiedException implements Exception {}

class _FullSyncProgress {
  final Set<String> paths;
  final visited = <String>{};
  final uploaded = <String>{};
  int processedFiles = 0;
  int errors = 0;

  _FullSyncProgress(Iterable<String> paths) : paths = paths.toSet();
}

abstract class RemoteFileSystem extends DirectoryFileSystem {
  @override
  RemoteStorage get storage;

  RemoteFileSystem({required super.config, super.createDefault});

  ({String root, String path})? _scopedDirectory;

  @override
  Future<String> getDirectory() async {
    final root = await super.getDirectory();
    if (!config.scopeRemoteCache) return root;
    final cached = _scopedDirectory;
    if (cached?.root == root) return cached!.path;
    final path = await _SyncQueue.cacheDirectory(this, p.normalize(root));
    _scopedDirectory = (root: root, path: path);
    return path;
  }

  final client = HttpClient();

  /// Default timeout for HTTP requests
  static const Duration defaultTimeout = Duration(seconds: 30);

  /// Timeout for file upload/download operations (longer)
  static const Duration transferTimeout = Duration(minutes: 5);

  /// Only a clean cache entry can validate a conditional download.
  @protected
  String? cachedEtag(String path) {
    final queue = _queue;
    path = normalizePath(path);
    if (queue == null || queue.covers(path)) return null;
    return queue.versions[path]?.etag;
  }

  Future<RawFileSystemEntity?> fetchRemoteAsset(
    String path, {
    bool readData = true,
    DateTime? currentLastModified,
    int? currentSize,
  });

  @override
  Future<RawFileSystemEntity?> readAsset(
    String path, {
    bool readData = true,
    bool forceRemote = false,
  }) async {
    path = normalizePath(path);
    final queue = await _loadQueue();
    if (!forceRemote && queue.covers(path)) {
      return getCachedContent(
        path,
        readData: readData,
        includeDirectories: true,
      );
    }
    final revalidate = !forceRemote && isOnline && !isPathPinned(path);
    final cached = await getCachedContent(
      path,
      readData: readData && !revalidate,
    );
    if (cached != null && !forceRemote) {
      if (!revalidate) return cached;
      // An unpinned file can still be cached after a local save. Validate it
      // on open and use the same guarded cache update as a background sync.
      try {
        if (!readData) {
          return await readAsset(path, readData: false, forceRemote: true);
        }
        return await _download(path, forRead: true);
      } on NetworkException {
        return getCachedContent(path, readData: readData);
      }
    }

    NetworkException? error;
    RawFileSystemEntity? asset;

    // A forced read also acts as a connectivity probe while offline. Normal
    // reads can then use the cached directory immediately after a connection
    // failure instead of waiting for the same request to time out each time.
    if (isOnline || forceRemote) {
      DateTime? currentLastModified;
      int? currentSize;

      if (cached != null && cached is RawFileSystemFile) {
        currentSize = cached.size ?? cached.data?.length;
        currentLastModified =
            cached.lastModified ?? await getCachedFileModified(path);
      }

      try {
        asset = await fetchRemoteAsset(
          path,
          readData: readData,
          currentLastModified: currentLastModified,
          currentSize: currentSize,
        );
        setOnlineStatus(true);
      } on NotModifiedException {
        setOnlineStatus(true);
        if (cached != null) return cached;
      } on NetworkException catch (e) {
        setOnlineStatus(false);
        _probeOnSync = true;
        error = e;
      }
    } else {
      error = const NetworkException(
        'Offline',
        type: NetworkErrorType.connection,
      );
    }

    if (!forceRemote &&
        asset is RawFileSystemDirectory &&
        queue.touches(path)) {
      // Overlay only recorded local changes. Other cached entries may have
      // been intentionally removed on the server.
      final local = await getCachedContent(
        path,
        includeDirectories: true,
        readData: false,
      );
      final children = {
        for (final child in asset.assets)
          if (!queue.covers(normalizePath(child.path))) child.path: child,
        if (local is RawFileSystemDirectory)
          for (final child in local.assets)
            if (queue.touches(child.path)) child.path: child,
      };
      return asset.withAssets(children.values.toList());
    }
    if (!forceRemote && asset is VersionedRemoteFile) {
      // Unpinned files can be opened without going through _download.
      final version = asset.version;
      await queue.lock.synchronized(() async {
        if (queue.covers(path) ||
            await File(await getAbsolutePath(path)).exists()) {
          return;
        }
        // There is no local file to restore until this editor saves.
        queue.versions[path] = version;
      });
    }
    if (asset != null) return asset;
    // A transfer must distinguish a missing server resource from a cached
    // file or a directory containing only some of the original children.
    if (forceRemote) {
      if (error != null) throw error;
      return null;
    }

    // Try to recover from cache (directories)
    final cachedDir = await getCachedContent(
      path,
      includeDirectories: true,
      readData: readData,
    );
    if (cachedDir != null) return cachedDir;

    if (error != null) throw error;

    return null;
  }

  Future<HttpClientResponse?> createRequest(
    List<String> path, {
    String method = 'GET',
    List<int>? bodyBytes,
    String? body,
    Map<String, String>? headers,
    Duration? timeout,
  }) async {
    final url = storage.buildVariantUri(
      variant: config.currentPathVariant,
      path: path,
    );
    if (url == null) return null;
    return createUriRequest(
      url,
      method: method,
      bodyBytes: bodyBytes,
      body: body,
      headers: headers,
      timeout: timeout,
    );
  }

  @protected
  Future<HttpClientResponse> createUriRequest(
    Uri url, {
    String method = 'GET',
    List<int>? bodyBytes,
    String? body,
    Map<String, String>? headers,
    Duration? timeout,
  }) async {
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) =>
            String.fromCharCodes(cert.sha1) == storage.certificateSha1;

    // Set connection timeout
    client.connectionTimeout = timeout ?? defaultTimeout;

    try {
      final request = await client.openUrl(method, url);
      final password = await config.passwordStorage?.read(storage);
      if (password != null) {
        request.headers.add(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('${storage.username}:$password'))}',
        );
      }
      if (headers != null) {
        headers.forEach((key, value) {
          request.headers.add(key, value);
        });
      }
      if (body != null) {
        final bytes = utf8.encode(body);
        request.headers.add('Content-Length', bytes.length.toString());
        request.add(bytes);
      } else if (bodyBytes != null) {
        request.headers.add('Content-Length', bodyBytes.length.toString());
        request.add(bodyBytes);
      }
      return await request.close().timeout(
        timeout ?? defaultTimeout,
        onTimeout: () => throw TimeoutException(
          'Request timed out',
          timeout ?? defaultTimeout,
        ),
      );
    } on SocketException catch (e) {
      throw NetworkException(
        'Network error: ${e.message}',
        type: NetworkErrorType.connection,
        originalException: e,
      );
    } on TimeoutException catch (e) {
      throw NetworkException(
        'Request timed out',
        type: NetworkErrorType.timeout,
        originalException: e,
      );
    } on HandshakeException catch (e) {
      throw NetworkException(
        'SSL/TLS handshake failed: ${e.message}',
        type: NetworkErrorType.ssl,
        originalException: e,
      );
    } on HttpException catch (e) {
      throw NetworkException(
        'HTTP error: ${e.message}',
        type: NetworkErrorType.connection,
        originalException: e,
      );
    }
  }

  Future<Uint8List> getBodyBytes(HttpClientResponse response) async {
    final BytesBuilder builder = BytesBuilder(copy: false);
    await for (var chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<String> getBodyString(HttpClientResponse response) async {
    return utf8.decode(await getBodyBytes(response));
  }

  Future<RawFileSystemEntity?> getCachedContent(
    String path, {
    bool includeDirectories = false,
    bool readData = true,
  }) async {
    final absolutePath = await getAbsolutePath(path);
    final file = File(absolutePath);
    final stat = await file.stat();

    // Only return cached content for files, not directories (unless requested).
    // Directories should always be fetched from remote to get the full listing,
    // otherwise we'd only see locally cached files and miss remote-only files.
    if (stat.type == FileSystemEntityType.file) {
      return RawFileSystemFile(
        AssetLocation(remote: storage.identifier, path: path),
        data: readData ? await file.readAsBytes() : null,
        cached: true,
        lastModified: stat.modified,
        size: stat.size,
      );
    }

    if (includeDirectories && stat.type == FileSystemEntityType.directory) {
      final directory = Directory(absolutePath);
      final cacheDir = await getDirectory();
      return RawFileSystemDirectory(
        AssetLocation(remote: storage.identifier, path: path),
        assets: await directory
            .list()
            .map((e) {
              final childPath = normalizePath(
                p.relative(e.path, from: cacheDir),
              );
              if (e is File) {
                return RawFileSystemFile(
                  AssetLocation(remote: storage.identifier, path: childPath),
                  cached: true,
                );
              }
              if (e is Directory) {
                return RawFileSystemDirectory(
                  AssetLocation(remote: storage.identifier, path: childPath),
                );
              }
              return null;
            })
            .whereNotNull()
            .toList(),
      );
    }
    return null;
  }

  Future<void> _ensureCacheRootDirectory() async {
    final cacheRoot = await getDirectory();
    final cacheRootFile = File(cacheRoot);
    if (await cacheRootFile.exists()) {
      // A directory response must never be cached as the root file. Repair
      // caches created by clients that previously misclassified a WebDAV
      // collection returned from GET as a regular file.
      await cacheRootFile.delete();
    }
    await Directory(cacheRoot).create(recursive: true);
  }

  Future<void> cacheContent(
    String path,
    Uint8List content, {
    DateTime? modified,
  }) async {
    await _ensureCacheRootDirectory();
    var absolutePath = await getAbsolutePath(path);
    var file = File(absolutePath);
    final directory = Directory(absolutePath);
    if (await directory.exists()) {
      throw FileSystemException('Cannot write a file over a directory', path);
    }
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await temp.writeAsBytes(content, flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
    if (modified != null) {
      await file.setLastModified(modified);
    }
  }

  Future<void> deleteCachedContent(String path) async {
    path = normalizePath(path);
    final queue = await _loadQueue();
    await queue.lock.synchronized(() async {
      final root = await getDirectory();
      bool retained(String key) => queue.covers(key) || isPathPinned(key);
      bool remove(String key) => _containsPath(path, key) && !retained(key);
      queue.downloads.removeWhere((key, _) => remove(key));
      Future<void> evict(String key, String absolute) async {
        if (retained(key)) return;
        final type = await FileSystemEntity.type(absolute, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          final directory = Directory(absolute);
          await for (final entry in directory.list(followLinks: false)) {
            await evict(
              normalizePath(p.relative(entry.path, from: root)),
              entry.path,
            );
          }
          if (key != '/' && await directory.list().isEmpty) {
            await directory.delete();
          }
        } else if (type == FileSystemEntityType.file) {
          await File(absolute).delete();
        }
      }

      await evict(path, await getAbsolutePath(path));
      final before = queue.versions.length;
      queue.versions.removeWhere((key, _) => remove(key));
      if (queue.versions.length != before) await queue.save();
    });
  }

  Future<void> clearCachedContent() async {
    final queue = await _loadQueue();
    await queue.lock.synchronized(() async {
      if (queue.operations.isNotEmpty) {
        throw StateError('Cannot clear a cache with pending changes');
      }
      queue.downloads.clear();
      await _deleteCacheDirectory();
      queue.versions.clear();
      await queue.save();
    });
  }

  Future<void> _deleteCacheDirectory() async {
    var cacheDir = await getDirectory();
    var directory = Directory(cacheDir);
    final exists = await directory.exists();
    int maxRetries = 5;
    int retryCount = 0;

    while (exists && retryCount < maxRetries) {
      try {
        await directory.delete(recursive: true);
        // Directory deleted successfully, exit loop
        return;
      } on FileSystemException catch (e) {
        if (e.osError?.errorCode == 32) {
          // Directory in use, retry after a short delay
          await Future.delayed(const Duration(seconds: 5));
          retryCount++;
        } else if (e.osError?.errorCode == 2) {
          // Directory not found, exit loop
          return;
        } else {
          // Handle unexpected FileSystemException, allowing it to propagate
          rethrow;
        }
      }
    }
    if (retryCount >= maxRetries) {
      throw Exception(
        'Maximum retry limit reached, directory might still be in use.',
      );
    }
  }

  Future<Map<String, Uint8List>> getCachedFiles() async {
    var cacheDir = await getDirectory();
    var files = <String, Uint8List>{};
    var dir = Directory(cacheDir);
    var list = await dir.list().toList();
    for (var file in list) {
      if (file is File) {
        var name = normalizePath(p.relative(file.path, from: cacheDir));
        var content = await file.readAsBytes();
        files[name] = content;
      }
    }
    return files;
  }

  Future<DateTime?> getCachedFileModified(String path) async {
    var absolutePath = await getAbsolutePath(path);
    final file = File(absolutePath);
    if (await file.exists()) {
      return file.lastModified();
    }
    final directory = Directory(absolutePath);
    if (await directory.exists()) {
      return storage.lastSynced;
    }
    return null;
  }

  Future<Map<String, DateTime>> getCachedFileModifieds() async {
    var cacheDir = await getDirectory();
    var files = <String, DateTime>{};
    var dir = Directory(cacheDir);
    var list = await dir.list().toList();
    for (final file in list) {
      final name = normalizePath(p.relative(file.path, from: cacheDir));
      final modified = await getCachedFileModified(name);
      if (modified != null) {
        files[name] = modified;
      }
    }
    return files;
  }

  Future<DateTime?> getRemoteFileModified(String path) async => null;

  @protected
  Future<({bool isDirectory, DateTime? modified, String? etag})>
  getRemoteMetadata(String path) async => (
    isDirectory: false,
    modified: await getRemoteFileModified(path),
    etag: null,
  );

  Future<SyncFile> getSyncFile(String path) async {
    path = normalizePath(path);
    final remote = isOnline || _fullSyncProgress != null
        ? await getRemoteMetadata(path)
        : null;
    final local = await FileStat.stat(await getAbsolutePath(path));
    final directory = local.type == FileSystemEntityType.directory;
    final collection = remote?.isDirectory == true;
    FileSyncStatus? revisionStatus;
    if (!collection &&
        local.type == FileSystemEntityType.file &&
        remote?.etag != null) {
      final queue = await _loadQueue();
      final version = queue.versions[path];
      if (!queue.covers(path) && version?.etag != null) {
        if (version!.etag == remote!.etag) {
          revisionStatus = FileSyncStatus.synced;
        } else {
          // A different ETag wins over timestamps, even within one second.
          final bytes = await File(await getAbsolutePath(path)).readAsBytes();
          revisionStatus =
              RemoteFileVersion.fromBytes(bytes).digest == version.digest
              ? FileSyncStatus.remoteLatest
              : FileSyncStatus.conflict;
        }
      }
    }

    return SyncFile(
      isDirectory: collection || directory,
      directoryCached: collection ? directory : null,
      revisionStatus: revisionStatus,
      location: AssetLocation(remote: storage.identifier, path: path),
      localLastModified: directory
          ? storage.lastSynced
          : local.type == FileSystemEntityType.file
          ? local.modified
          : null,
      remoteLastModified: remote?.modified,
      syncedLastModified: storage.lastSynced,
    );
  }

  Future<List<SyncFile>> getSyncFiles() async {
    var files = <SyncFile>[];
    var cacheDir = await getDirectory();
    var dir = Directory(cacheDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    var list = await dir.list().toList();
    for (var file in list) {
      if (file is File) {
        var name = normalizePath(p.relative(file.path, from: cacheDir));
        var localLastModified = await file.lastModified();
        var remoteLastModified = await getRemoteFileModified(name);
        var syncedLastModified = storage.lastSynced;
        files.add(
          SyncFile(
            isDirectory: false,
            location: AssetLocation(remote: storage.identifier, path: name),
            localLastModified: localLastModified,
            remoteLastModified: remoteLastModified,
            syncedLastModified: syncedLastModified,
          ),
        );
      }
    }
    return files;
  }

  bool _isPaused = false;
  bool _isOnline = true;
  // A failed request can recover without a platform connectivity event.
  bool _probeOnSync = false;

  /// Stream controller for sync events
  final _syncEventController = BehaviorSubject<SyncEvent>();

  _FullSyncProgress? _fullSyncProgress;

  /// Progress controller for sync progress updates
  final _progressController = BehaviorSubject<SyncProgress>.seeded(
    const SyncProgress(),
  );

  /// Stream controller for conflicts that need manual resolution
  final _conflictController = StreamController<SyncConflict>.broadcast();

  /// Pending conflicts waiting for resolution
  final Map<String, SyncConflict> _pendingConflicts = {};

  /// Optional callback for resolving conflicts automatically
  ConflictResolver? onConflict;

  /// Stream of sync events for UI updates
  Stream<SyncEvent> get syncEvents => _syncEventController.stream;

  /// Stream of sync progress updates
  Stream<SyncProgress> get progressStream => _progressController.stream;

  /// Current sync progress
  SyncProgress get currentProgress => _progressController.value;

  /// Stream of conflicts that need resolution
  Stream<SyncConflict> get conflictStream => _conflictController.stream;

  /// List of pending conflicts waiting for resolution
  List<SyncConflict> get pendingConflicts => _pendingConflicts.values.toList();

  /// Whether there are pending conflicts
  bool get hasConflicts => _pendingConflicts.isNotEmpty;

  /// Current sync status
  bool get isSyncing => _queue?.running != null;
  bool get isPaused => _isPaused;
  bool get isOnline => _isOnline;

  _SyncQueue? _queue;
  Future<_SyncQueue> _loadQueue() async {
    // The application may move its data directory while a client is open.
    final root = p.normalize(await getDirectory());
    final file = File('$root.sync.json').absolute;
    final current = _queue;
    if (current != null && current.file.path == file.path) return current;
    return _queue = await _SyncQueue.open(this, file);
  }

  /// Changes waiting for the server, including failed and active transfers.
  Stream<List<SyncOperation>> get operationsStream async* {
    final queue = await _loadQueue();
    yield* queue.changes;
  }

  /// Number of pending operations
  int get pendingOperationsCount =>
      _queue?.operations
          .where(
            (op) =>
                op.status == SyncOperationStatus.pending ||
                op.isConflict ||
                op.status == SyncOperationStatus.failed,
          )
          .length ??
      0;

  int get failedOperationsCount =>
      _queue?.operations
          .where((op) => !op.isConflict && op.hasPermanentlyFailed)
          .length ??
      0;

  Future<void> _record(
    Future<void> Function(_SyncQueue queue) change, {
    String? relocating,
  }) async {
    final queue = await _loadQueue();
    // A transfer already using the old path must settle before its local
    // bytes can be moved. Regular edits can continue during network I/O.
    while (!await queue.lock.synchronized(() async {
      if (relocating != null &&
          queue.operations.any(
            (op) => op.isConflict && op.touches(relocating),
          )) {
        throw FileSystemException(
          'Resolve the conflict before moving or deleting',
          relocating,
        );
      }
      if (relocating != null &&
          queue.operations.any(
            (op) =>
                op.status == SyncOperationStatus.inProgress &&
                op.touches(relocating),
          )) {
        return false;
      }
      await change(queue);
      await queue.save();
      return true;
    })) {
      await queue.running;
    }
    _scheduleSync();
  }

  void pauseSync() {
    _isPaused = true;
    _syncEventController.add(const SyncEvent(type: SyncEventType.paused));
  }

  void resumeSync() {
    _isPaused = false;
    _syncEventController.add(const SyncEvent(type: SyncEventType.resumed));
    _scheduleSync();
  }

  void setOnlineStatus(bool online) {
    _probeOnSync = false;
    if (online == _isOnline) return;
    _isOnline = online;
    _syncEventController.add(
      SyncEvent(
        type: SyncEventType.connectivityChanged,
        message: SyncMessage(
          online ? SyncMessageType.backOnline : SyncMessageType.offline,
        ),
      ),
    );
    if (online) _scheduleSync(reconnect: true);
  }

  void retryFailedOperations() => _scheduleSync(retryAll: true);

  Future<void> clearFailedOperations() async {
    await _record((queue) async {
      queue.operations.removeWhere(
        (op) => op.hasPermanentlyFailed && !op.isConflict,
      );
    });
  }

  void _scheduleSync({bool reconnect = false, bool retryAll = false}) {
    unawaited(
      _drain(reconnect: reconnect, retryAll: retryAll).catchError((
        Object error,
      ) {
        _syncEventController.add(
          SyncEvent(
            type: SyncEventType.error,
            message: SyncMessage(SyncMessageType.syncFailed, error: error),
          ),
        );
      }),
    );
  }

  Future<void> _drain({bool reconnect = false, bool retryAll = false}) async {
    final queue = await _loadQueue();
    if (reconnect || retryAll) {
      for (final op in queue.operations) {
        // A genuine name collision needs a different destination.
        if (op.hasError &&
            (op.retryable ||
                (retryAll &&
                    op.lastStatusCode != HttpStatus.preconditionFailed))) {
          op.resetForRetry();
        }
      }
    }
    if (_isPaused || !_isOnline) return;
    await (queue.running ??= _processQueue(
      queue,
    ).whenComplete(() => queue.running = null));
  }

  Future<void> _processQueue(_SyncQueue queue) async {
    queue.retry?.cancel();
    var started = false;
    try {
      while (!_isPaused && _isOnline) {
        final op = await queue.lock.synchronized(() {
          final next = queue.next(_scheduleSync);
          if (next != null) {
            next.markInProgress();
            queue.notify();
          }
          return next;
        });
        if (op == null) break;
        if (!started) {
          started = true;
          _syncEventController.add(
            const SyncEvent(type: SyncEventType.started),
          );
        }
        _syncEventController.add(
          SyncEvent(
            type: SyncEventType.fileStarted,
            path: op.path,
            operation: op,
          ),
        );
        Object? failure;
        RemoteFileVersion? version;
        try {
          version = await _executeOperation(op, queue);
        } catch (error) {
          failure = error;
        }
        await queue.lock.synchronized(() async {
          if (failure == null) {
            if (version != null) queue.versions[op.path] = version;
            op.markCompleted();
            queue.operations.removeWhere((entry) => identical(entry, op));
          } else {
            final error = failure;
            op.lastStatusCode = error is NetworkException
                ? error.statusCode
                : null;
            if (error is NetworkException &&
                (error.type == NetworkErrorType.connection ||
                    error.type == NetworkErrorType.timeout)) {
              op.uncertain = true;
            }
            op.isConflict =
                op.type == SyncOperationType.update &&
                (!op.createOnly || op.uncertain) &&
                error is NetworkException &&
                error.statusCode == HttpStatus.preconditionFailed;
            op.markFailed(
              error.toString(),
              recoverable: error is NetworkException && error.isRecoverable,
            );
          }
          await queue.save();
        });
        if (op.isConflict) {
          await _loadUploadConflict(queue, op);
          if (op.status == SyncOperationStatus.pending) continue;
          if (op.status == SyncOperationStatus.completed) failure = null;
        }
        _syncEventController.add(
          SyncEvent(
            type: failure == null
                ? SyncEventType.fileCompleted
                : SyncEventType.fileFailed,
            path: op.path,
            operation: op,
            message: failure == null
                ? null
                : SyncMessage(SyncMessageType.syncFailed, error: failure),
          ),
        );
      }
    } finally {
      if (started) {
        _syncEventController.add(
          const SyncEvent(type: SyncEventType.completed),
        );
      }
    }
  }

  /// Execute a single sync operation
  Future<RemoteFileVersion?> _executeOperation(
    SyncOperation op,
    _SyncQueue queue,
  ) async {
    switch (op.type) {
      case SyncOperationType.update:
        final file = File(await getAbsolutePath(op.path));
        final data = await file.readAsBytes();
        return uploadVersion(
          op.path,
          data,
          createOnly: op.createOnly,
          expected: op.createOnly ? null : queue.versions[op.path],
        );
      case SyncOperationType.delete:
        if (op.expected case final expected?) {
          await deleteVersion(op.path, expected);
        } else {
          await deleteRemoteAsset(op.path);
        }
        break;
      case SyncOperationType.move:
        if (op.destination case final target?) {
          if (!op.uncertain ||
              !await _moveAlreadyApplied(queue, op.path, target)) {
            await moveRemoteAsset(op.path, target);
          }
        }
        break;
      case SyncOperationType.createDir:
        await createRemoteDirectory(op.path);
        break;
    }
    return null;
  }

  // If the server lost the MOVE response, either name may now belong to
  // someone else. Verify the original content before replaying or accepting
  // the move. An unverified move must keep dependent writes blocked.
  Future<bool> _moveAlreadyApplied(
    _SyncQueue queue,
    String source,
    String target,
  ) async {
    final original = await fetchRemoteAsset(source, readData: false);
    final moved = original == null;
    final remotePath = moved ? target : source;
    final remote = original ?? await fetchRemoteAsset(target, readData: false);
    final local = await getAbsolutePath(target);
    final directory = Directory(local);
    final isDirectory = await directory.exists();
    if (remote == null || (remote is RawFileSystemDirectory) != isDirectory) {
      throw FileSystemException('Cannot verify interrupted move', target);
    }

    // Only the locally cached subset of a directory may be available.
    final files = isDirectory
        ? directory
              .list(recursive: true, followLinks: false)
              .where((e) => e is File)
        : Stream<FileSystemEntity>.value(File(local));
    var verified = false;
    await for (final file in files) {
      final suffix = isDirectory
          ? '/${p.relative(file.path, from: local).replaceAll("\\", "/")}'
          : '';
      final key = '$target$suffix';
      if (queue.operations.any((op) => op.createOnly && op.path == key)) {
        continue;
      }
      final expected =
          queue.versions[key]?.digest ??
          RemoteFileVersion.fromBytes(
            await File(file.path).readAsBytes(),
          ).digest;
      final server = await fetchRemoteAsset('$remotePath$suffix');
      if (server is! VersionedRemoteFile || server.version.digest != expected) {
        throw FileSystemException('Different file after interrupted move', key);
      }
      verified = true;
    }
    if (!verified) {
      throw FileSystemException('Cannot verify interrupted move', target);
    }
    return moved;
  }

  Future<void> uploadFile(String path, Uint8List data);

  /// Send a new revision and return the server's acknowledgement.
  @protected
  Future<RemoteFileVersion?> uploadVersion(
    String path,
    Uint8List data, {
    bool createOnly = false,
    RemoteFileVersion? expected,
  }) async {
    if (expected != null) {
      throw UnsupportedError('Conditional uploads are unavailable');
    }
    if (createOnly) {
      await uploadNewFile(path, data);
    } else {
      await uploadFile(path, data);
    }
    return null;
  }

  /// Create without overwriting an asset that was unknown while offline.
  Future<void> uploadNewFile(String path, Uint8List data) async {
    if (await fetchRemoteAsset(path, readData: false) != null) {
      throw FileSystemException('Asset exists', path);
    }
    await uploadFile(path, data);
  }

  @protected
  Future<void> deleteVersion(String path, RemoteFileVersion expected) =>
      throw UnsupportedError('Conditional deletes are unavailable');

  Future<void> deleteRemoteAsset(String path);
  Future<void> moveRemoteAsset(String path, String newPath);
  Future<void> createRemoteDirectory(String path);

  /// Perform a full bidirectional sync for a path
  /// Returns a list of sync results
  Future<List<SyncResult>> syncPath(
    String path, {
    ConflictResolution conflictResolution = ConflictResolution.keepBoth,
    bool recursive = true,
  }) async {
    path = normalizePath(path);
    final progress = _fullSyncProgress;
    if (progress == null) {
      return _syncPath(
        path,
        conflictResolution: conflictResolution,
        recursive: recursive,
      );
    }
    if (!progress.visited.add(path)) return [];
    // A queued PUT has already been counted. Its server timestamp may
    // still differ from the offline edit, even in this same sync.
    if (progress.uploaded.contains(path)) {
      if (storage.lastSynced != null) {
        final file = await getSyncFile(path);
        if (file.status == FileSyncStatus.conflict) {
          await _handleConflictWithResolver(path, file, conflictResolution);
        }
      }
      return [];
    }
    progress.paths.add(path);
    _updateFullSyncProgress(progress, currentFile: path);
    _syncEventController.add(
      SyncEvent(
        type: SyncEventType.fileStarted,
        path: path,
        progress: progress.processedFiles / progress.paths.length,
      ),
    );
    try {
      return await _syncPath(
        path,
        conflictResolution: conflictResolution,
        recursive: recursive,
      );
    } finally {
      progress.processedFiles++;
      _updateFullSyncProgress(progress, currentFile: path);
    }
  }

  Future<List<SyncResult>> _syncPath(
    String path, {
    required ConflictResolution conflictResolution,
    required bool recursive,
  }) async {
    final results = <SyncResult>[];
    final queue = await _loadQueue();
    if (queue.covers(normalizePath(path))) return [];
    var syncFile = await getSyncFile(path);
    RawFileSystemEntity? downloadedAsset;

    switch (syncFile.status) {
      case FileSyncStatus.synced:
        results.add(
          SyncResult(path: path, action: SyncAction.none, success: true),
        );
        break;

      case FileSyncStatus.localLatest:
        // Upload local changes to remote
        try {
          await uploadCachedContent(path);
          results.add(
            SyncResult(path: path, action: SyncAction.uploaded, success: true),
          );
        } catch (e) {
          results.add(
            SyncResult(
              path: path,
              action: SyncAction.uploaded,
              success: false,
              error: e.toString(),
            ),
          );
        }
        break;

      case FileSyncStatus.remoteLatest:
        // Download remote changes to local
        try {
          final asset = await _download(
            path,
            modified: syncFile.remoteLastModified,
          );
          if (asset == null) {
            throw FileSystemException('Download not applied', path);
          }
          downloadedAsset = asset;
          if (asset is RawFileSystemDirectory) {
            var absolutePath = await getAbsolutePath(path);
            var dir = Directory(absolutePath);
            if (!await dir.exists()) {
              await dir.create(recursive: true);
            }
            syncFile = syncFile.copyWith(isDirectory: true);
          }
          results.add(
            SyncResult(
              path: path,
              action: SyncAction.downloaded,
              success: true,
            ),
          );
        } catch (e) {
          results.add(
            SyncResult(
              path: path,
              action: SyncAction.downloaded,
              success: false,
              error: e.toString(),
            ),
          );
        }
        break;

      case FileSyncStatus.conflict:
        final result = await _handleConflictWithResolver(
          path,
          syncFile,
          conflictResolution,
        );
        if (result != null) results.add(result);
        break;

      case FileSyncStatus.offline:
        results.add(
          SyncResult(
            path: path,
            action: SyncAction.none,
            success: false,
            message: const SyncMessage(SyncMessageType.offlineSyncSkipped),
          ),
        );
        break;
    }

    final progress = _fullSyncProgress;
    if (progress != null) {
      progress.errors += results.where((result) => !result.success).length;
    }

    // Handle recursive sync for directories
    if (recursive && syncFile.isDirectory) {
      final childPaths = <String>{};

      if (downloadedAsset is RawFileSystemDirectory) {
        childPaths.addAll(downloadedAsset.assets.map((e) => e.path));
      }

      final localAsset = await getAsset(path);
      if (localAsset is RawFileSystemDirectory) {
        childPaths.addAll(localAsset.assets.map((e) => e.path));
      }

      if (downloadedAsset == null && isOnline) {
        final remoteAsset = await readAsset(path, forceRemote: true);
        if (remoteAsset is RawFileSystemDirectory) {
          childPaths.addAll(remoteAsset.assets.map((e) => e.path));
        }
      }

      if (progress != null) {
        progress.paths.addAll(childPaths.map(normalizePath));
        _updateFullSyncProgress(progress, currentFile: path);
      }
      for (final childPath in childPaths) {
        results.addAll(
          await syncPath(
            childPath,
            conflictResolution: conflictResolution,
            recursive: true,
          ),
        );
      }
    }

    return results;
  }

  /// Resolve a sync conflict based on the resolution strategy
  Future<SyncResult> _resolveConflict(
    SyncConflict conflict,
    ConflictResolution resolution,
  ) async {
    final path = conflict.path;
    if (resolution == ConflictResolution.skip) {
      return SyncResult(
        path: path,
        action: SyncAction.none,
        success: true,
        message: const SyncMessage(SyncMessageType.conflictSkipped),
      );
    }
    final queue = await _loadQueue();
    final pending = queue.operations.firstWhereOrNull(
      (op) => op.isConflict && op.path == path,
    );
    Future<void> validate() async {
      final current = await getCachedContent(path);
      if (current is! RawFileSystemFile ||
          !listEquals(current.data, conflict.localData) ||
          (pending != null &&
              !queue.operations.any((op) => identical(op, pending))) ||
          queue.operations.any(
            (op) =>
                op.touches(path) &&
                (pending == null ||
                    op.type != SyncOperationType.update ||
                    op.path != path),
          )) {
        throw FileSystemException(
          'File changed during conflict resolution',
          path,
        );
      }
    }

    await queue.lock.synchronized(validate);
    RemoteFileVersion? version = conflict.remoteVersion;
    RawFileSystemFile? copy;
    if (resolution == ConflictResolution.keepLocal) {
      version = await uploadVersion(
        path,
        conflict.localData!,
        expected: version,
      );
    } else {
      if (conflict.remoteData == null) {
        throw FileSystemException('Missing server copy', path);
      }
      if (resolution == ConflictResolution.keepBoth) {
        // Confirm the protected copy before replacing the local original.
        copy = await createFile(
          _generateConflictPath(path),
          conflict.localData!,
          forceSync: true,
        );
      }
    }
    await queue.lock.synchronized(() async {
      await validate();
      if (resolution != ConflictResolution.keepLocal) {
        await cacheContent(
          path,
          conflict.remoteData!,
          modified: conflict.remoteModified,
        );
      }
      if (version != null) queue.versions[path] = version;
      if (pending != null) {
        queue.operations.removeWhere(
          (op) => op.path == path && op.type == SyncOperationType.update,
        );
      }
      await queue.save();
    });
    if (resolution == ConflictResolution.keepLocal) {
      return SyncResult(
        path: path,
        action: SyncAction.uploaded,
        success: true,
        message: const SyncMessage(SyncMessageType.conflictKeptLocal),
      );
    }
    return SyncResult(
      path: path,
      action: copy == null ? SyncAction.downloaded : SyncAction.merged,
      success: true,
      message: copy == null
          ? const SyncMessage(SyncMessageType.conflictKeptRemote)
          : SyncMessage(
              SyncMessageType.conflictKeptBoth,
              data: {'conflictPath': copy.path},
            ),
    );
  }

  /// Generate a conflict path with timestamp
  String _generateConflictPath(String path) {
    final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final ext = p.extension(path);
    final nameWithoutExt = p.withoutExtension(path);
    return '$nameWithoutExt (conflict $timestamp)$ext';
  }

  void _updateFullSyncProgress(
    _FullSyncProgress progress, {
    String? currentFile,
    bool isRunning = true,
  }) {
    _progressController.add(
      SyncProgress(
        totalFiles: progress.paths.length,
        processedFiles: progress.processedFiles,
        currentFile: currentFile,
        isRunning: isRunning,
        pendingConflicts: _pendingConflicts.length,
        errors: progress.errors,
      ),
    );
  }

  /// Perform a full sync of all pinned paths and their descendants.
  ///
  /// If [paths] is provided, only those paths will be synced.
  /// Descendants are counted as the sync discovers them, without a separate scan.
  Future<FullSyncResult> fullSync({
    List<String>? paths,
    ConflictResolution conflictResolution = ConflictResolution.skip,
  }) async {
    final startTime = DateTime.now();
    final allResults = <SyncResult>[];
    final pathsToSync = (paths ?? getPinnedPaths()).map(normalizePath).toSet();
    final progress = _FullSyncProgress(pathsToSync);
    _fullSyncProgress = progress;
    _pendingConflicts.clear();
    _syncEventController.add(const SyncEvent(type: SyncEventType.started));
    _updateFullSyncProgress(progress);

    try {
      // Finish journaled writes before comparing timestamps. A failed
      // transfer must not be bypassed by a second, unconditional upload.
      final queue = await _loadQueue();
      final uploads = queue.operations
          .where(
            (op) =>
                op.type == SyncOperationType.update &&
                (paths == null || pathsToSync.any(op.touches)),
          )
          .toList();
      if (_probeOnSync && !_isPaused) {
        try {
          await readAsset('/', readData: false, forceRemote: true);
        } on NetworkException catch (error) {
          allResults.add(
            SyncResult(
              path: '/',
              action: SyncAction.none,
              success: false,
              error: error.toString(),
            ),
          );
          progress.errors++;
        }
      }
      await _drain(retryAll: true);
      for (final op in uploads) {
        if (op.status != SyncOperationStatus.completed ||
            !progress.uploaded.add(op.path)) {
          continue;
        }
        progress.paths.add(op.path);
        progress.processedFiles++;
        allResults.add(
          SyncResult(path: op.path, action: SyncAction.uploaded, success: true),
        );
      }
      for (final op in queue.operations.toList()) {
        if (paths != null && !pathsToSync.any(op.touches)) continue;
        if (op.isConflict && !_pendingConflicts.containsKey(op.path)) {
          await _loadUploadConflict(queue, op);
          if (op.status == SyncOperationStatus.completed) continue;
        }
        allResults.add(
          SyncResult(
            path: op.destination ?? op.path,
            action: SyncAction.queued,
            success: false,
            error: op.lastError ?? 'Pending upload',
          ),
        );
        progress.errors++;
      }
      for (final path in pathsToSync) {
        try {
          allResults.addAll(
            await syncPath(path, conflictResolution: conflictResolution),
          );
        } catch (error) {
          allResults.add(
            SyncResult(
              path: path,
              action: SyncAction.none,
              success: false,
              error: error.toString(),
            ),
          );
          progress.errors++;
          _updateFullSyncProgress(progress, currentFile: path);
        }
      }
    } finally {
      _fullSyncProgress = null;
      _updateFullSyncProgress(progress, isRunning: false);
      _syncEventController.add(const SyncEvent(type: SyncEventType.completed));
    }

    return FullSyncResult(
      results: allResults,
      startTime: startTime,
      endTime: DateTime.now(),
    );
  }

  // Compare the actual remote bytes, never a conditional GET or a local
  // fallback. A 412 can also mean that the first PUT lost its acknowledgement.
  Future<SyncConflict?> _compareCopies(
    _SyncQueue queue,
    String path, {
    SyncFile? file,
    SyncOperation? upload,
  }) async {
    final remote = await fetchRemoteAsset(path);
    if (remote == null &&
        upload != null &&
        (!upload.createOnly || upload.uncertain)) {
      // A conditional update cannot succeed after a remote rename or delete.
      // Preserve the local edit, but never overwrite a replacement at this path.
      await queue.lock.synchronized(() async {
        if (!queue.operations.any((op) => identical(op, upload))) return;
        queue.versions.remove(path);
        _pendingConflicts.remove(path);
        upload
          ..createOnly = true
          ..uncertain = false
          ..isConflict = false
          ..resetForRetry();
        await queue.save();
      });
      return null;
    }
    if (remote is! RawFileSystemFile || remote.data == null) {
      throw FileSystemException('Cannot read the server copy', path);
    }
    final version = remote is VersionedRemoteFile ? remote.version : null;
    final modified = remote.lastModified ?? file?.remoteLastModified;
    return queue.lock.synchronized(() async {
      if (upload == null
          ? queue.covers(path)
          : !queue.operations.any((op) => identical(op, upload))) {
        return null;
      }
      final local = await getCachedContent(path);
      if (local is! RawFileSystemFile ||
          local.data == null ||
          (file != null && local.lastModified != file.localLastModified)) {
        return null;
      }
      if (!listEquals(local.data, remote.data)) {
        return SyncConflict(
          path: path,
          localData: local.data,
          remoteData: remote.data,
          remoteVersion: version,
          localModified: local.lastModified,
          remoteModified: modified,
          lastSynced: file?.syncedLastModified ?? storage.lastSynced,
        );
      }
      if (modified != null) {
        await File(await getAbsolutePath(path)).setLastModified(modified);
      }
      if (version != null) queue.versions[path] = version;
      if (upload != null) {
        upload.markCompleted();
        queue.operations.removeWhere((op) => identical(op, upload));
        _pendingConflicts.remove(path);
      }
      if (version != null || upload != null) await queue.save();
      return null;
    });
  }

  Future<void> _loadUploadConflict(_SyncQueue queue, SyncOperation op) async {
    final path = op.path;
    if (!isOnline) return;
    try {
      final conflict = await _compareCopies(queue, path, upload: op);
      if (conflict != null) _reportConflict(conflict);
      // A restored journal can discover the missing server copy after the
      // initial drain. An active drain already picks up the requeued create.
      if (op.status == SyncOperationStatus.pending && queue.running == null) {
        await _drain();
      }
    } catch (error) {
      // The persisted operation remains blocked until both copies can be read.
      _syncEventController.add(
        SyncEvent(
          type: SyncEventType.error,
          path: path,
          message: SyncMessage(SyncMessageType.syncFailed, error: error),
        ),
      );
    }
  }

  void _reportConflict(SyncConflict conflict) {
    _pendingConflicts[conflict.path] = conflict;
    _conflictController.add(conflict);
    _progressController.add(
      _progressController.value.copyWith(
        pendingConflicts: _pendingConflicts.length,
      ),
    );
  }

  /// Handle a conflict, using the resolver callback if available
  Future<SyncResult?> _handleConflictWithResolver(
    String path,
    SyncFile syncFile,
    ConflictResolution defaultResolution,
  ) async {
    final conflict = await _compareCopies(
      await _loadQueue(),
      path,
      file: syncFile,
    );
    if (conflict == null) {
      return SyncResult(path: path, action: SyncAction.none, success: true);
    }
    if (_fullSyncProgress == null) {
      return _resolveConflict(conflict, defaultResolution);
    }

    // If we have a conflict resolver callback, use it
    if (onConflict != null) {
      final resolution = await onConflict!(conflict);
      return _resolveConflict(conflict, resolution);
    }
    _reportConflict(conflict);
    return null;
  }

  /// Resolve a pending conflict with the specified resolution
  Future<SyncResult> resolveConflict(
    String path,
    ConflictResolution resolution,
  ) async {
    path = normalizePath(path);
    final queue = await _loadQueue();
    if (!queue.resolving.add(path)) {
      throw StateError('Already resolving $path');
    }
    final op = queue.operations.firstWhereOrNull(
      (op) => op.isConflict && op.path == path,
    );
    try {
      if (op != null && !_pendingConflicts.containsKey(path)) {
        await _loadUploadConflict(queue, op);
      }
      final conflict = _pendingConflicts[path];
      if (conflict == null) {
        return SyncResult(
          path: path,
          action: SyncAction.none,
          success: op?.status == SyncOperationStatus.completed,
          message: const SyncMessage(SyncMessageType.noPendingConflict),
        );
      }
      final result = await _resolveConflict(conflict, resolution);
      if (result.success &&
          resolution != ConflictResolution.skip &&
          identical(_pendingConflicts[path], conflict)) {
        _pendingConflicts.remove(path);
      }
      return result;
    } on NetworkException catch (error) {
      // A third writer may have changed the revision shown in the dialog.
      if (op != null && error.statusCode == HttpStatus.preconditionFailed) {
        await _loadUploadConflict(queue, op);
      }
      rethrow;
    } finally {
      queue.resolving.remove(path);
      _progressController.add(
        _progressController.value.copyWith(
          pendingConflicts: _pendingConflicts.length,
        ),
      );
    }
  }

  /// Resolve all pending conflicts with the specified resolution
  Future<List<SyncResult>> resolveAllConflicts(
    ConflictResolution resolution,
  ) async {
    final results = <SyncResult>[];
    final paths = _pendingConflicts.keys.toList();

    for (final path in paths) {
      results.add(await resolveConflict(path, resolution));
    }

    return results;
  }

  // Register before the GET, including the case where a newer PUT finishes
  // before the older GET returns. Only the current download can update cache.
  Future<RawFileSystemEntity?> _download(
    String path, {
    DateTime? modified,
    bool forRead = false,
  }) async {
    path = normalizePath(path);
    final queue = await _loadQueue();
    // An edit can supersede an in-flight download. An open request should
    // see those newer bytes rather than interpret cancellation as deletion.
    Future<RawFileSystemEntity?> superseded() async =>
        forRead ? getCachedContent(path) : null;
    if (queue.covers(path)) return superseded();
    final token = queue.downloads[path] = Object();
    try {
      final asset = await readAsset(path, forceRemote: true);
      return await queue.lock.synchronized(() async {
        if (queue.covers(path)) return superseded();
        if (queue.downloads[path] != token) {
          // A second GET is still running. Its cache entry still contains
          // the old bytes, so return this response without writing it.
          if (forRead && queue.downloads.containsKey(path)) return asset;
          return superseded();
        }
        if (asset is RawFileSystemFile && !asset.cached && asset.data != null) {
          await cacheContent(
            path,
            asset.data!,
            modified: asset.lastModified ?? modified,
          );
          if (asset is VersionedRemoteFile) {
            queue.versions[path] = asset.version;
            await queue.save();
          }
        }
        return asset;
      });
    } finally {
      if (queue.downloads[path] == token) queue.downloads.remove(path);
    }
  }

  /// Download a remote file/directory to local cache
  Future<void> pullFromRemote(String path, {bool recursive = true}) async {
    final asset = await _download(path);
    if (asset is RawFileSystemDirectory && recursive) {
      final absolutePath = await getAbsolutePath(path);
      await Directory(absolutePath).create(recursive: true);
      final remotePaths = <String>{};
      for (final child in asset.assets) {
        remotePaths.add(normalizePath(child.path));
        await pullFromRemote(child.path, recursive: true);
      }

      final queue = await _loadQueue();
      await queue.lock.synchronized(() async {
        final localDir = Directory(absolutePath);
        if (!await localDir.exists()) return;
        final before = queue.versions.length;
        await for (final file in localDir.list()) {
          final child = normalizePath(p.url.join(path, p.basename(file.path)));
          if (remotePaths.contains(child) || queue.touches(child)) continue;
          await file.delete(recursive: true);
          queue.forgetVersions(child);
        }
        if (queue.versions.length != before) await queue.save();
      });
    }
  }

  /// Sync all pinned paths - downloads them to local cache
  /// This should be called periodically or when connectivity is restored
  Future<void> syncPinnedPaths() async {
    final pinnedPaths = storage.getPinnedPaths(
      variant: config.currentCacheVariant,
    );
    for (final path in pinnedPaths) {
      await pullFromRemote(path, recursive: true);
    }
  }

  /// Check if a path is pinned for offline caching
  bool isPathPinned(String path) {
    return storage.isPathPinned(path, variant: config.currentCacheVariant);
  }

  /// Get all pinned paths for the current variant
  List<String> getPinnedPaths() {
    return storage.getPinnedPaths(variant: config.currentCacheVariant);
  }

  Future<List<SyncFile>> getAllSyncFiles() async {
    final queue = await _loadQueue();
    if (queue.operations.isNotEmpty && isOnline) _scheduleSync();
    final paths = getPinnedPaths();
    final files = <SyncFile>[];
    final visited = <String>{};

    Future<void> addSyncFiles(String path) async {
      path = normalizePath(path);
      if (!visited.add(path)) return;
      // A status refresh needs metadata only, including after an autosave.
      final asset = await readAsset(path, readData: false);
      if (asset == null) return;
      files.add(await getSyncFile(asset.path));
      if (asset is RawFileSystemDirectory) {
        for (final file in asset.assets) {
          await addSyncFiles(file.path);
        }
      }
    }

    for (final path in paths) {
      await addSyncFiles(path);
    }
    return files;
  }

  Future<void> _writeThrough(
    String path,
    Uint8List data, {
    bool createOnly = false,
  }) async {
    final queue = await _loadQueue();
    if (queue.covers(path)) throw StateError('Pending changes to $path');
    final version = await uploadVersion(
      path,
      data,
      createOnly: createOnly,
      expected: createOnly ? null : queue.versions[path],
    );
    await queue.lock.synchronized(() async {
      if (queue.covers(path)) throw StateError('Concurrent edit of $path');
      queue.downloads.remove(path);
      await cacheContent(path, data);
      if (version != null) {
        queue.versions[path] = version;
        await queue.save();
      }
    });
  }

  Future<void> uploadCachedContent(String path) async {
    path = normalizePath(path);
    final queue = await _loadQueue();
    final (content, expected) = await queue.lock.synchronized(() async {
      if (queue.covers(path)) throw StateError('Pending changes to $path');
      return (
        await getCachedContent(path, includeDirectories: true),
        queue.versions[path],
      );
    });
    if (content == null) {
      throw FileSystemException('No cached content to upload', path);
    }
    if (content is RawFileSystemFile) {
      final data = content.data;
      if (data == null) {
        throw FileSystemException('No cached file data to upload', path);
      }
      final version = await uploadVersion(path, data, expected: expected);
      if (version != null) {
        await queue.lock.synchronized(() async {
          if (queue.versions[path] != expected) return;
          queue.versions[path] = version;
          await queue.save();
        });
      }
    } else if (content is RawFileSystemDirectory) {
      await createRemoteDirectory(path);
    }
  }

  @override
  Future<RawFileSystemFile> createFile(
    String path,
    Uint8List data, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    if (forceSync) {
      path = await findAvailableName(path);
      await _writeThrough(path, data, createOnly: true);
    } else {
      await _record((queue) async {
        path = await findAvailableName(path);
        await cacheContent(path, data);
        queue.add(
          SyncOperation(SyncOperationType.update, path, createOnly: true),
        );
      });
    }
    return RawFileSystemFile(
      AssetLocation(remote: storage.identifier, path: path),
      data: data,
    );
  }

  /// With [createOnly], keep the exact path and refuse to replace a server file.
  @override
  Future<void> updateFile(
    String path,
    Uint8List data, {
    bool forceSync = false,
    bool createOnly = false,
  }) async {
    path = normalizePath(path);
    if (forceSync) {
      await _writeThrough(path, data, createOnly: createOnly);
    } else {
      await saveRevision(path, data, createOnly: createOnly);
    }
  }

  /// Save an edit based on the SHA-512/256 digest of the bytes opened.
  /// If a different editor has unsent changes, keep the new edit separately
  /// and return its actual path so subsequent saves stay on that copy.
  Future<String> saveRevision(
    String path,
    Uint8List data, {
    String? baseContentHash,
    bool createOnly = false,
  }) async {
    path = normalizePath(path);
    await _record((queue) async {
      if (baseContentHash != null && !createOnly) {
        if (queue.operations.any(
          (op) => op.type == SyncOperationType.update && op.path == path,
        )) {
          final current = await File(await getAbsolutePath(path)).readAsBytes();
          if (RemoteFileVersion.fromBytes(current).digest != baseContentHash &&
              !listEquals(current, data)) {
            path = await findAvailableName(_generateConflictPath(path));
            createOnly = true;
          }
        } else if (queue.versions[path]?.digest != baseContentHash) {
          // A background sync can replace the cache while the editor is open.
          queue.versions[path] = RemoteFileVersion(baseContentHash);
        }
      }
      if (!createOnly &&
          !queue.versions.containsKey(path) &&
          queue.operations.any(
            (op) =>
                op.type == SyncOperationType.move &&
                op.uncertain &&
                op.destination != null &&
                _containsPath(op.destination!, path),
          )) {
        // Keep the original bytes' identity across edits made before retry.
        final before = await getCachedContent(path);
        if (before is RawFileSystemFile && before.data != null) {
          queue.versions[path] = RemoteFileVersion.fromBytes(before.data!);
        }
      }
      await cacheContent(path, data);
      queue.add(
        SyncOperation(SyncOperationType.update, path, createOnly: createOnly),
      );
      if (_pendingConflicts[path] case final conflict?) {
        _reportConflict(
          SyncConflict(
            path: path,
            localData: data,
            localModified: await getCachedFileModified(path),
            remoteData: conflict.remoteData,
            remoteVersion: conflict.remoteVersion,
            remoteModified: conflict.remoteModified,
            lastSynced: conflict.lastSynced,
          ),
        );
      }
    });
    return path;
  }

  @override
  Future<void> deleteAsset(String path) async {
    path = normalizePath(path);
    if (path == '/') throw ArgumentError.value(path, 'path');
    await _record((queue) async {
      final absolute = await getAbsolutePath(path);
      if (await Directory(absolute).exists()) {
        await Directory(absolute).delete(recursive: true);
      } else {
        final file = File(absolute);
        if (await file.exists()) {
          // Older caches can predate the version journal. Retain the identity
          // of the copy the user deleted before removing its last local bytes.
          if (!queue.versions.containsKey(path)) {
            final digest = await sha512256.bind(file.openRead()).first;
            queue.versions[path] = RemoteFileVersion(digest.toString());
          }
          await file.delete();
        }
      }
      queue.relocate(path, null);
    }, relocating: path);
  }

  @override
  Future<RawFileSystemEntity?> moveAsset(
    String path,
    String newPath, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    newPath = normalizePath(newPath);
    if (path == newPath) return getAsset(path);
    if (_containsPath(path, newPath) || newPath == '/') {
      throw ArgumentError.value(newPath, 'newPath');
    }

    final source = await getAbsolutePath(path);
    final target = await getAbsolutePath(newPath);
    final entity = await Directory(source).exists()
        ? Directory(source)
        : File(source);
    Future<void> checkDestination() async {
      if (await FileSystemEntity.type(target) !=
          FileSystemEntityType.notFound) {
        throw FileSystemException('Destination exists', newPath);
      }
    }

    if (!await entity.exists()) {
      await checkDestination();
      // A server-only asset has no local copy to move or return.
      await moveRemoteAsset(path, newPath);
      return getAsset(newPath);
    }
    await Directory(p.dirname(target)).create(recursive: true);
    if (forceSync) {
      await checkDestination();
      await moveRemoteAsset(path, newPath);
      await entity.rename(target);
    } else {
      await _record((queue) async {
        await checkDestination();
        await entity.rename(target);
        queue.relocate(path, newPath);
      }, relocating: path);
    }
    return getCachedContent(newPath, includeDirectories: true);
  }

  @override
  Future<RawFileSystemDirectory> createDirectory(
    String path, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    await _ensureCacheRootDirectory();
    final directory = Directory(await getAbsolutePath(path));
    if (forceSync) {
      await createRemoteDirectory(path);
      await directory.create(recursive: true);
    } else {
      await _record((queue) async {
        final exists = await directory.exists();
        await directory.create(recursive: true);
        queue.add(
          SyncOperation(SyncOperationType.createDir, path, createOnly: !exists),
        );
      });
    }
    return RawFileSystemDirectory(
      AssetLocation(remote: storage.identifier, path: path),
    );
  }

  Future<void> cache(String path) => pullFromRemote(path);
}

enum SyncOperationType { update, delete, move, createDir }

/// Conflict resolution strategies for sync operations
enum ConflictResolution {
  /// Keep the local version, overwrite remote
  keepLocal,

  /// Keep the remote version, overwrite local
  keepRemote,

  /// Keep both versions (rename local with suffix)
  keepBoth,

  /// Skip this file during sync
  skip,
}

/// Represents the current status of a sync operation
enum SyncOperationStatus {
  /// Waiting to be processed
  pending,

  /// Currently being synced
  inProgress,

  /// Completed successfully
  completed,

  /// Failed, will retry
  failed,

  /// Failed permanently, won't retry
  permanentlyFailed,
}

/// Priority levels for sync operations
enum SyncPriority {
  /// Low priority - background sync
  low,

  /// Normal priority - user-initiated changes
  normal,

  /// High priority - user explicitly requested sync
  high,
}

class SyncOperation {
  final SyncOperationType type;
  final String path;
  final String? destination;
  final DateTime createdAt;
  final SyncPriority priority;
  bool createOnly;
  bool uncertain;
  int? lastStatusCode;
  // A queued delete must retain the version seen before its cache was removed.
  final RemoteFileVersion? expected;
  bool retryable;
  bool isConflict;

  Iterable<String> get paths => [path, ?destination];
  bool touches(String other) => paths.any(
    (value) => _containsPath(value, other) || _containsPath(other, value),
  );
  int retryCount;
  DateTime? lastAttempt;
  SyncOperationStatus status;
  String? lastError;

  static const int maxRetries = 5;
  static const Duration baseRetryDelay = Duration(seconds: 2);

  SyncOperation(
    this.type,
    this.path, {
    this.destination,
    DateTime? createdAt,
    this.priority = SyncPriority.normal,
    this.createOnly = false,
    this.uncertain = false,
    this.lastStatusCode,
    this.expected,
    this.retryable = true,
    this.isConflict = false,
    this.retryCount = 0,
    this.lastAttempt,
    this.status = SyncOperationStatus.pending,
    this.lastError,
  }) : createdAt = createdAt ?? DateTime.now();

  /// Calculate the delay before the next retry using exponential backoff
  Duration get retryDelay {
    if (retryCount == 0) return Duration.zero;
    // Exponential backoff: 2s, 4s, 8s, 16s, 32s
    final seconds = baseRetryDelay.inSeconds * (1 << (retryCount - 1));
    return Duration(seconds: seconds.clamp(0, 60));
  }

  /// Check if this operation should be retried now
  bool get shouldRetryNow {
    if (status != SyncOperationStatus.failed) return false;
    if (retryCount >= maxRetries) return false;
    if (lastAttempt == null) return true;
    return DateTime.now().difference(lastAttempt!) >= retryDelay;
  }

  /// A conflict requires a choice, not a transfer retry.
  bool get hasError =>
      !isConflict &&
      (status == SyncOperationStatus.failed || hasPermanentlyFailed);

  bool get hasPermanentlyFailed =>
      retryCount >= maxRetries ||
      status == SyncOperationStatus.permanentlyFailed;

  /// Mark operation as failed
  void markFailed(String error, {bool recoverable = true}) {
    retryable = recoverable;
    retryCount++;
    lastAttempt = DateTime.now();
    lastError = error;
    status = !retryable || retryCount >= maxRetries
        ? SyncOperationStatus.permanentlyFailed
        : SyncOperationStatus.failed;
  }

  /// Mark operation as in progress
  void markInProgress() {
    status = SyncOperationStatus.inProgress;
    lastAttempt = DateTime.now();
  }

  /// Mark operation as completed
  void markCompleted() {
    status = SyncOperationStatus.completed;
  }

  /// Reset operation for retry
  void resetForRetry() {
    retryCount = 0;
    lastAttempt = null;
    lastError = null;
    lastStatusCode = null;
    retryable = true;
    status = SyncOperationStatus.pending;
  }

  Map<String, dynamic> toJson() => {
    'type': type.toString(),
    'path': path,
    if (destination != null) 'destination': destination,
    'createdAt': createdAt.toIso8601String(),
    'priority': priority.toString(),
    if (createOnly) 'createOnly': true,
    if (uncertain) 'uncertain': true,
    if (lastStatusCode != null) 'lastStatusCode': lastStatusCode,
    if (expected != null) 'expected': expected!.toJson(),
    if (!retryable) 'retryable': false,
    if (isConflict) 'conflict': true,
    'retryCount': retryCount,
    if (lastAttempt != null) 'lastAttempt': lastAttempt!.toIso8601String(),
    'status': status.toString(),
    if (lastError != null) 'lastError': lastError,
  };

  factory SyncOperation.fromJson(Map<String, dynamic> json) {
    return SyncOperation(
      SyncOperationType.values.firstWhere((e) => e.toString() == json['type']),
      json['path'],
      destination: json['destination'],
      createOnly: json['createOnly'] ?? false,
      uncertain: json['uncertain'] ?? false,
      lastStatusCode: json['lastStatusCode'],
      expected: json['expected'] == null
          ? null
          : RemoteFileVersion(
              json['expected']['digest'],
              etag: json['expected']['etag'],
            ),
      retryable: json['retryable'] ?? true,
      isConflict: json['conflict'] ?? false,
      createdAt: json['createdAt'] != null
          ? DateTime.parse(json['createdAt'])
          : DateTime.now(),
      priority: json['priority'] != null
          ? SyncPriority.values.firstWhere(
              (e) => e.toString() == json['priority'],
            )
          : SyncPriority.normal,
      retryCount: json['retryCount'] ?? 0,
      lastAttempt: json['lastAttempt'] != null
          ? DateTime.parse(json['lastAttempt'])
          : null,
      status: json['status'] != null
          ? SyncOperationStatus.values.firstWhere(
              (e) => e.toString() == json['status'],
            )
          : SyncOperationStatus.pending,
      lastError: json['lastError'],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SyncOperation &&
          type == other.type &&
          path == other.path &&
          destination == other.destination;

  @override
  int get hashCode => Object.hash(type, path, destination);
}

/// Event emitted during sync operations
class SyncEvent {
  final SyncEventType type;
  final String? path;
  final SyncMessage? message;
  final double? progress;
  final SyncOperation? operation;

  const SyncEvent({
    required this.type,
    this.path,
    this.message,
    this.progress,
    this.operation,
  });
}

enum SyncEventType {
  /// Sync started
  started,

  /// Processing a specific file
  fileStarted,

  /// File sync completed
  fileCompleted,

  /// File sync failed
  fileFailed,

  /// All sync operations completed
  completed,

  /// Sync encountered an error
  error,

  /// Sync was paused
  paused,

  /// Sync was resumed
  resumed,

  /// Connectivity changed
  connectivityChanged,
}

/// Actions that can be performed during sync
enum SyncAction {
  /// No action needed
  none,

  /// Local change is still waiting for the server.
  queued,

  /// File was uploaded to remote
  uploaded,

  /// File was downloaded from remote
  downloaded,

  /// Files were merged (conflict resolution)
  merged,

  /// File was deleted
  deleted,
}

/// Message types for sync operations (for localization)
enum SyncMessageType {
  /// Back online after being offline
  backOnline,

  /// Now offline
  offline,

  /// Sync skipped because offline
  offlineSyncSkipped,

  /// Conflict resolved by keeping local version
  conflictKeptLocal,

  /// Conflict resolved by keeping remote version
  conflictKeptRemote,

  /// Conflict resolved by keeping both versions
  conflictKeptBoth,

  /// Conflict was skipped
  conflictSkipped,

  /// No pending conflict for the given path
  noPendingConflict,

  /// Sync operation failed
  syncFailed,
}

/// Structured message for sync operations
class SyncMessage {
  final SyncMessageType type;

  /// Additional data for the message (e.g., conflict path for keepBoth)
  final Map<String, dynamic> data;

  /// Error details (for syncFailed type)
  final Object? error;

  const SyncMessage(this.type, {this.data = const {}, this.error});

  /// Get the conflict path (for keepBoth resolution)
  String? get conflictPath => data['conflictPath'] as String?;
}

/// Result of a single sync operation
class SyncResult {
  final String path;
  final SyncAction action;
  final bool success;
  final String? error;
  final SyncMessage? message;

  const SyncResult({
    required this.path,
    required this.action,
    required this.success,
    this.error,
    this.message,
  });

  String get failureDescription {
    final reason = error ?? message?.error ?? message?.type.name;
    return reason == null ? path : '$path: $reason';
  }

  @override
  String toString() =>
      'SyncResult(path: $path, action: $action, success: $success${error != null ? ', error: $error' : ''})';
}

/// Result of a full sync operation
class FullSyncResult {
  final List<SyncResult> results;
  final DateTime startTime;
  final DateTime endTime;

  const FullSyncResult({
    required this.results,
    required this.startTime,
    required this.endTime,
  });

  /// Duration of the sync
  Duration get duration => endTime.difference(startTime);

  /// Number of successful operations
  int get successCount => results.where((r) => r.success).length;

  /// Number of failed operations
  int get failureCount => results.where((r) => !r.success).length;

  /// Number of files uploaded
  int get uploadedCount =>
      results.where((r) => r.action == SyncAction.uploaded && r.success).length;

  /// Number of files downloaded
  int get downloadedCount => results
      .where((r) => r.action == SyncAction.downloaded && r.success)
      .length;

  /// Number of conflicts resolved
  int get conflictsResolvedCount =>
      results.where((r) => r.action == SyncAction.merged && r.success).length;

  /// All errors encountered
  List<SyncResult> get errors => results.where((r) => !r.success).toList();

  /// Check if sync was fully successful
  bool get isFullySuccessful => failureCount == 0;

  @override
  String toString() =>
      'FullSyncResult(success: $successCount, failed: $failureCount, uploaded: $uploadedCount, downloaded: $downloadedCount, duration: ${duration.inSeconds}s)';
}

/// Represents a sync conflict that needs resolution
class SyncConflict {
  /// Path of the conflicting file
  final String path;

  /// Local file data (if available)
  final Uint8List? localData;

  /// Remote file data (if available)
  final Uint8List? remoteData;
  final RemoteFileVersion? remoteVersion;

  /// When the local file was last modified
  final DateTime? localModified;

  /// When the remote file was last modified
  final DateTime? remoteModified;

  /// When the file was last synced
  final DateTime? lastSynced;

  const SyncConflict({
    required this.path,
    this.localData,
    this.remoteData,
    this.remoteVersion,
    this.localModified,
    this.remoteModified,
    this.lastSynced,
  });

  /// Size of the local file in bytes
  int? get localSize => localData?.length;

  /// Size of the remote file in bytes
  int? get remoteSize => remoteData?.length;

  /// Check if local is newer than remote
  bool get isLocalNewer =>
      localModified != null &&
      remoteModified != null &&
      localModified!.isAfter(remoteModified!);

  /// Check if remote is newer than local
  bool get isRemoteNewer =>
      localModified != null &&
      remoteModified != null &&
      remoteModified!.isAfter(localModified!);
}

/// Current sync progress information
class SyncProgress {
  /// Number of known paths to sync; grows as subdirectories are discovered.
  final int totalFiles;

  /// Number of files processed so far
  final int processedFiles;

  /// Current file being processed
  final String? currentFile;

  /// Current operation being performed
  final SyncAction? currentAction;

  /// Number of bytes transferred
  final int bytesTransferred;

  /// Total bytes to transfer (if known)
  final int? totalBytes;

  /// Whether sync is currently running
  final bool isRunning;

  /// Whether sync is paused
  final bool isPaused;

  /// Number of pending conflicts
  final int pendingConflicts;

  /// Number of errors encountered
  final int errors;

  const SyncProgress({
    this.totalFiles = 0,
    this.processedFiles = 0,
    this.currentFile,
    this.currentAction,
    this.bytesTransferred = 0,
    this.totalBytes,
    this.isRunning = false,
    this.isPaused = false,
    this.pendingConflicts = 0,
    this.errors = 0,
  });

  /// Progress as a percentage (0.0 to 1.0)
  double get progress => totalFiles > 0 ? processedFiles / totalFiles : 0.0;

  /// Progress as a percentage string
  String get progressPercent => '${(progress * 100).toStringAsFixed(1)}%';

  /// Copy with new values
  SyncProgress copyWith({
    int? totalFiles,
    int? processedFiles,
    String? currentFile,
    SyncAction? currentAction,
    int? bytesTransferred,
    int? totalBytes,
    bool? isRunning,
    bool? isPaused,
    int? pendingConflicts,
    int? errors,
  }) {
    return SyncProgress(
      totalFiles: totalFiles ?? this.totalFiles,
      processedFiles: processedFiles ?? this.processedFiles,
      currentFile: currentFile ?? this.currentFile,
      currentAction: currentAction ?? this.currentAction,
      bytesTransferred: bytesTransferred ?? this.bytesTransferred,
      totalBytes: totalBytes ?? this.totalBytes,
      isRunning: isRunning ?? this.isRunning,
      isPaused: isPaused ?? this.isPaused,
      pendingConflicts: pendingConflicts ?? this.pendingConflicts,
      errors: errors ?? this.errors,
    );
  }
}

/// Callback for manual conflict resolution
/// Returns the resolution strategy to use for the given conflict
typedef ConflictResolver =
    Future<ConflictResolution> Function(SyncConflict conflict);
