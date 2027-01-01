import 'dart:async';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:lw_file_system/lw_file_system.dart';

typedef EncodeTypedFileSystemCallback<T> = Uint8List Function(T data);
typedef DecodeTypedFileSystemCallback<T> = T Function(Uint8List data);
typedef CreateTypedFileSystemCallback<T> = T Function(T data);

sealed class TypedFileSystem<T> extends GeneralFileSystem {
  final EncodeTypedFileSystemCallback<T> onEncode;
  final DecodeTypedFileSystemCallback<T> onDecode;
  final CreateTypedFileSystemCallback<T>? onCreate;

  RemoteFileSystem? get remoteSystem;

  TypedFileSystem({
    required this.onEncode,
    required this.onDecode,
    this.onCreate,
    required super.config,
  });

  GeneralFileSystem get fileSystem;

  /// Connections with different display names may share a remote directory.
  bool sharesStorageWith(TypedFileSystem<Object?> other) {
    if (identical(fileSystem, other.fileSystem)) return true;
    final a = remoteSystem, b = other.remoteSystem;
    if (a == null || b == null || a.storage.username != b.storage.username) {
      return false;
    }
    final uri = a.storage.buildVariantUri(variant: a.config.currentPathVariant);
    return uri != null &&
        uri == b.storage.buildVariantUri(variant: b.config.currentPathVariant);
  }

  @override
  Future<Uint8List?> loadAbsolute(String path) => fileSystem.loadAbsolute(path);

  @override
  Future<void> saveAbsolute(String path, Uint8List bytes) =>
      fileSystem.saveAbsolute(path, bytes);

  @override
  Future<void> release() => fileSystem.release();
}

