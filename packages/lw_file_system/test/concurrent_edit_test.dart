import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lw_file_system/lw_file_system.dart';

const _note = '/note.bfly';

DavRemoteDirectoryFileSystem _device(String directory, int port) =>
    DavRemoteDirectoryFileSystem(
      storage: DavRemoteStorage(
        username: 'test',
        url: 'http://127.0.0.1:$port',
        lastSynced: DateTime.utc(2025, 1, 1, 12),
        pinnedPaths: const {
          '': [_note],
        },
      ),
      config: FileSystemConfig(
        storeName: 'test',
        database: 'test',
        databaseVersion: 1,
        getDirectory: (_) async => directory,
      ),
    );

Future<String> _cached(RemoteFileSystem client, String path) async =>
    File(await client.getAbsolutePath(path)).readAsString();

// Keep the isolate closures outside the test so no server or test state is
// captured. Every launch of A can only reuse files on disk.
Future<(String, List<String>)> _editOffline(String root, int port) =>
    Isolate.run(() async {
      final a = _device(root, port);
      try {
        await a.pullFromRemote(_note);
        final before = await _cached(a, _note);
        a.setOnlineStatus(false);
        await a.updateFile(_note, utf8.encode('A draft!'));
        await a.updateFile(_note, utf8.encode('A latest'));
        return (
          before,
          [for (final op in await a.operationsStream.first) op.path],
        );
      } finally {
        a.client.close(force: true);
      }
    });

Future<(List<String>, String, List<String>)> _reconnect(
  String root,
  int port,
) => Isolate.run(() async {
  final a = _device(root, port);
  try {
    final queued = [for (final op in await a.operationsStream.first) op.path];
    await a.fullSync();
    return (
      queued,
      await _cached(a, _note),
      [for (final conflict in a.pendingConflicts) conflict.path],
    );
  } finally {
    a.client.close(force: true);
  }
});

