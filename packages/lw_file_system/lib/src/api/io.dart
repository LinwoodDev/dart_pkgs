import 'dart:async';
import 'dart:io' hide FileSystemEntity;
import 'dart:io' as io show FileSystemEntity;

import 'package:flutter/foundation.dart';
import 'package:lw_file_system/lw_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

Future<void> _updateFile((String, Uint8List) request) =>
    _writeFile(request.$1, Stream.value(request.$2));

Future<void> _writeFile(
  String target,
  Stream<List<int>> bytes, {
  bool create = false,
}) async {
  final link = Link(target);
  if (!create && await link.exists()) {
    target = await link.resolveSymbolicLinks();
  }
  final parent = File(target).parent;
  await parent.create(recursive: true);
  final temporary = await parent.createTemp('.lw-file-system-');
  try {
    final staged = File.fromUri(temporary.uri.resolve('data'));
    final output = await staged.open(mode: FileMode.write);
    try {
      await for (final chunk in bytes) {
        await output.writeFrom(chunk);
      }
      // Make the data durable before replacing the previous save.
      await output.flush();
    } finally {
      await output.close();
    }
    if (create &&
        await io.FileSystemEntity.type(target, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw FileSystemException('Destination already exists', target);
    }
    // The staging file is on the same filesystem as the destination.
    await staged.rename(target);
  } finally {
    await temporary.delete(recursive: true);
  }
}

class IODirectoryFileSystem extends DirectoryFileSystem {
  @override
  final LocalStorage? storage;
  final bool useIsolates;

  final _lock = Lock();

  IODirectoryFileSystem({
    this.storage,
    required super.config,
    super.createDefault,
    this.useIsolates = false,
  });

  @override
  Future<String> saveFileStream(
    String path,
    Stream<List<int>> bytes, {
    bool absolute = false,
    bool create = false,
  }) async {
    if (path.startsWith('content://')) {
      throw ArgumentError.value(path, 'path', 'Content URIs require SAF');
    }
    return _lock.synchronized(() async {
      final destination = create && !absolute
          ? await findAvailableName(normalizePath(path))
          : path;
      final target = absolute
          ? destination
          : await getAbsolutePath(destination);
      await _writeFile(target, bytes, create: create);
      return destination;
    });
  }

  String get remoteName => storage?.identifier ?? '';

  @override
  Future<bool> moveAbsolute(String oldPath, String newPath) =>
      _moveAbsolute(oldPath, newPath, merge: true);

  Future<bool> _moveAbsolute(
    String oldPath,
    String newPath, {
    bool merge = false,
  }) async {
    if (oldPath.isEmpty) {
      oldPath = await getDirectory();
    }
    if (newPath.isEmpty) {
      newPath = await getDirectory();
    }
    oldPath = universalPathContext.normalize(oldPath.replaceAll('\\', '/'));
    newPath = universalPathContext.normalize(newPath.replaceAll('\\', '/'));
    if (oldPath == newPath) {
      return false;
    }

    final type = await io.FileSystemEntity.type(oldPath, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw FileSystemException('Cannot move a symbolic link', oldPath);
    }
    if (type == FileSystemEntityType.notFound) return false;

    final destinationType = await io.FileSystemEntity.type(
      newPath,
      followLinks: false,
    );
    final bothDirectories =
        type == FileSystemEntityType.directory &&
        destinationType == FileSystemEntityType.directory;
    if (universalPathContext.isWithin(oldPath, newPath) ||
        (destinationType != FileSystemEntityType.notFound &&
            !bothDirectories)) {
      throw FileSystemException(
        'Destination already exists or is inside source',
        newPath,
      );
    }
    final nonEmpty =
        bothDirectories && !await Directory(newPath).list().isEmpty;
    if (bothDirectories) {
      final source = await Directory(oldPath).resolveSymbolicLinks();
      final target = await Directory(newPath).resolveSymbolicLinks();
      if ((nonEmpty && !merge) ||
          p.equals(source, target) ||
          p.isWithin(source, target) ||
          p.isWithin(target, source)) {
        throw FileSystemException('Destination already exists', newPath);
      }
      if (nonEmpty) await _checkMerge(Directory(oldPath), newPath);
    }
    await Directory(newPath).parent.create(recursive: true);

    // Try atomic rename first
    try {
      if (type == FileSystemEntityType.file) {
        await File(oldPath).rename(newPath);
        return true;
      } else if (type == FileSystemEntityType.directory && !nonEmpty) {
        await Directory(oldPath).rename(newPath);
        return true;
      }
    } catch (_) {
      // Fallback to copy-delete if rename fails (e.g. cross-device)
    }

    if (type == FileSystemEntityType.file) {
      final file = File(oldPath);
      final newFile = File(newPath);
      await newFile.parent.create(recursive: true);
      // Use copy which is more efficient than reading bytes
      await file.copy(newPath);
      await file.delete();
      return true;
    } else if (type == FileSystemEntityType.directory) {
      await Directory(newPath).create(recursive: true);
      final oldDirectory = Directory(oldPath);
      final files = await oldDirectory.list(followLinks: false).toList();
      for (final file in files) {
        final destination = p.join(newPath, p.basename(file.path));
        if (!await _moveAbsolute(file.path, destination, merge: merge)) {
          return false;
        }
      }
      try {
        await oldDirectory.delete();
      } on FileSystemException {
        // A selected data root may be writable but not removable.
        if (!merge ||
            (await oldDirectory.exists() &&
                !await oldDirectory.list().isEmpty)) {
          rethrow;
        }
      }
      return true;
    }
    return false;
  }

  // Check all overlapping directories before moving any of their contents.
  Future<void> _checkMerge(Directory source, String target) async {
    await for (final entry in source.list(followLinks: false)) {
      final destination = p.join(target, p.basename(entry.path));
      final type = await io.FileSystemEntity.type(
        destination,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) continue;
      if (entry is! Directory || type != FileSystemEntityType.directory) {
        throw FileSystemException('Destination already exists', destination);
      }
      await _checkMerge(entry, destination);
    }
  }

  @override
  Future<Uint8List?> loadAbsolute(String path) async {
    var file = File(path);
    if (await file.exists()) {
      return await file.readAsBytes();
    }
    return null;
  }

  @override
  Future<void> saveAbsolute(String path, Uint8List bytes) =>
      _lock.synchronized(() => _updateFile((path, bytes)));

  @override
  Future<RawFileSystemDirectory> createDirectory(String path) async {
    path = normalizePath(path);
    return _lock.synchronized(() async {
      final directory = Directory(await getAbsolutePath(path));
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      return RawFileSystemDirectory(
        AssetLocation(path: path, remote: remoteName),
        assets: [],
      );
    });
  }

  @override
  Future<FileSystemEntity<Uint8List>?> moveAsset(
    String path,
    String newPath, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    newPath = normalizePath(newPath);
    if (path == newPath) return getAsset(path);

    return _lock.synchronized(() async {
      final oldAbsolutePath = await getAbsolutePath(path);
      final newAbsolutePath = await getAbsolutePath(newPath);
      if (!await _moveAbsolute(oldAbsolutePath, newAbsolutePath)) return null;
      return getAsset(newPath, listLevel: 0);
    });
  }

  @override
  Future<void> deleteAsset(String path) async {
    path = normalizePath(path);
    return _lock.synchronized(() async {
      final absPath = await getAbsolutePath(path);
      final stat = await FileStat.stat(absPath);
      final type = stat.type;
      if (type == FileSystemEntityType.file) {
        await File(absPath).delete();
      } else if (type == FileSystemEntityType.directory) {
        await Directory(absPath).delete(recursive: true);
      }
    });
  }

  @override
  Future<void> updateFile(
    String path,
    Uint8List data, {
    bool forceSync = false,
  }) async {
    path = normalizePath(path);
    path = await getAbsolutePath(path);
    return _lock.synchronized(() async {
      if (useIsolates) {
        await compute(_updateFile, (path, data));
      } else {
        await _updateFile((path, data));
      }
    });
  }

  @override
  Future<FileSystemEntity<Uint8List>?> readAsset(
    String path, {
    bool readData = true,
    bool forceRemote = false,
  }) async {
    path = normalizePath(path);
    final absolutePath = await getAbsolutePath(path);
    final absolutePathPosix = absolutePath.replaceAll('\\', '/');
    final file = File(absolutePath);
    if (await file.exists()) {
      return FileSystemFile(
        AssetLocation(path: path, remote: remoteName),
        data: readData ? await file.readAsBytes() : null,
      );
    }
    final directory = Directory(absolutePath);
    if (await directory.exists()) {
      return FileSystemDirectory(
        AssetLocation(path: path, remote: remoteName),
        assets: (await Future.wait(
          (await directory.list(followLinks: false).toList()).map((e) async {
            final current = universalPathContext.join(
              path,
              universalPathContext.relative(
                e.path.replaceAll('\\', '/'),
                from: absolutePathPosix,
              ),
            );
            final normalizedCurrent = normalizePath(current);
            if (e is File) {
              return RawFileSystemFile(
                AssetLocation(path: normalizedCurrent, remote: remoteName),
                data: readData ? await e.readAsBytes() : null,
              );
            } else if (e is Directory) {
              return RawFileSystemDirectory(
                AssetLocation(path: normalizedCurrent, remote: remoteName),
              );
            }
            return null;
          }),
        )).nonNulls.toList(),
      );
    }
    return null;
  }

  @override
  Future<bool> isInitialized() async =>
      Directory(await getDirectory()).exists();

  @override
  Future<void> runInitialize() async {
    await createDirectory('');
    await createDefault(this);
  }
}