class TypedDirectoryFileSystem<T> extends TypedFileSystem<T>
    with GeneralDirectoryFileSystem<T> {
  @override
  final DirectoryFileSystem fileSystem;
  final CreateDefaultCallback<TypedDirectoryFileSystem<T>> createDefault;

  @override
  RemoteFileSystem? get remoteSystem {
    final fs = fileSystem;
    if (fs is RemoteFileSystem) return fs;
    return null;
  }

  @protected
  TypedDirectoryFileSystem.raw(
    this.fileSystem, {
    required super.onDecode,
    required super.onEncode,
    super.onCreate,
    required super.config,
    this.createDefault = defaultCreateDefault,
  });

  /// An empty file system for a storage path that has been disabled.
  factory TypedDirectoryFileSystem.disabled(FileSystemConfig config) =
      _DisabledTypedDirectoryFileSystem<T>;

  factory TypedDirectoryFileSystem.build(
    FileSystemConfig config, {
    ExternalStorage? storage,
    bool useIsolates = false,
    bool useAndroidSaf = false,
    CreateDefaultCallback<TypedDirectoryFileSystem<T>> createDefault =
        defaultCreateDefault,
    required EncodeTypedFileSystemCallback<T> onEncode,
    required DecodeTypedFileSystemCallback<T> onDecode,
    CreateTypedFileSystemCallback<T>? onCreate,
  }) {
    TypedDirectoryFileSystem<T>? fileSystem;
    Future<void> createWrappedDefault(_) =>
        Future.value(fileSystem?.runDefault());
    final directorySystem = DirectoryFileSystem.fromPlatform(
      config,
      storage: storage,
      createDefault: createWrappedDefault,
      useIsolates: useIsolates,
      useAndroidSaf: useAndroidSaf,
    );
    fileSystem = TypedDirectoryFileSystem.raw(
      directorySystem,
      onEncode: onEncode,
      onDecode: onDecode,
      onCreate: onCreate,
      config: config,
      createDefault: createDefault,
    );
    return fileSystem;
  }
  FileSystemEntity<T> _toTypedAsset(RawFileSystemEntity entity) =>
      switch (entity) {
        RawFileSystemFile file => FileSystemFile(
          file.location,
          data: file.data == null ? null : onDecode(file.data!),
          lastModified: file.lastModified,
          creationTime: file.creationTime,
          size: file.size,
        ),
        RawFileSystemDirectory directory => _toTypedDirectory(directory),
      };

  FileSystemDirectory<T> _toTypedDirectory(RawFileSystemDirectory directory) =>
      FileSystemDirectory(
        directory.location,
        assets: directory.assets
            .map((e) {
              try {
                return _toTypedAsset(e);
              } catch (_) {
                return null;
              }
            })
            .nonNulls
            .toList(),
      );

  @override
  Future<FileSystemDirectory<T>> createDirectory(String path) async =>
      _toTypedDirectory(await fileSystem.createDirectory(path));

  @override
  Future<void> deleteAsset(String path) => fileSystem.deleteAsset(path);

  @override
  Future<bool> hasAsset(String path) => fileSystem.hasAsset(path);

  @override
  Future<void> updateFile(String path, T data, {bool forceSync = false}) =>
      fileSystem.updateFile(path, onEncode(data), forceSync: forceSync);

  @override
  Future<FileSystemFile<T>> createFile(
    String path,
    T data, {
    bool forceSync = false,
  }) async {
    final value = onCreate?.call(data) ?? data;
    final created = await fileSystem.createFile(
      path,
      onEncode(value),
      forceSync: forceSync,
    );
    return FileSystemFile(created.location, data: value);
  }

  Future<FileSystemFile<T>> createFileStreamWithName(
    Stream<List<int>> bytes, {
    String? name,
    String? suffix,
    String? directory,
  }) async {
    final path = convertNameToFileSystem(
      name: name,
      suffix: suffix,
      directory: directory,
    );
    final location = await saveFileStream(
      AssetLocation(path: path, remote: storage?.identifier ?? ''),
      bytes,
      create: true,
    );
    return FileSystemFile(location);
  }

  Future<AssetLocation> saveFileStream(
    AssetLocation location,
    Stream<List<int>> bytes, {
    bool create = false,
    String? baseContentHash,
  }) async {
    final remote = remoteSystem;
    final edit = !create && remote != null && baseContentHash != null;
    if (!location.absolute && (edit || (create && onCreate != null))) {
      final buffer = await bytes.fold(
        BytesBuilder(copy: false),
        (buffer, chunk) => buffer..add(chunk),
      );
      final data = buffer.takeBytes();
      if (edit) {
        final path = await remote.saveRevision(
          location.path,
          data,
          baseContentHash: baseContentHash,
        );
        return location.copyWith(path: path);
      }
      return (await createFile(location.path, onDecode(data))).location;
    }
    final path = await fileSystem.saveFileStream(
      location.path,
      bytes,
      absolute: location.absolute,
      create: create,
    );
    return location.copyWith(path: path);
  }

  @override
  Future<FileSystemFile<T>?> readAbsoluteAsset(
    String path, {
    bool readData = true,
  }) async {
    final asset = await fileSystem.readAbsoluteAsset(path, readData: readData);
    return asset == null ? null : _toTypedAsset(asset) as FileSystemFile<T>;
  }

  @override
  Future<FileSystemEntity<T>?> readAsset(
    String path, {
    bool readData = true,
    bool forceRemote = false,
  }) => fileSystem
      .readAsset(path, readData: readData, forceRemote: forceRemote)
      .then((entity) => entity == null ? null : _toTypedAsset(entity));

  @override
  FutureOr<bool> isInitialized() => fileSystem.isInitialized();

  @override
  Future<void> runInitialize() => fileSystem.runInitialize();

  @override
  @protected
  FutureOr<void> runDefault() => createDefault(this);

  @override
  @protected
  bool hasDefault() => createDefault != defaultCreateDefault;

  @override
  Future<Uint8List?> loadAbsolute(String path) => fileSystem.loadAbsolute(path);

  @override
  Future<bool> moveAbsolute(String oldPath, String newPath) =>
      fileSystem.moveAbsolute(oldPath, newPath);

  @override
  Future<FileSystemEntity<T>?> moveAsset(
    String path,
    String newPath, {
    bool forceSync = false,
  }) => fileSystem
      .moveAsset(path, newPath, forceSync: forceSync)
      .then((entity) => entity == null ? null : _toTypedAsset(entity));
}