void main() {
  late Directory tmp;
  late HttpServer server;
  late String root;
  late Map<String, String> files, tags;
  late List<(String, String, String?, String?, int)> writes;
  Completer<void>? reading, writing, release;
  String? unmodifiedSince;
  bool rejectCopy = false;

  DavRemoteDirectoryFileSystem open() {
    final client = _device(root, server.port);
    addTearDown(() => client.client.close(force: true));
    return client;
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('bf-edits-restart-');
    addTearDown(() => tmp.delete(recursive: true));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    root = '${tmp.path}/A';
    files = {_note: 'original'};
    tags = {_note: '"v1"'};
    writes = [];
    reading = writing = release = null;
    unmodifiedSince = null;
    rejectCopy = false;
    // Both clients write eight bytes in the same server timestamp interval.
    // Neither size nor the date can distinguish the revisions.
    final date = HttpDate.format(DateTime.utc(2025, 1, 1, 12));
    server.listen((request) async {
      final path = '/${request.uri.pathSegments.join('/')}';
      final content = files[path];
      final etag = tags[path];
      final response = request.response;
      final body = await utf8.decoder.bind(request).join();
      final match = request.headers.value(HttpHeaders.ifMatchHeader);
      final none = request.headers.value(HttpHeaders.ifNoneMatchHeader);
      if (request.method == 'PUT') {
        if (writing != null && !writing!.isCompleted) {
          writing!.complete();
          await release!.future;
        }
        unmodifiedSince = request.headers.value(
          HttpHeaders.ifUnmodifiedSinceHeader,
        );
        if (rejectCopy && path != _note) {
          response.statusCode = HttpStatus.forbidden;
        } else if ((match != null && match != etag && match != '*') ||
            (none == '*' && content != null)) {
          response.statusCode = HttpStatus.preconditionFailed;
        } else {
          files[path] = body;
          tags[path] = '"v${writes.length + 2}"';
          response.headers.set(HttpHeaders.etagHeader, tags[path]!);
          response.statusCode = content == null
              ? HttpStatus.created
              : HttpStatus.noContent;
        }
        writes.add((path, body, match, none, response.statusCode));
      } else if (content == null) {
        response.statusCode = HttpStatus.notFound;
      } else if (request.method == 'PROPFIND') {
        response.statusCode = HttpStatus.multiStatus;
        response.write(
          '<d:multistatus xmlns:d="DAV:"><d:response><d:href>${request.uri.path}</d:href>'
          '<d:propstat><d:prop><d:resourcetype/><d:getetag>$etag</d:getetag>'
          '<d:getlastmodified>$date</d:getlastmodified>'
          '<d:getcontentlength>${content.length}</d:getcontentlength></d:prop>'
          '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>',
        );
      } else if (request.method == 'GET' || request.method == 'HEAD') {
        if (reading != null && !reading!.isCompleted) {
          reading!.complete();
          await release!.future;
        }
        if (etag != null) response.headers.set(HttpHeaders.etagHeader, etag);
        response.headers.set(HttpHeaders.lastModifiedHeader, date);
        final since = request.headers.value(HttpHeaders.ifModifiedSinceHeader);
        if ((none != null && none == etag) ||
            (none == null &&
                since != null &&
                !HttpDate.parse(date).isAfter(HttpDate.parse(since)))) {
          response.statusCode = HttpStatus.notModified;
        } else if (request.method == 'GET') {
          response.write(content);
        }
      } else {
        response.statusCode = HttpStatus.methodNotAllowed;
      }
      await response.close();
    });
  });

  test(
    'offline edits survive restart, a conflicting upload and keepBoth',
    () async {
      final (initial, offline) = await _editOffline(root, server.port);
      expect(initial, 'original');
      expect(offline, [_note]);
      expect(writes, isEmpty);
      final b = _device('${tmp.path}/B', server.port);
      addTearDown(() => b.client.close(force: true));
      await b.pullFromRemote(_note);
      expect(await _cached(b, _note), 'original');
      await b.updateFile(_note, utf8.encode('B online'));
      await b.operationsStream
          .firstWhere((ops) => ops.isEmpty)
          .timeout(const Duration(seconds: 5));
      expect(files, {_note: 'B online'});

      final (restored, local, conflicts) = await _reconnect(root, server.port);
      expect(restored, [_note]);
      expect(local, 'A latest');
      expect(files, {_note: 'B online'}, reason: '$writes');
      expect(conflicts, [_note]);

      // The conflict must be recoverable even if the user closed the app
      // without choosing a resolution the first time.
      final a = open();
      await a.fullSync();
      final conflict = a.pendingConflicts.single;
      expect(conflict.path, _note);
      expect(conflict.localData, utf8.encode('A latest'));
      expect(conflict.remoteData, utf8.encode('B online'));
      final result = await a.resolveConflict(
        _note,
        ConflictResolution.keepBoth,
      );
      expect(result.success, isTrue);
      await a.operationsStream
          .firstWhere((ops) => ops.isEmpty)
          .timeout(const Duration(seconds: 5));
      await a.fullSync();
      expect(a.pendingConflicts, isEmpty);
      expect(await a.operationsStream.first, isEmpty);
      expect(files[_note], 'B online');
      final copy = files.keys.singleWhere((path) => path != _note);
      expect(copy, endsWith('.bfly'));
      expect(files[copy], 'A latest');
      expect(await _cached(a, _note), 'B online');
      expect(await _cached(a, copy), 'A latest');
      expect(writes.where((write) => write.$5 < 300).map((w) => w.$2), [
        'B online',
        'A latest',
      ]);
      expect(writes.singleWhere((write) => write.$1 == copy).$4, '*');
      expect(writes.where((w) => w.$1 == _note).map((w) => (w.$3, w.$5)), [
        ('"v1"', HttpStatus.noContent),
        ('"v1"', HttpStatus.preconditionFailed),
      ]);
    },
  );

  test(
    'a journal from before version tracking cannot overwrite another edit',
    () async {
      await _editOffline(root, server.port);
      final file = File('$root.sync.json');
      final old = jsonDecode(await file.readAsString()) as Map;
      old.remove('versions');
      await file.writeAsString(jsonEncode(old));
      files[_note] = 'B online';
      tags[_note] = '"v2"';
      final a = open();
      await a.fullSync();
      expect(writes.single.$4, '*');
      expect(writes.single.$5, HttpStatus.preconditionFailed);
      expect(await _cached(a, _note), 'A latest');
      expect(files[_note], 'B online');
      expect(a.pendingConflicts.single.path, _note);
    },
  );

  test(
    'a server change within the same second is downloaded exactly once',
    () async {
      final a = open();
      await a.pullFromRemote(_note);
      files[_note] = 'new text';
      tags[_note] = '"v2"';
      expect((await a.fullSync()).downloadedCount, 1);
      expect(await _cached(a, _note), 'new text');
      expect((await a.fullSync()).downloadedCount, 0);
      files[_note] = 'new edit';
      tags[_note] = '"v3"';
      await a.pullFromRemote(_note);
      expect(await _cached(a, _note), 'new edit');
      expect(writes, isEmpty);
    },
  );

  test('a delayed cache fill cannot replace pending bytes', () async {
    final a = open();
    reading = Completer<void>();
    release = Completer<void>();
    final loading = a.cache(_note);
    await reading!.future;
    a.setOnlineStatus(false);
    await a.updateFile(_note, utf8.encode('new edit'));
    release!.complete();
    await loading;
    expect(await _cached(a, _note), 'new edit');
    expect((await a.operationsStream.first).single.path, _note);
  });

  test(
    'independent local editors keep their own autosave destinations',
    () async {
      final a = open();
      await a.pullFromRemote(_note);
      a.setOnlineStatus(false);
      Future<String> save(String path, String base, String text) =>
          a.saveRevision(
            path,
            utf8.encode(text),
            baseContentHash: RemoteFileVersion.fromBytes(
              utf8.encode(base),
            ).digest,
          );
      expect(await save(_note, 'original', 'first'), _note);
      final copy = await save(_note, 'original', 'second');
      expect(copy, isNot(_note));
      expect(await save(copy, 'second', 'latest'), copy);
      expect(await _cached(a, _note), 'first');
      expect(await _cached(a, copy), 'latest');
      a.setOnlineStatus(true);
      await a.fullSync();
      expect(files, {_note: 'first', copy: 'latest'});
      expect(writes.singleWhere((w) => w.$1 == copy).$4, '*');
    },
  );

  test(
    'a following autosave uses the acknowledgement of the in-flight PUT',
    () async {
      final a = open();
      await a.pullFromRemote(_note);
      writing = Completer<void>();
      release = Completer<void>();
      await a.updateFile(_note, utf8.encode('first'));
      await writing!.future;
      await a.updateFile(_note, utf8.encode('second'));
      release!.complete();
      await a.fullSync();
      expect(writes.map((w) => (w.$2, w.$3)), [
        ('first', '"v1"'),
        ('second', '"v2"'),
      ]);
      expect(files[_note], 'second');
      expect(await a.operationsStream.first, isEmpty);
    },
  );

  test('without an ETag a matching base is bound to the server date', () async {
    tags.clear();
    final a = open();
    await a.pullFromRemote(_note);
    await a.updateFile(_note, utf8.encode('local'));
    await a.fullSync();
    expect(writes.single.$3, isNull);
    expect(unmodifiedSince, HttpDate.format(DateTime.utc(2025, 1, 1, 12)));
    expect(files[_note], 'local');
  });

  test('a weak tag never authorizes overwriting different bytes', () async {
    tags[_note] = 'W/"weak"';
    final a = open();
    await a.pullFromRemote(_note);
    files[_note] = 'B online';
    await a.updateFile(_note, utf8.encode('A latest'));
    await a.fullSync();
    expect(writes, isEmpty);
    expect(a.pendingConflicts.single.remoteData, utf8.encode('B online'));
    expect(await _cached(a, _note), 'A latest');
  });

  test('a lost acknowledgement does not create a spurious conflict', () async {
    final a = open();
    await a.pullFromRemote(_note);
    files[_note] = 'same';
    tags[_note] = '"v2"';
    await a.updateFile(_note, utf8.encode('same'));
    await a.fullSync();
    expect(writes.single.$5, HttpStatus.preconditionFailed);
    expect(await a.operationsStream.first, isEmpty);
    expect(a.pendingConflicts, isEmpty);
    await a.updateFile(_note, utf8.encode('next'));
    await a.fullSync();
    expect(writes.last.$3, '"v2"');
    expect(files[_note], 'next');
  });

  test(
    'failed resolution leaves both versions available for a later choice',
    () async {
      final a = open();
      await a.pullFromRemote(_note);
      files[_note] = 'B online';
      tags[_note] = '"v2"';
      await a.updateFile(_note, utf8.encode('draft'));
      await a.fullSync();
      await a.updateFile(_note, utf8.encode('latest'));
      await a.clearFailedOperations();
      expect((await a.operationsStream.first).single.isConflict, isTrue);
      await expectLater(
        a.deleteAsset(_note),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        a.moveAsset(_note, '/moved'),
        throwsA(isA<FileSystemException>()),
      );
      files[_note] = 'third edit';
      tags[_note] = '"v3"';
      await expectLater(
        a.resolveConflict(_note, ConflictResolution.keepLocal),
        throwsA(isA<NetworkException>()),
      );
      expect(writes.last.$3, '"v2"');
      expect(files[_note], 'third edit');
      rejectCopy = true;
      await expectLater(
        a.resolveConflict(_note, ConflictResolution.keepBoth),
        throwsA(isA<NetworkException>()),
      );
      expect(await _cached(a, _note), 'latest');
      expect(files, {_note: 'third edit'});
      expect(a.pendingConflicts.single.localData, utf8.encode('latest'));
      expect((await a.operationsStream.first).single.isConflict, isTrue);
      rejectCopy = false;
      expect(a.pendingConflicts.single.remoteData, utf8.encode('third edit'));
      final first = a.resolveConflict(_note, ConflictResolution.keepBoth);
      await expectLater(
        a.resolveConflict(_note, ConflictResolution.keepBoth),
        throwsStateError,
      );
      final copy = (await first).message!.conflictPath!;
      expect(files, {_note: 'third edit', copy: 'latest'});
      expect(await _cached(a, _note), 'third edit');
      expect(await a.operationsStream.first, isEmpty);
    },
  );
}
