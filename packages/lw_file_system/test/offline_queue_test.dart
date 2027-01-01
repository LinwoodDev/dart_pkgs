import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lw_file_system/lw_file_system.dart';

DavRemoteDirectoryFileSystem open(
  String root,
  int port, {
  String username = 'test',
  String name = '',
  bool scopeRemoteCache = false,
}) => DavRemoteDirectoryFileSystem(
  storage: DavRemoteStorage(
    name: name,
    username: username,
    url: 'http://127.0.0.1:$port',
  ),
  config: FileSystemConfig(
    scopeRemoteCache: scopeRemoteCache,
    getDirectory: (_) async => '$root/cache',
    storeName: 'test',
    database: 'test',
    databaseVersion: 1,
  ),
);

// No object from this isolate can be reused by the next client.
Future<void> saveOffline(String root, int port, {String name = ''}) =>
    Isolate.run(() async {
      final fs = open(root, port, name: name)..setOnlineStatus(false);
      await fs.cacheContent('/B/note', utf8.encode('old'));
      await fs.moveAsset('/B', '/A/B');
      await fs.updateFile('/A/B/note', utf8.encode('edited'));
      await fs.createDirectory('/new');
      await fs.createFile('/new/note', utf8.encode('new'));
      await fs.deleteAsset('/removed');
      fs.client.close();
    });

