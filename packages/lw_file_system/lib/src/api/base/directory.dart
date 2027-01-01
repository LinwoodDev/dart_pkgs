part of '../base.dart';

const allListLevel = -1;
const oneListLevel = 1;
const noListLevel = 0;

mixin GeneralDirectoryFileSystem<T> on GeneralFileSystem {
  Future<FileSystemDirectory<T>> getRootDirectory({
    int listLevel = oneListLevel,
    bool readData = true,
    bool forceRemote = false,
  }) {
    return getAsset('', listLevel: listLevel, forceRemote: forceRemote).then((
      value,
    ) {
      if (value is FileSystemDirectory<T>) {
        return value;
      }
      return FileSystemDirectory<T>(
        AssetLocation(path: '', remote: storage?.identifier ?? ''),
      );
    });
  }

  Future<FileSystemEntity<T>?> readAsset(
    String path, {
    bool readData = true,
    bool forceRemote = false,
  });

  /// Read a device file without resolving it against the storage directory.
  Future<FileSystemFile<T>?> readAbsoluteAsset(
    String path, {
    bool readData = true,
  });

  /// List the directory itself and its descendants without loading file data.
  ///
  /// Unlike the progressive browser listing, this propagates read errors and
  /// fails if a listed subdirectory disappears. An unused root may be absent.
  Stream<FileSystemEntity<T>> walk([String path = '']) async* {
    final directory = await readAsset(path, readData: false);
    if (directory == null && path.isEmpty) return;
    if (directory is! FileSystemDirectory<T>) {
      throw StateError('Cannot read directory $path');
    }
    yield directory;
    for (final entity in directory.assets) {
      if (entity is FileSystemDirectory<T>) {
        yield* walk(entity.path);
      } else {
        yield entity;
      }
    }
  }

  Stream<FileSystemEntity<T>?> fetchAsset(
    String path, {
    int listLevel = oneListLevel,
    bool readData = true,
    bool forceRemote = false,
    bool absolute = false,
  }) async* {
    if (absolute) {
      yield await readAbsoluteAsset(path, readData: readData);
      return;
    }
    final nextLevel = listLevel <= 0 ? listLevel : (listLevel - 1);
    final asset = await readAsset(
      path,
      readData: readData,
      forceRemote: forceRemote,
    );
    if (listLevel == 0 || asset is! FileSystemDirectory<T>) {
      yield asset;
      return;
    }
    final assets = <FileSystemEntity<T>>[];
    FileSystemDirectory<T> getDir() => asset.withAssets(assets);
    yield getDir();
    for (final child in asset.assets) {
      int? index;
      if (child is FileSystemFile<T>) {
        assets.add(child);
        yield getDir();
      } else {
        await for (final file in fetchAsset(
          child.path,
          listLevel: nextLevel,
          readData: readData,
          forceRemote: forceRemote,
        ).handleError((_, _) {})) {
          if (file == null) continue;
          if (index == null) {
            index = assets.length;
            assets.add(file);
          } else {
            assets[index] = file;
          }
          yield getDir();
        }
      }
    }
  }

  Stream<List<FileSystemEntity<T>>> fetchAssets(
    Stream<String> paths, {
    int listLevel = oneListLevel,
    bool forceRemote = false,
  }) {
    final files = <FileSystemEntity<T>>[];
    final streams = paths.asyncExpand((e) async* {
      int? index;
      await for (final file in fetchAsset(
        e,
        listLevel: listLevel,
        forceRemote: forceRemote,
      )) {
        if (file == null) continue;
        if (index == null) {
          index = files.length;
          files.add(file);
        } else {
          files[index] = file;
        }
        yield null;
      }
    });
    return streams.map((event) => files);
  }

  Stream<List<FileSystemEntity<T>>> fetchAssetsSync(
    Iterable<String> paths, {
    int listLevel = oneListLevel,
    bool forceRemote = false,
  }) => fetchAssets(
    Stream.fromIterable(paths),
    listLevel: listLevel,
    forceRemote: forceRemote,
  );

  Future<FileSystemEntity<T>?> getAsset(
    String path, {
    int listLevel = oneListLevel,
    bool readData = true,
    bool forceRemote = false,
    bool absolute = false,
  }) => fetchAsset(
    path,
    listLevel: listLevel,
    readData: readData,
    forceRemote: forceRemote,
    absolute: absolute,
  ).last;
  Future<FileSystemDirectory<T>> createDirectory(String path);
  Future<void> updateFile(String path, T data, {bool forceSync = false});
  Future<String> findAvailableName(String path) =>
      _findAvailableName(path, hasAsset);

  Future<FileSystemFile<T>> createFileWithName(
    T data, {
    String? name,
    String? suffix,
    String? directory,
  }) {
    final path = convertNameToFileSystem(
      name: name,
      suffix: suffix,
      directory: directory,
    );
    return createFile(path, data);
  }

  Future<FileSystemFile<T>> createFile(
    String path,
    T data, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    final uniquePath = await findAvailableName(path);
    return updateFile(uniquePath, data, forceSync: forceSync).then(
      (_) => FileSystemFile(
        AssetLocation(path: uniquePath, remote: storage?.identifier ?? ''),
        data: data,
      ),
    );
  }

  Future<bool> hasAsset(String path) => getAsset(
    path,
    listLevel: noListLevel,
    readData: false,
  ).then((value) => value != null);
  Future<void> deleteAsset(String path);

  /// Rename in place, keeping a file's extension and avoiding collisions.
  Future<FileSystemEntity<T>?> renameAssetWithName(
    FileSystemEntity<T> asset,
    String name,
  ) async {
    final path = convertNameToFileSystem(
      name: name,
      suffix: asset is FileSystemFile<T> && asset.fileExtension.isNotEmpty
          ? '.${asset.fileExtension}'
          : null,
      directory: asset.location.parent,
    );
    if (normalizePath(path) == normalizePath(asset.path)) return asset;
    return moveAsset(asset.path, await findAvailableName(path));
  }

  Future<FileSystemEntity<T>?> renameAsset(String path, String newName) async {
    path = normalizePath(path);
    if (newName.startsWith('/')) {
      newName = newName.substring(1);
    }
    final newPath = '${path.substring(0, path.lastIndexOf('/') + 1)}$newName';
    return moveAsset(path, newPath);
  }

  Future<FileSystemEntity<T>?> duplicateAsset(
    String path,
    String newPath, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    final asset = await getAsset(path, listLevel: noListLevel, readData: false);
    if (asset == null) return null;
    if (asset is FileSystemFile<T>) {
      final resolved = asset.hasData
          ? asset
          : await getAsset(path, listLevel: noListLevel, readData: true);
      final data = resolved is FileSystemFile<T> ? resolved.data : null;
      if (data != null) {
        return createFile(newPath, data, forceSync: forceSync);
      }
    } else if (asset is FileSystemDirectory<T>) {
      var newDir = await createDirectory(newPath);
      for (var child in asset.assets) {
        await duplicateAsset(
          '$path/${child.fileName}',
          '$newPath/${child.fileName}',
          forceSync: forceSync,
        );
      }
      return newDir;
    }
    return null;
  }

  static Stream<List<FileSystemEntity<T>>> fetchAssetsGlobal<T>(
    Stream<AssetLocation> locations,
    Map<String, GeneralDirectoryFileSystem<T>> fileSystems, {
    int listLevel = oneListLevel,
  }) {
    final files = <FileSystemEntity<T>>[];
    final streams = locations.asyncExpand((e) async* {
      final fileSystem = fileSystems[e.remote];
      if (fileSystem == null) return;
      int? index;
      await for (final file
          in fileSystem
              .fetchAsset(e.path, listLevel: listLevel, absolute: e.absolute)
              .whereNotNull()) {
        if (index == null) {
          index = files.length;
          files.add(file);
        } else {
          files[index] = file;
        }
        yield null;
      }
    });
    return streams.map((event) => List.of(files));
  }

  static Stream<List<FileSystemEntity<T>>> fetchAssetsGlobalSync<T>(
    Iterable<AssetLocation> locations,
    Map<String, GeneralDirectoryFileSystem<T>> fileSystems, {
    int listLevel = oneListLevel,
  }) => fetchAssetsGlobal(
    Stream.fromIterable(locations),
    fileSystems,
    listLevel: listLevel,
  );

  Future<FileSystemEntity<T>?> moveAsset(
    String path,
    String newPath, {
    bool forceSync = false,
  });

  @override
  Future<void> reset() async {
    final files = await getRootDirectory(readData: false);
    for (final file in files.assets) {
      deleteAsset(file.path);
    }
  }
}