class TypedKeyFileSystem<T> extends TypedFileSystem<T>
    with GeneralKeyFileSystem<T> {
  @override
  final KeyFileSystem fileSystem;
  final CreateDefaultCallback<TypedKeyFileSystem<T>> createDefault;

  @override
  RemoteFileSystem? get remoteSystem {
    final fs = fileSystem;
    if (fs is KeyDirectoryFileSystem) {
      final remote = fs.fileSystem;
      if (remote is RemoteFileSystem) return remote;
    }
    return null;
  }

  @protected
  TypedKeyFileSystem.raw(
    this.fileSystem, {
    required super.onDecode,
    required super.onEncode,
    super.onCreate,
    required super.config,
    this.createDefault = defaultCreateDefault,
  });

  /// An empty file system for a storage path that has been disabled.
  factory TypedKeyFileSystem.disabled(FileSystemConfig config) =
      _DisabledTypedKeyFileSystem<T>;

  factory TypedKeyFileSystem.build(
    FileSystemConfig config, {
    ExternalStorage? storage,
    bool useAndroidSaf = false,
    CreateDefaultCallback<TypedKeyFileSystem<T>> createDefault =
        defaultCreateDefault,
    required EncodeTypedFileSystemCallback<T> onEncode,
    required DecodeTypedFileSystemCallback<T> onDecode,
    CreateTypedFileSystemCallback<T>? onCreate,
  }) {
    TypedKeyFileSystem<T>? fileSystem;
    Future<void> createWrappedDefault(_) =>
        Future.value(fileSystem?.runDefault());
    final keySystem = KeyFileSystem.fromPlatform(
      config,
      storage: storage,
      useAndroidSaf: useAndroidSaf,
      createDefault: createWrappedDefault,
    );
    fileSystem = TypedKeyFileSystem.raw(
      keySystem,
      onEncode: onEncode,
      onDecode: onDecode,
      onCreate: onCreate,
      config: config,
      createDefault: createDefault,
    );
    return fileSystem;
  }

  @override
  Future<void> deleteFile(String key) => fileSystem.deleteFile(key);

  @override
  Future<T?> getFile(String key) async {
    final asset = await fileSystem.getFile(key);
    if (asset == null) return null;
    return onDecode(asset);
  }

  @override
  Future<List<String>> getKeys({bool excludePending = false}) async {
    final keys = await fileSystem.getKeys();
    final remote = remoteSystem;
    if (!excludePending || remote == null) return keys;
    final operations = await remote.operationsStream.first;
    return keys.where((key) {
      final path = remote.normalizePath(key + config.keySuffix);
      return !operations.any((op) => op.touches(path));
    }).toList();
  }

  @override
  Future<bool> hasKey(String key) => fileSystem.hasKey(key);

  /// For an uncached remote key, [createOnly] preserves any existing server
  /// value without renaming the key like [createFile] would.
  @override
  Future<void> updateFile(String key, T data, {bool createOnly = false}) {
    if (!createOnly) return fileSystem.updateFile(key, onEncode(data));
    final remote = remoteSystem;
    if (remote == null) {
      throw UnsupportedError('Conditional uploads require remote storage');
    }
    return remote.updateFile(
      normalizePath(key) + config.keySuffix,
      onEncode(data),
      createOnly: true,
    );
  }

  @override
  Future<String> createFile(String key, T data) =>
      super.createFile(key, onCreate?.call(data) ?? data);

  @override
  FutureOr<bool> isInitialized() {
    // Remote key stores create directories on demand. With no defaults to
    // install, reads and queued writes must also work without a connection.
    if (!hasDefault() && remoteSystem != null) return true;
    return fileSystem.isInitialized();
  }

  @override
  Future<void> runInitialize() => fileSystem.runInitialize();

  @override
  Future<void> reset() => fileSystem.reset();

  @override
  @protected
  FutureOr<void> runDefault() => createDefault(this);

  @override
  @protected
  bool hasDefault() => createDefault != defaultCreateDefault;
}

Never _disabledStorage([Object? data]) =>
    throw StateError('This storage directory is disabled');

class _DisabledTypedDirectoryFileSystem<T> extends TypedDirectoryFileSystem<T> {
  _DisabledTypedDirectoryFileSystem(FileSystemConfig config)
    : super.raw(
        MockFileSystem(config: config),
        config: config,
        onEncode: _disabledStorage,
        onDecode: _disabledStorage,
      );

  @override
  Future<FileSystemDirectory<T>> createDirectory(String path) async =>
      _disabledStorage();

  @override
  Future<void> deleteAsset(String path) async => _disabledStorage();

  @override
  Future<FileSystemEntity<T>?> moveAsset(
    String path,
    String newPath, {
    bool forceSync = false,
  }) async => _disabledStorage();

  @override
  Future<void> saveAbsolute(String path, Uint8List bytes) async =>
      _disabledStorage();

  @override
  Future<AssetLocation> saveFileStream(
    AssetLocation location,
    Stream<List<int>> bytes, {
    bool create = false,
    String? baseContentHash,
  }) async => _disabledStorage();
}

class _DisabledTypedKeyFileSystem<T> extends TypedKeyFileSystem<T> {
  _DisabledTypedKeyFileSystem(FileSystemConfig config)
    : super.raw(
        MockKeyFileSystem(config: config),
        config: config,
        onEncode: _disabledStorage,
        onDecode: _disabledStorage,
      );

  @override
  Future<void> deleteFile(String key) async => _disabledStorage();

  @override
  Future<void> saveAbsolute(String path, Uint8List bytes) async =>
      _disabledStorage();
}