void main() {
  late Directory temp;
  late HttpServer server;
  late DavRemoteDirectoryFileSystem fs;
  late List<String> writes;
  late int response;
  Future<void> Function(HttpRequest)? delayResponse;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lw_offline_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    writes = [];
    delayResponse = null;
    response = HttpStatus.created;
    server.listen((request) async {
      final path = request.uri.path;
      final data = await utf8.decoder.bind(request).join();
      writes.add(switch (request.method) {
        'PUT' => 'PUT $path ${request.headers.value("If-None-Match")} $data',
        'MOVE' =>
          'MOVE $path ${Uri.parse(request.headers.value("Destination")!).path}',
        _ => '${request.method} $path',
      });
      request.response.statusCode = request.method == 'DELETE' ? 204 : response;
      await delayResponse?.call(request);
      await request.response.close();
    });
    fs = open(temp.path, server.port);
  });
  tearDown(() async {
    fs.setOnlineStatus(false);
    fs.client.close(force: true);
    await server.close(force: true);
    await temp.delete(recursive: true);
  });

  test(
    'a fresh client replays offline writes in order, even without pins',
    () async {
      await saveOffline(temp.path, server.port);
      expect(writes, isEmpty);
      expect(await fs.operationsStream.first, hasLength(5));
      expect((await fs.fullSync()).isFullySuccessful, isTrue);
      expect(writes, [
        'MOVE /B /A/B',
        'PUT /A/B/note null edited',
        'MKCOL /new',
        'PUT /new/note * new',
        'DELETE /removed',
      ]);
      expect(await fs.operationsStream.first, isEmpty);
      final journal = jsonDecode(
        await File('${temp.path}/cache.sync.json').readAsString(),
      );
      expect(journal['operations'], isEmpty);
      expect(
        journal['versions'].keys,
        unorderedEquals(['/A/B/note', '/new/note']),
      );
      expect(
        await File(await fs.getAbsolutePath('/A/B/note')).readAsString(),
        'edited',
      );
    },
  );

  test(
    'returning online retries a transient directory error before its children',
    () async {
      response = HttpStatus.serviceUnavailable;
      fs.setOnlineStatus(false);
      await fs.createDirectory('/folder');
      await fs.createFile('/folder/note', utf8.encode('new'));
      final failed = fs.syncEvents.firstWhere(
        (e) => e.type == SyncEventType.fileFailed,
      );
      fs.setOnlineStatus(true);
      await failed;
      expect(writes, ['MKCOL /folder']);
      fs.setOnlineStatus(false);
      response = HttpStatus.created;
      fs.setOnlineStatus(true);
      await fs.operationsStream.firstWhere((ops) => ops.isEmpty);
      expect(writes, [
        'MKCOL /folder',
        'MKCOL /folder',
        'PUT /folder/note * new',
      ]);
    },
  );

  test(
    'collision protects both copies across autosave, sync and deletion',
    () async {
      fs.setOnlineStatus(false);
      await fs.createFile('/note', utf8.encode('new'));
      await fs.updateFile('/note', utf8.encode('saved'));
      await fs.deleteCachedContent('/note');
      await expectLater(fs.clearCachedContent(), throwsStateError);
      response = HttpStatus.preconditionFailed;
      fs.setOnlineStatus(true);
      expect((await fs.fullSync()).isFullySuccessful, isFalse);
      await fs.updateFile('/note', utf8.encode('edited'));
      expect((await fs.fullSync()).isFullySuccessful, isFalse);
      expect(writes, ['PUT /note * saved']);
      expect(
        (await fs.getCachedContent('/note') as RawFileSystemFile).data,
        utf8.encode('edited'),
      );
      await fs.deleteAsset('/note');
      await fs.fullSync();
      expect(writes, ['PUT /note * saved']);
      expect(await fs.operationsStream.first, isEmpty);
    },
  );

  test('a failed MOVE prevents PUT to a foreign destination', () async {
    fs.setOnlineStatus(false);
    await fs.cacheContent('/old/file', utf8.encode('original'));
    await fs.moveAsset('/old', '/target');
    await fs.updateFile('/target/file', utf8.encode('edited'));
    response = HttpStatus.preconditionFailed;
    fs.setOnlineStatus(true);
    expect((await fs.fullSync()).isFullySuccessful, isFalse);
    expect(writes, ['MOVE /old /target']);
    expect(await fs.operationsStream.first, hasLength(2));
    response = HttpStatus.created;
    await fs.moveAsset('/target', '/free');
    expect((await fs.fullSync()).isFullySuccessful, isTrue);
    expect(writes, [
      'MOVE /old /target',
      'MOVE /old /free',
      'PUT /free/file null edited',
    ]);
  });

  test(
    'renaming locally created items rebases uploads and avoids overwrites',
    () async {
      fs.setOnlineStatus(false);
      await fs.createDirectory('/folder');
      await fs.createFile('/folder/item', utf8.encode('one'));
      final other = await fs.createFile('/folder/item', utf8.encode('two'));
      expect(other.path, '/folder/item (1)');
      await expectLater(
        fs.moveAsset(other.path, '/folder/item'),
        throwsA(isA<FileSystemException>()),
      );
      await fs.deleteAsset(other.path);
      await fs.moveAsset('/folder', '/moved');
      fs.setOnlineStatus(true);
      await fs.fullSync();
      expect(writes, ['MKCOL /moved', 'PUT /moved/item * one']);
    },
  );

  test('a moved item follows its newly created parent when renamed', () async {
    fs.setOnlineStatus(false);
    await fs.cacheContent('/X', utf8.encode('existing'));
    await fs.createDirectory('/A');
    await fs.moveAsset('/X', '/A/X');
    await fs.moveAsset('/A', '/B');
    fs.setOnlineStatus(true);
    await fs.fullSync();
    expect(writes, ['MKCOL /B', 'MOVE /X /B/X']);
  });

  test('a failed in-flight update can still be moved and retried', () async {
    final started = Completer<void>();
    final resume = Completer<void>();
    delayResponse = (request) async {
      if (started.isCompleted) return;
      request.response.statusCode = HttpStatus.serviceUnavailable;
      started.complete();
      await resume.future;
    };
    await fs.updateFile('/X', utf8.encode('edited'));
    await started.future;
    final moving = fs.moveAsset('/X', '/Y');
    resume.complete();
    await moving;
    await fs.fullSync();
    expect(writes, ['PUT /X null edited', 'MOVE /X /Y', 'PUT /Y null edited']);
  });

  test(
    'a late GET cannot replace an edit even after its PUT completed',
    () async {
      final started = Completer<void>();
      final resume = Completer<void>();
      delayResponse = (request) async {
        if (request.method != 'GET') return;
        started.complete();
        await resume.future;
        request.response.statusCode = HttpStatus.ok;
        request.response.write('old');
      };
      await fs.cacheContent('/X.bfly', utf8.encode('old'));
      final reading = fs.pullFromRemote('/X.bfly');
      await started.future;
      await fs.updateFile('/X.bfly', utf8.encode('edited'));
      await fs.operationsStream.firstWhere((ops) => ops.isEmpty);
      resume.complete();
      await reading;
      expect(
        (await fs.getCachedContent('/X.bfly') as RawFileSystemFile).data,
        utf8.encode('edited'),
      );
    },
  );

  test(
    'a connection loss during name lookup keeps a protected local copy',
    () async {
      fs.pauseSync();
      fs.client.connectionFactory = (_, _, _) async =>
          throw const SocketException('unreachable');
      final created = await fs.createFile('/draft', utf8.encode('offline'));
      expect(created.path, '/draft');
      expect(
        (await fs.getCachedContent('/draft') as RawFileSystemFile).data,
        utf8.encode('offline'),
      );
      expect((await fs.operationsStream.first).single.createOnly, isTrue);
      expect(writes, isEmpty);
    },
  );

  test(
    'a deleted name reused offline keeps the prior delete on its own path',
    () async {
      fs.setOnlineStatus(false);
      await fs.deleteAsset('/old');
      await fs.createFile('/old', utf8.encode('new'));
      await fs.moveAsset('/old', '/other');
      fs.setOnlineStatus(true);
      await fs.fullSync();
      expect(writes, ['DELETE /old', 'PUT /other * new']);
    },
  );

  test(
    'the retry timer resumes an upload without a connectivity event',
    () async {
      response = HttpStatus.serviceUnavailable;
      final failed = fs.syncEvents.firstWhere(
        (e) => e.type == SyncEventType.fileFailed,
      );
      await fs.createDirectory('/retry');
      await failed;
      response = HttpStatus.created;
      await fs.operationsStream.firstWhere((ops) => ops.isEmpty);
      expect(writes, ['MKCOL /retry', 'MKCOL /retry']);
    },
  );

  test('the same cache cannot replay changes to another account', () async {
    await saveOffline(temp.path, server.port);
    final other = open(temp.path, server.port, username: 'other');
    addTearDown(other.client.close);
    await expectLater(other.fullSync(), throwsStateError);
    expect(writes, isEmpty);
  });

  DavRemoteDirectoryFileSystem scopedClient({String username = 'test'}) {
    final client = open(
      temp.path,
      server.port,
      name: 'shared',
      username: username,
      scopeRemoteCache: true,
    );
    addTearDown(client.client.close);
    return client;
  }

  test(
    'only the original account can claim a named cache with offline writes',
    () async {
      await saveOffline(temp.path, server.port, name: 'shared');
      await fs.cacheContent('/A/B/private', utf8.encode('unrelated'));
      final other = scopedClient(username: 'other');
      expect(await other.operationsStream.first, isEmpty);
      expect(await other.getCachedContent('/A/B/note'), isNull);
      expect((await other.fullSync()).isFullySuccessful, isTrue);
      expect(writes, isEmpty);

      final owner = scopedClient();
      expect((await owner.fullSync()).isFullySuccessful, isTrue);
      expect(writes, [
        'MOVE /B /A/B',
        'PUT /A/B/note null edited',
        'MKCOL /new',
        'PUT /new/note * new',
        'DELETE /removed',
      ]);
      expect(await owner.getCachedContent('/A/B/private'), isNull);
      expect(
        await File('${temp.path}/cache/A/B/private').readAsString(),
        'unrelated',
      );
      expect(await owner.operationsStream.first, isEmpty);
      expect(await other.getCachedContent('/A/B/note'), isNull);
    },
  );

  test(
    'a legacy cache without a journal stays untouched and unclaimed',
    () async {
      await fs.cacheContent('/note', utf8.encode('private'));
      final client = scopedClient();
      expect((await client.fullSync()).isFullySuccessful, isTrue);
      expect(await client.getCachedContent('/note'), isNull);
      expect(writes, isEmpty);
      expect(await File('${temp.path}/cache/note').readAsString(), 'private');
    },
  );

  test(
    'a migrated queue survives a second restart and protects the new target',
    () async {
      final root = temp.path;
      final port = server.port;
      response = HttpStatus.notFound;
      await _failUpload(root, port);
      expect(writes, ['PUT /pending null latest']);
      writes.clear();
      response = HttpStatus.created;
      await _migrateOffline(root, port);
      expect(writes, isEmpty);
      final reopened = _openSubdirectory(root, port);
      addTearDown(reopened.client.close);
      expect((await reopened.fullSync()).isFullySuccessful, isTrue);
      expect(writes, ['PUT /state/pending * latest']);
      expect(await reopened.operationsStream.first, isEmpty);
    },
  );
}

