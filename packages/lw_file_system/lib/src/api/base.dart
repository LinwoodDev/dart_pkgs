import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:archive/archive.dart';
import 'package:async/async.dart';
import 'package:flutter/foundation.dart';
import 'package:lw_file_system/lw_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:rxdart/rxdart.dart';
import 'package:synchronized/synchronized.dart';

import 'io.dart';
import 'html_stub.dart' if (dart.library.js_interop) 'html.dart';

part 'base/directory.dart';
part 'base/key.dart';

typedef CreateDefaultCallback<T extends GeneralFileSystem> =
    FutureOr<void> Function(T fileSystem);

void defaultCreateDefault(GeneralFileSystem fileSystem) {}

abstract class GeneralFileSystem {
  final FileSystemConfig config;

  GeneralFileSystem({required this.config});

  FutureOr<bool> isInitialized();

  Future<void> runInitialize();

  Future<void> reset();

  final _initializeLock = Lock();

  Future<void> initialize({bool force = false}) async {
    return _initializeLock.synchronized(() async {
      if (force) await reset();
      if (force || !await isInitialized()) {
        await runInitialize();
      }
    });
  }

  @protected
  FutureOr<void> runDefault();

  @protected
  bool hasDefault();

  ExternalStorage? get storage => null;

  String normalizePath(String path) {
    path = path.replaceAll('\\', '/');
    var depth = 0;
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (--depth < 0) {
          throw ArgumentError.value(
            path,
            'path',
            'Path must stay inside the storage directory',
          );
        }
      } else {
        depth++;
      }
    }
    return universalPathContext.canonicalize(path);
  }

  String normalizeRelativePath(String path) {
    path = normalizePath(path);
    return path.startsWith('/') ? path.substring(1) : path;
  }

  String convertNameToFileSystem({
    String? name,
    String? suffix,
    String? directory,
  }) => convertNameToFile(
    name: name,
    suffix: suffix,
    directory: directory,
    getUnnamed: config.getUnnamed,
  );

  Future<String> _findAvailableName(
    String path,
    Future<bool> Function(String) hasAsset,
  ) async {
    final dir = p.dirname(path);
    final fileExtension = p.extension(path);
    final name = p.basenameWithoutExtension(path);
    var newName = name;
    var i = 1;
    while (await hasAsset(
      universalPathContext.join(dir, '$newName$fileExtension'),
    )) {
      newName = '$name ($i)';
      i++;
    }
    return universalPathContext.join(dir, '$newName$fileExtension');
  }

  FutureOr<String> getAbsolutePath(String relativePath) async {
    relativePath = normalizeRelativePath(relativePath);
    final root = await getDirectory();
    final context = p.Context(style: p.Style.posix, current: root);
    final absolute = context.normalize(context.absolute(relativePath));
    final normalizedRoot = context.normalize(root);
    if (absolute != normalizedRoot &&
        !context.isWithin(normalizedRoot, absolute)) {
      throw ArgumentError.value(
        relativePath,
        'relativePath',
        'Path must stay inside the storage directory',
      );
    }
    return absolute;
  }

  Future<String> getDirectory() async {
    final storage = this.storage;
    if (storage is! LocalStorage) {
      return config.getDirectory(storage);
    }
    final variant = storage.getFullPath(config.currentPathVariant);
    if (variant.isEmpty) {
      return config.getDirectory(storage);
    }
    return variant;
  }

  Future<String?> toRelativePath(String path) async {
    final root = universalPathContext.normalize(
      (await getDirectory()).replaceAll('\\', '/'),
    );
    path = universalPathContext.normalize(path.replaceAll('\\', '/'));
    if (path == root) return '';
    if (universalPathContext.isRelative(path)) {
      return normalizePath(path);
    }
    if (universalPathContext.isWithin(root, path)) {
      return universalPathContext.relative(path, from: root);
    }
    return null;
  }

  Future<Uint8List?> loadAbsolute(String path) => Future.value(null);

  Future<void> saveAbsolute(String path, Uint8List bytes) => Future.value();

  Future<bool> moveAbsolute(String oldPath, String newPath) =>
      Future.value(false);

  Future<void> release() => Future.value();
}

Archive exportDirectory(RawFileSystemDirectory directory, {int? lastModTime}) {
  final archive = Archive();
  void addToArchive(RawFileSystemEntity asset) {
    final path = asset.pathWithoutLeadingSlash;
    if (asset is RawFileSystemFile) {
      final data = asset.data;
      if (data == null) return;
      final file = ArchiveFile.bytes(path, data);
      if (lastModTime != null) file.lastModTime = lastModTime;
      archive.addFile(file);
    } else if (asset is RawFileSystemDirectory) {
      archive.addFile(ArchiveFile.directory(path));
      var assets = asset.assets;
      for (var current in assets) {
        addToArchive(current);
      }
    }
  }

  addToArchive(directory);
  return archive;
}
