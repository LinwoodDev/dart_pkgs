import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lw_file_system/lw_file_system.dart';

void main() {
  late Directory tempDir;
  late HttpServer server;
  late List<String> methods;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lw_file_system_dav_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    methods = [];
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  DavRemoteDirectoryFileSystem createFileSystem({
    String? password,
    DateTime? lastSynced,
    Map<String, String> paths = const {},
    String variant = '',
  }) {
    final storage = DavRemoteStorage(
      name: 'dav',
      username: 'test',
      url: 'http://${server.address.host}:${server.port}',
      paths: paths,
      lastSynced: lastSynced,
    );
    final passwordStorage = InMemoryPasswordStorage();
    if (password != null) passwordStorage.write(storage, password);
    return DavRemoteDirectoryFileSystem(
      storage: storage,
      config: FileSystemConfig(
        passwordStorage: passwordStorage,
        storeName: 'test_store',
        variant: variant,
        getDirectory: (_) async => '${tempDir.path}/cache',
        database: 'test_db',
        databaseVersion: 1,
      ),
    );
  }

  test(
    'a delayed PUT reconciles dates only for identical WebDAV bytes',
    () async {
      const path = '/note';
      final edit = DateTime.utc(2025, 1, 1, 10, 5);
      var modified = DateTime.utc(2025, 1, 1, 10, 10);
      var content = 'before';
      final handling = server.forEach((request) async {
        methods.add(request.method);
        final response = request.response;
        switch (request.method) {
          case 'PROPFIND':
            response.statusCode = HttpStatus.multiStatus;
            response.write(
              '<d:multistatus xmlns:d="DAV:"><d:response><d:href>$path</d:href>'
              '<d:propstat><d:prop><d:resourcetype/><d:getlastmodified>'
              '${HttpDate.format(modified)}</d:getlastmodified></d:prop>'
              '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>',
            );
          case 'PUT':
            content = await utf8.decoder.bind(request).join();
            response.statusCode = HttpStatus.noContent;
          case 'GET':
            final since = request.headers.value(
              HttpHeaders.ifModifiedSinceHeader,
            );
            if (since != null && !modified.isAfter(HttpDate.parse(since))) {
              response.statusCode = HttpStatus.notModified;
            } else {
              response.write(content);
            }
        }
        await response.close();
      });
      final offline = createFileSystem()..setOnlineStatus(false);
      await offline.updateFile(path, utf8.encode('local'));
      final file = File(await offline.getAbsolutePath(path));
      await file.setLastModified(edit);
      final client = createFileSystem(lastSynced: DateTime.utc(2025, 1, 1, 10));
      for (var i = 0; i < 2; i++) {
        final result = await client.fullSync(paths: [path]);
        expect(result.isFullySuccessful, isTrue);
        expect(client.pendingConflicts, isEmpty);
        expect((await client.getSyncFile(path)).status, FileSyncStatus.synced);
        expect(await file.lastModified(), modified.toLocal());
      }
      expect(content, 'local');
      expect(await client.operationsStream.first, isEmpty);

      // An older server clock must not turn a different file into a cache hit.
      modified = edit;
      content = 'other';
      await client.fullSync(paths: [path]);
      final conflict = client.pendingConflicts.single;
      expect(conflict.localData, utf8.encode('local'));
      expect(conflict.remoteData, utf8.encode('other'));
      expect(await file.readAsString(), 'local');
      expect(content, 'other');
      await client.resolveConflict(path, ConflictResolution.keepRemote);
      expect(client.pendingConflicts, isEmpty);
      expect(await file.readAsString(), 'other');
      expect((await client.getSyncFile(path)).status, FileSyncStatus.synced);
      expect(methods.where((m) => m == 'PUT'), hasLength(1));
      expect(methods.where((m) => m == 'GET'), hasLength(2));
      await server.close();
      await handling;
    },
  );

  test(
    'sync reaches a restarted server after a broken listing request',
    () async {
      final fs = createFileSystem();
      addTearDown(fs.client.close);
      server.listen((request) async {
        final data = await utf8.decoder.bind(request).join();
        methods.add('${request.method} ${request.uri.path}');
        if (methods.length == 1) {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.destroy();
          return;
        }
        if (request.method == 'PROPFIND') {
          request.response.statusCode = HttpStatus.multiStatus;
          request.response.write(
            '<d:multistatus xmlns:d="DAV:"><d:response><d:href>/</d:href>'
            '<d:prop><d:resourcetype><d:collection/></d:resourcetype>'
            '</d:prop></d:response></d:multistatus>',
          );
        } else {
          expect(data, 'edit');
          request.response.statusCode = HttpStatus.created;
        }
        await request.response.close();
      });
      await expectLater(
        fs.readAsset('/folder'),
        throwsA(isA<NetworkException>()),
      );
      expect(fs.isOnline, isFalse);
      await fs.updateFile('/note', utf8.encode('edit'));
      expect((await fs.fullSync()).isFullySuccessful, isTrue);
      expect(fs.isOnline, isTrue);
      expect(methods, ['PROPFIND /folder', 'PROPFIND /', 'PUT /note']);
    },
  );

  test(
    'opening a note during a local edit returns the new pending bytes',
    () async {
      final fs = createFileSystem()..pauseSync();
      addTearDown(fs.client.close);
      final started = Completer<void>();
      final resume = Completer<void>();
      server.listen((request) async {
        started.complete();
        await resume.future;
        request.response.write('old');
        await request.response.close();
      });
      await fs.cacheContent('/note', utf8.encode('old'));
      final opening = fs.readAsset('/note');
      await started.future;
      await fs.updateFile('/note', utf8.encode('new'));
      resume.complete();
      expect((await opening as RawFileSystemFile).data, utf8.encode('new'));
    },
  );

  test(
    'an unpinned edit is revalidated and refreshes the offline copy',
    () async {
      final fs = createFileSystem();
      addTearDown(fs.client.close);
      var tag = '"one"';
      final tags = <String?>[];
      server.listen((request) async {
        await request.drain<void>();
        final response = request.response;
        final validator = request.headers.value(HttpHeaders.ifNoneMatchHeader);
        response.headers.set(HttpHeaders.etagHeader, tag);
        if (request.method == 'GET') {
          tags.add(validator);
          if (validator == tag) {
            response.statusCode = HttpStatus.notModified;
          } else {
            response.write('second');
          }
        } else {
          response.statusCode = HttpStatus.created;
        }
        await response.close();
      });
      await fs.updateFile('/note', utf8.encode('first'), forceSync: true);
      Future<String> read() async =>
          utf8.decode((await fs.readAsset('/note') as RawFileSystemFile).data!);
      expect(await read(), 'first');
      tag = '"two"';
      expect(await read(), 'second');
      expect(await read(), 'second');
      expect(tags, ['"one"', '"one"', '"two"']);
      fs.setOnlineStatus(false);
      expect(await read(), 'second');
      await fs.updateFile('/note', utf8.encode('pending'));
      expect(await read(), 'pending');
    },
  );

  test('two parallel opens never return the stale cached bytes', () async {
    final fs = createFileSystem();
    addTearDown(fs.client.close);
    final started = [Completer<void>(), Completer<void>()];
    final release = [Completer<void>(), Completer<void>()];
    var count = 0;
    server.listen((request) async {
      final index = count++;
      started[index].complete();
      await release[index].future;
      request.response.write('remote');
      await request.response.close();
    });
    await fs.cacheContent('/note', utf8.encode('old'));
    final first = fs.readAsset('/note');
    await started.first.future;
    final second = fs.readAsset('/note');
    await started.last.future;
    release.first.complete();
    expect((await first as RawFileSystemFile).data, utf8.encode('remote'));
    release.last.complete();
    expect((await second as RawFileSystemFile).data, utf8.encode('remote'));
  });

  test(
    'a listing rejects stale bytes with equal timestamps and a different ETag',
    () async {
      final fs = createFileSystem();
      addTearDown(fs.client.close);
      final date = DateTime.utc(2025);
      server.listen((request) async {
        await request.drain<void>();
        final response = request.response;
        if (request.method == 'PUT') {
          response.headers.set(HttpHeaders.etagHeader, '"one"');
        } else {
          response.statusCode = HttpStatus.multiStatus;
          response.write(
            '<d:multistatus xmlns:d="DAV:"><d:response><d:href>/folder/</d:href>'
            '<d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:response>'
            '<d:response><d:href>/folder/note</d:href><d:prop><d:getetag>"two"</d:getetag>'
            '<d:getcontentlength>3</d:getcontentlength><d:getlastmodified>${HttpDate.format(date)}</d:getlastmodified>'
            '</d:prop></d:response></d:multistatus>',
          );
        }
        await response.close();
      });
      await fs.updateFile('/folder/note', utf8.encode('old'), forceSync: true);
      await File(
        await fs.getAbsolutePath('/folder/note'),
      ).setLastModified(date);
      final folder = await fs.readAsset('/folder') as RawFileSystemDirectory;
      final note = folder.assets.single as RawFileSystemFile;
      expect(note.data, isNull);
      expect(note.cached, isFalse);
    },
  );

  for (final status in [401, 423]) {
    test(
      'full sync retries a rejected PUT ($status) with the latest edit',
      () async {
        final fs = createFileSystem();
        addTearDown(fs.client.close);
        var reject = true;
        final received = <String>[];
        server.listen((request) async {
          received.add(await utf8.decoder.bind(request).join());
          request.response.statusCode = reject ? status : HttpStatus.noContent;
          await request.response.close();
        });
        final failed = fs.syncEvents.firstWhere(
          (e) => e.type == SyncEventType.fileFailed,
        );
        await fs.updateFile('/note', utf8.encode('first'));
        await failed;
        final op = (await fs.operationsStream.first).single;
        expect(op.retryable, status == 423);
        reject = false;
        await fs.updateFile('/note', utf8.encode('latest'));
        expect((await fs.fullSync()).isFullySuccessful, isTrue);
        expect(received, ['first', 'latest']);
        expect(await fs.operationsStream.first, isEmpty);
      },
    );
  }

  for (final (move, foreign) in [
    (false, null),
    (true, null),
    (true, '/old'),
    (true, '/new'),
  ]) {
    test(
      'lost ${move ? "MOVE" : "create PUT"} response with ${foreign == null ? "matching content" : "foreign content at $foreign"}',
      () async {
        final fs = createFileSystem()..setOnlineStatus(false);
        addTearDown(fs.client.close);
        var lost = false;
        server.listen((request) async {
          await request.drain<void>();
          final method = request.method;
          final path = request.uri.path;
          methods.add('$method $path');
          final response = request.response;
          if (!lost) {
            lost = true;
            final socket = await response.detachSocket(writeHeaders: false);
            socket.destroy();
            return;
          }
          if (method == 'MOVE' || (path == '/old' && foreign != '/old')) {
            response.statusCode = HttpStatus.notFound;
          } else if (method == 'PUT') {
            response.statusCode = HttpStatus.preconditionFailed;
          } else if (method == 'PROPFIND') {
            response.statusCode = HttpStatus.multiStatus;
            response.write(
              '<d:multistatus xmlns:d="DAV:"><d:response><d:href>$path</d:href>'
              '<d:prop><d:resourcetype>${move && !path.endsWith("/child") ? "<d:collection/>" : ""}</d:resourcetype>'
              '</d:prop></d:response></d:multistatus>',
            );
          } else {
            response.write(foreign == null ? 'same' : 'different');
          }
          await response.close();
        });
        if (move) {
          await fs.cacheContent('/old/child', utf8.encode('same'));
          await fs.moveAsset('/old', '/new');
        } else {
          await fs.createFile('/new', utf8.encode('same'));
        }
        final failed = fs.syncEvents.firstWhere(
          (e) => e.type == SyncEventType.fileFailed,
        );
        fs.setOnlineStatus(true);
        await failed;
        final journal = jsonDecode(
          await File('${tempDir.path}/cache.sync.json').readAsString(),
        );
        final persisted = SyncOperation.fromJson(journal['operations'].single);
        expect(persisted.uncertain, isTrue);
        if (foreign != null) {
          fs.pauseSync();
          await fs.updateFile('/new/child', utf8.encode('must not overwrite'));
          fs.resumeSync();
          expect((await fs.fullSync()).isFullySuccessful, isFalse);
          expect(await fs.operationsStream.first, hasLength(2));
          expect(methods.where((method) => method.startsWith('MOVE')), [
            'MOVE /old',
          ]);
          expect(methods.any((method) => method.startsWith('PUT')), isFalse);
          return;
        }
        expect((await fs.fullSync()).isFullySuccessful, isTrue);
        expect(await fs.operationsStream.first, isEmpty);
        expect(fs.pendingConflicts, isEmpty);
        expect(
          methods,
          move
              ? [
                  'MOVE /old',
                  'PROPFIND /old',
                  'PROPFIND /new',
                  'PROPFIND /new/child',
                  'GET /new/child',
                ]
              : ['PUT /new', 'PUT /new', 'PROPFIND /new', 'GET /new'],
        );
      },
    );
  }

  Matcher writeError(int status, {bool retry = false}) => throwsA(
    isA<NetworkException>()
        .having((e) => e.statusCode, 'status', status)
        .having((e) => e.isRecoverable, 'retryable', retry),
  );

  test(
    'new PUT and MOVE retain collision protection after creating a parent',
    () async {
      final fs = createFileSystem(paths: const {'': 'docs'});
      final conditions = <String?>[];
      final targets = <String>[];
      final handling = server.forEach((request) async {
        final method = request.method;
        methods.add('$method ${request.uri.path}');
        await request.drain<void>();
        if (method == 'MKCOL') {
          request.response.statusCode = HttpStatus.created;
        } else {
          if (method == 'MOVE') {
            targets.add(Uri.parse(request.headers.value('Destination')!).path);
            conditions.add(request.headers.value('Overwrite'));
          } else {
            conditions.add(
              request.headers.value(HttpHeaders.ifNoneMatchHeader),
            );
          }
          request.response.statusCode = switch (conditions.length) {
            1 || 3 => HttpStatus.conflict,
            2 || 4 => HttpStatus.preconditionFailed,
            _ => HttpStatus.noContent,
          };
        }
        await request.response.close();
      });

      final bytes = Uint8List.fromList([1, 2]);
      await expectLater(fs.uploadNewFile('/a/note', bytes), writeError(412));
      await expectLater(fs.moveRemoteAsset('/old', '/b/note'), writeError(412));
      await fs.uploadFile('/old', bytes);
      await server.close();
      await handling;
      expect(conditions, ['*', '*', 'F', 'F', null]);
      expect(targets, ['/docs/b/note', '/docs/b/note']);
      expect(methods, [
        'PUT /docs/a/note',
        'MKCOL /docs/a',
        'PUT /docs/a/note',
        'MOVE /docs/old',
        'MKCOL /docs/b',
        'MOVE /docs/old',
        'PUT /docs/old',
      ]);
    },
  );

  test(
    'PUT 404 repairs nested missing parents and preserves the request',
    () async {
      const root = '/Butterfly/DocumentStates';
      final puts = <(String?, String)>[];
      final handling = server.forEach((request) async {
        methods.add('${request.method} ${request.uri.path}');
        if (request.method == 'PUT') {
          puts.add((
            request.headers.value(HttpHeaders.ifNoneMatchHeader),
            await utf8.decoder.bind(request).join(),
          ));
        }
        request.response.statusCode = methods.length <= 4
            ? HttpStatus.notFound
            : HttpStatus.created;
        await request.response.close();
      });
      final fs = createFileSystem(
        paths: const {'': 'Butterfly', 'documentstates': 'DocumentStates'},
        variant: 'documentstates',
      );
      await fs.uploadNewFile('/path/note', utf8.encode('data'));
      await server.close();
      await handling;
      expect(puts, [('*', 'data'), ('*', 'data')]);
      expect(methods, [
        'PUT $root/path/note',
        'PROPFIND $root/path',
        'MKCOL $root/path',
        'PROPFIND $root',
        'MKCOL $root',
        'MKCOL $root/path',
        'PUT $root/path/note',
      ]);
    },
  );

  test(
    '404 with an existing parent or missing MOVE source stays an error',
    () async {
      final handling = server.forEach((request) async {
        methods.add('${request.method} ${request.uri.path}');
        await request.drain<void>();
        if (request.method == 'PROPFIND') {
          request.response
            ..statusCode = HttpStatus.multiStatus
            ..write("""<d:multistatus xmlns:d="DAV:"><d:response>
<d:href>/docs/</d:href><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
</d:response></d:multistatus>""");
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      final fs = createFileSystem();
      await expectLater(
        fs.uploadFile('/docs/new', Uint8List(1)),
        writeError(404),
      );
      await expectLater(
        fs.moveRemoteAsset('/old', '/docs/new'),
        writeError(404),
      );
      await server.close();
      await handling;
      expect(methods, ['PUT /docs/new', 'PROPFIND /docs', 'MOVE /old']);
    },
  );

  test('PUT 404 stops after one retry and propagates probe failures', () async {
    final handling = server.forEach((request) async {
      methods.add(request.method);
      await request.drain<void>();
      request.response.statusCode = switch (methods.length) {
        3 => HttpStatus.created,
        6 => HttpStatus.serviceUnavailable,
        _ => HttpStatus.notFound,
      };
      await request.response.close();
    });
    final fs = createFileSystem();
    await expectLater(fs.uploadFile('/a/note', Uint8List(1)), writeError(404));
    await expectLater(
      fs.uploadFile('/b/note', Uint8List(1)),
      writeError(503, retry: true),
    );
    await server.close();
    await handling;
    expect(methods, ['PUT', 'PROPFIND', 'MKCOL', 'PUT', 'PUT', 'PROPFIND']);
  });

  test('MKCOL accepts 405 only for an existing collection', () async {
    final handling = server.forEach((request) async {
      methods.add(request.method);
      if (request.method == 'MKCOL') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
      } else {
        final path = request.uri.path;
        final type = path == '/folder' ? '<d:collection/>' : '';
        request.response
          ..statusCode = HttpStatus.multiStatus
          ..write("""<d:multistatus xmlns:d="DAV:"><d:response>
<d:href>$path</d:href><d:propstat><d:prop>
<d:resourcetype>$type</d:resourcetype>
</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
</d:response></d:multistatus>""");
      }
      await request.response.close();
    });

    final fs = createFileSystem();
    await fs.createRemoteDirectory('/folder');
    await expectLater(
      fs.createRemoteDirectory('/file'),
      throwsA(isA<FileSystemException>()),
    );
    await server.close();
    await handling;
    expect(methods, ['MKCOL', 'PROPFIND', 'MKCOL', 'PROPFIND']);
  });

  test(
    'persistent MKCOL conflict is returned after one parent repair',
    () async {
      final handling = server.forEach((request) async {
        methods.add(request.uri.path);
        request.response.statusCode = methods.length > 3
            ? HttpStatus.badRequest
            : request.uri.path == '/parent'
            ? HttpStatus.created
            : HttpStatus.conflict;
        await request.response.close();
      });
      await expectLater(
        createFileSystem().createRemoteDirectory('/parent/sub'),
        writeError(409),
      );
      await server.close();
      await handling;
      expect(methods, ['/parent/sub', '/parent', '/parent/sub']);
    },
  );

  for (final status in [429, 503]) {
    test('WebDAV writes report HTTP $status as retryable', () async {
      final handling = server.forEach((request) async {
        await request.drain<void>();
        request.response.statusCode = status;
        await request.response.close();
      });
      final fs = createFileSystem();
      final failure = writeError(status, retry: true);
      await expectLater(fs.createRemoteDirectory('new'), failure);
      await expectLater(fs.moveRemoteAsset('old', 'new'), failure);
      await expectLater(fs.deleteRemoteAsset('old'), failure);
      await expectLater(fs.uploadNewFile('new', Uint8List(1)), failure);
      await server.close();
      await handling;
    });
  }

  test(
    'reads leave absent children and the connection URL root alone',
    () async {
      final handling = server.forEach((request) async {
        methods.add(request.method);
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      final fs = createFileSystem();
      expect(await fs.getRemoteFileModified('/missing'), isNull);
      expect(await fs.fetchRemoteAsset('/'), isNull);
      expect(await fs.getRemoteFileModified('/'), isNull);
      await server.close();
      await handling;
      expect(methods, ['PROPFIND', 'PROPFIND', 'PROPFIND']);
    },
  );

  for (final depth in [0, 1]) {
    test(
      'depth $depth creates a missing configured root and its parents',
      () async {
        final paths = <String>[];
        final depths = <String?>[];
        var parentExists = false;
        var directoryExists = false;
        final handling = server.forEach((request) async {
          methods.add(request.method);
          paths.add(request.uri.path);
          switch (request.method) {
            case 'PROPFIND':
              depths.add(request.headers.value('Depth'));
              if (!directoryExists) {
                request.response.statusCode = HttpStatus.notFound;
              } else {
                request.response
                  ..statusCode = HttpStatus.multiStatus
                  ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>${request.uri.path}</d:href>
    <d:propstat>
      <d:prop>
        <d:resourcetype><d:collection/></d:resourcetype>
        <d:getlastmodified>Wed, 01 Jan 2025 00:00:00 GMT</d:getlastmodified>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''');
              }
            case 'MKCOL':
              switch (request.uri.path) {
                case '/Butterfly/Documents':
                  if (parentExists) {
                    directoryExists = true;
                    request.response.statusCode = HttpStatus.created;
                  } else {
                    request.response.statusCode = HttpStatus.conflict;
                  }
                case '/Butterfly':
                  parentExists = true;
                  request.response.statusCode = HttpStatus.created;
                default:
                  request.response.statusCode = HttpStatus.notFound;
              }
          }
          await request.response.close();
        });

        final fs = createFileSystem(
          paths: const {'': 'Butterfly', 'documents': 'Documents'},
          variant: 'documents',
        );
        if (depth == 0) {
          expect(await fs.getRemoteFileModified('/'), DateTime.utc(2025));
        } else {
          expect(
            await fs.fetchRemoteAsset('', readData: false),
            isA<RawFileSystemDirectory>(),
          );
        }
        expect(depths, ['$depth', '$depth']);
        expect(methods, ['PROPFIND', 'MKCOL', 'MKCOL', 'MKCOL', 'PROPFIND']);
        expect(paths.map((path) => path.replaceFirst(RegExp(r'/$'), '')), [
          '/Butterfly/Documents',
          '/Butterfly/Documents',
          '/Butterfly',
          '/Butterfly/Documents',
          '/Butterfly/Documents',
        ]);
        await server.close();
        await handling;
      },
    );
  }

  test(
    'uses PROPFIND to distinguish uncached directories from files',
    () async {
      final handling = server.forEach((request) async {
        methods.add(request.method);
        request.response
          ..statusCode = HttpStatus.multiStatus
          ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/folder/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/folder/note.bfly</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>3</d:getcontentlength></d:prop></d:propstat>
  </d:response>
</d:multistatus>''');
        await request.response.close();
      });

      final asset = await createFileSystem().fetchRemoteAsset('folder');

      expect(asset, isA<RawFileSystemDirectory>());
      expect((asset as RawFileSystemDirectory).assets, hasLength(1));
      expect(asset.assets.single, isA<RawFileSystemFile>());
      expect(asset.assets.single.path, '/folder/note.bfly');
      expect(methods, ['PROPFIND']);
      await server.close();
      await handling;
    },
  );

  test('returns null for malformed SabreDAV not-found multistatus', () async {
    final handling = server.forEach((request) async {
      methods.add(request.method);
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write(r'''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:"<?xml version="1.0" encoding="utf-8"?>
<d:error xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns">
  <s:exception>Sabre\DAV\Exception\NotFound</s:exception>
</d:error>''');
      await request.response.close();
    });

    final asset = await createFileSystem().fetchRemoteAsset(
      'missing.bfly',
      readData: false,
    );

    expect(asset, isNull);
    expect(methods, ['PROPFIND']);
    await server.close();
    await handling;
  });

  test('hasAsset rejects malformed SabreDAV not-found multistatus', () async {
    final handling = server.forEach((request) async {
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write(r'''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:"
<?xml version="1.0" encoding="utf-8"?>
<d:error xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns">
  <s:exception>Sabre\DAV\Exception\NotFound</s:exception>
  <s:message>File could not be located</s:message>
</d:error>''');
      await request.response.close();
    });

    expect(await createFileSystem().hasAsset('missing.bfly'), isFalse);
    await server.close();
    await handling;
  });

  test('hasAsset reads response-level status from multistatus', () async {
    String? authorization;
    final handling = server.forEach((request) async {
      authorization = request.headers.value(HttpHeaders.authorizationHeader);
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/missing.bfly</d:href>
    <d:status>HTTP/1.1 404 Not Found</d:status>
  </d:response>
</d:multistatus>''');
      await request.response.close();
    });

    expect(await createFileSystem().hasAsset('missing.bfly'), isFalse);
    expect(authorization, isNull);
    await server.close();
    await handling;
  });

  test('hasAsset accepts a successful propstat', () async {
    String? authorization;
    final handling = server.forEach((request) async {
      authorization = request.headers.value(HttpHeaders.authorizationHeader);
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/existing.bfly</d:href>
    <d:propstat>
      <d:prop><d:resourcetype/></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''');
      await request.response.close();
    });

    expect(
      await createFileSystem(password: 'secret').hasAsset('existing.bfly'),
      isTrue,
    );
    expect(authorization, 'Basic ${base64Encode(utf8.encode('test:secret'))}');
    await server.close();
    await handling;
  });

  test('hasAsset accepts success when another property is missing', () async {
    final handling = server.forEach((request) async {
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/existing.bfly</d:href>
    <d:propstat>
      <d:prop><d:resourcetype/></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
    <d:propstat>
      <d:prop><d:displayname/></d:prop>
      <d:status>HTTP/1.1 404 Not Found</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''');
      await request.response.close();
    });

    expect(await createFileSystem().hasAsset('existing.bfly'), isTrue);
    await server.close();
    await handling;
  });

  test(
    'hasAsset does not confuse a missing property with a missing file',
    () async {
      final handling = server.forEach((request) async {
        request.response
          ..statusCode = HttpStatus.multiStatus
          ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/existing.bfly</d:href>
    <d:propstat>
      <d:prop><d:displayname/></d:prop>
      <d:status>HTTP/1.1 404 Not Found</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''');
        await request.response.close();
      });

      expect(await createFileSystem().hasAsset('existing.bfly'), isTrue);
      await server.close();
      await handling;
    },
  );

  test('hasAsset surfaces malformed non-not-found DAV errors', () async {
    final handling = server.forEach((request) async {
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write(r'''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:"
<?xml version="1.0" encoding="utf-8"?>
<d:error xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns">
  <s:exception>Sabre\DAV\Exception\Forbidden</s:exception>
</d:error>''');
      await request.response.close();
    });

    await expectLater(
      createFileSystem().hasAsset('forbidden.bfly'),
      throwsA(isA<FileSystemException>()),
    );
    await server.close();
    await handling;
  });

  test('directory listings ignore failed child propstats', () async {
    final handling = server.forEach((request) async {
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/folder/</d:href>
    <d:propstat>
      <d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
  <d:response>
    <d:href>/folder/missing.bfly</d:href>
    <d:status>HTTP/1.1 404 Not Found</d:status>
  </d:response>
</d:multistatus>''');
      await request.response.close();
    });

    final asset = await createFileSystem().fetchRemoteAsset(
      'folder',
      readData: false,
    );

    expect(asset, isA<RawFileSystemDirectory>());
    expect((asset as RawFileSystemDirectory).assets, isEmpty);
    await server.close();
    await handling;
  });

  test(
    'directory lookup uses depth one and excludes sibling prefixes',
    () async {
      String? depth;
      final handling = server.forEach((request) async {
        depth = request.headers.value('Depth');
        request.response
          ..statusCode = HttpStatus.multiStatus
          ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/folder/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/folder/note.bfly</d:href>
    <d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/folder-other/wrong.bfly</d:href>
    <d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/folder/nested/wrong.bfly</d:href>
    <d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>''');
        await request.response.close();
      });

      final asset = await createFileSystem().fetchRemoteAsset(
        'folder',
        readData: false,
      );

      expect(depth, '1');
      expect(asset, isA<RawFileSystemDirectory>());
      expect((asset as RawFileSystemDirectory).assets, hasLength(1));
      expect(asset.assets.single.path, '/folder/note.bfly');
      await server.close();
      await handling;
    },
  );

  test('Nextcloud hrefs match once-encoded path segments', () async {
    const names = {
      "a'b": 'a%27b',
      'R&D': 'R%26D',
      'a+b': 'a%2bb',
      'a,b': 'a%2Cb',
      'a=b': 'a%3db',
      'R%26D': 'R%2526D',
    };
    server.listen((request) async {
      final name = request.uri.pathSegments.last;
      if (request.method == 'PROPFIND') {
        request.response
          ..statusCode = HttpStatus.multiStatus
          ..write(
            '<d:multistatus xmlns:d="DAV:"><d:response>'
            '<d:href>https://cloud.example/N%2b/${names[name]}</d:href>'
            '<d:prop><d:resourcetype/></d:prop></d:response></d:multistatus>',
          );
      } else {
        request.response.write(name);
      }
      await request.response.close();
    });
    final fs = createFileSystem();
    addTearDown(() => fs.client.close(force: true));
    for (final name in names.keys) {
      final path = '/N+/$name';
      expect(await fs.hasAsset(path), isTrue, reason: path);
      await fs.pullFromRemote(path);
      expect(await File(await fs.getAbsolutePath(path)).readAsString(), name);
    }
  });

  test('metadata can be split across successful propstats', () async {
    final handling = server.forEach((request) async {
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/split.bfly</d:href>
    <d:propstat>
      <d:prop><d:resourcetype/></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
    <d:propstat>
      <d:prop>
        <d:getcontentlength>42</d:getcontentlength>
        <d:getlastmodified>2026-08-11T12:00:00Z</d:getlastmodified>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''');
      await request.response.close();
    });

    final asset = await createFileSystem().fetchRemoteAsset(
      'split.bfly',
      readData: false,
    );

    expect(asset, isA<RawFileSystemFile>());
    expect((asset as RawFileSystemFile).size, 42);
    expect(asset.lastModified, DateTime.utc(2026, 8, 11, 12));
    await server.close();
    await handling;
  });

  test('conditional GET does not hide authentication errors', () async {
    final handling = server.forEach((request) async {
      methods.add(request.method);
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });

    await expectLater(
      createFileSystem().fetchRemoteAsset(
        'private.bfly',
        currentLastModified: DateTime.now(),
        currentSize: 10,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(methods, ['GET']);
    await server.close();
    await handling;
  });

  test('metadata lookup rejects non-not-found multistatus errors', () async {
    String? depth;
    final handling = server.forEach((request) async {
      depth = request.headers.value('Depth');
      request.response
        ..statusCode = HttpStatus.multiStatus
        ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/forbidden.bfly</d:href>
    <d:status>HTTP/1.1 403 Forbidden</d:status>
  </d:response>
</d:multistatus>''');
      await request.response.close();
    });

    await expectLater(
      createFileSystem().getRemoteFileModified('forbidden.bfly'),
      throwsA(isA<FileSystemException>()),
    );
    expect(depth, '0');
    await server.close();
    await handling;
  });
}