DavRemoteDirectoryFileSystem _openSubdirectory(
  String root,
  int port, {
  bool migrate = false,
}) => DavRemoteDirectoryFileSystem(
  storage: DavRemoteStorage(
    username: 'test',
    url: 'http://127.0.0.1:$port',
    paths: const {'states': 'state'},
  ),
  config: FileSystemConfig(
    pathVariant: 'states',
    getDirectory: (_) async => '$root/cache',
    storeName: 'test',
    database: 'test',
    databaseVersion: 1,
    migrateFromRemoteRoot: migrate
        ? (
            directory: 'state',
            accepts: (op) => op.path == '/pending' || op.path == '/removed',
          )
        : null,
  ),
);

Future<void> _failUpload(String root, int port) => Isolate.run(() async {
  final old = open(root, port);
  await old.updateFile('/pending', utf8.encode('latest'));
  await old.operationsStream.firstWhere(
    (ops) => ops.single.hasPermanentlyFailed,
  );
  old.setOnlineStatus(false);
  await old.deleteAsset('/removed');
  old.client.close();
});

Future<void> _migrateOffline(String root, int port) => Isolate.run(() async {
  final migrated = _openSubdirectory(root, port, migrate: true)
    ..setOnlineStatus(false);
  await migrated.operationsStream.first;
  migrated.client.close();
});