abstract class DirectoryFileSystem extends GeneralFileSystem
    with GeneralDirectoryFileSystem<Uint8List> {
  final CreateDefaultCallback<DirectoryFileSystem> createDefault;

  DirectoryFileSystem({
    required super.config,
    this.createDefault = defaultCreateDefault,
  });

  /// Saves a stream, buffering only on backends that use byte-based writes.
  Future<String> saveFileStream(
    String path,
    Stream<List<int>> bytes, {
    bool absolute = false,
    bool create = false,
  }) async {
    final buffer = await bytes.fold(
      BytesBuilder(copy: false),
      (buffer, chunk) => buffer..add(chunk),
    );
    final data = buffer.takeBytes();
    if (absolute) {
      await saveAbsolute(path, data);
    } else if (create) {
      return (await createFile(path, data)).path;
    } else {
      await updateFile(path, data);
    }
    return path;
  }

  factory DirectoryFileSystem.fromPlatform(
    FileSystemConfig config, {
    ExternalStorage? storage,
    bool useIsolates = false,
    bool useAndroidSaf = false,
    CreateDefaultCallback<DirectoryFileSystem> createDefault =
        defaultCreateDefault,
  }) {
    if (kIsWeb) {
      return WebDirectoryFileSystem(
        config: config,
        createDefault: createDefault,
      );
    }

    return switch (storage) {
      DavRemoteStorage e => DavRemoteDirectoryFileSystem(
        config: config,
        storage: e,
        createDefault: createDefault,
      ),

      LocalStorage e when useAndroidSaf && Platform.isAndroid =>
        AndroidSafDirectoryFileSystem(
          config: config,
          storage: e,
          createDefault: createDefault,
          useIsolates: useIsolates,
        ),

      LocalStorage e => IODirectoryFileSystem(
        config: config,
        storage: e,
        createDefault: createDefault,
        useIsolates: useIsolates,
      ),

      _ when useAndroidSaf && Platform.isAndroid =>
        AndroidSafDirectoryFileSystem(
          config: config,
          createDefault: createDefault,
          useIsolates: useIsolates,
        ),

      _ => IODirectoryFileSystem(
        config: config,
        createDefault: createDefault,
        useIsolates: useIsolates,
      ),
    };
  }

  @override
  Future<RawFileSystemFile?> readAbsoluteAsset(
    String path, {
    bool readData = true,
  }) async {
    final bytes = await loadAbsolute(path);
    if (bytes == null) return null;
    return RawFileSystemFile(
      AssetLocation(
        path: path,
        remote: storage?.identifier ?? '',
        absolute: true,
      ),
      data: readData ? bytes : null,
      size: bytes.length,
    );
  }

  @override
  @protected
  FutureOr<void> runDefault() => createDefault(this);

  @override
  @protected
  bool hasDefault() => createDefault != defaultCreateDefault;
}
