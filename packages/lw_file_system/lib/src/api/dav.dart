// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:lw_file_system/lw_file_system.dart' hide FileSystemEntity;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

final _davStatusPattern = RegExp(r'HTTP/\S+\s+(\d{3})', caseSensitive: false);
final _davErrorElementPattern = RegExp(
  r'<(?:[A-Za-z_][\w.-]*:)?(?:error|exception)\b',
  caseSensitive: false,
);
const _successfulMoveStatuses = {HttpStatus.created, HttpStatus.noContent};
const _successfulUploadStatuses = {
  HttpStatus.ok,
  HttpStatus.created,
  HttpStatus.noContent,
};

bool _isSuccessfulStatus(int status) => status >= 200 && status < 300;

DateTime? _parseDavDate(String? value) {
  if (value == null) return null;
  try {
    return HttpDate.parse(value);
  } on HttpException {
    return DateTime.tryParse(value);
  }
}

Future<void> _checkDavWrite(
  HttpClientResponse response,
  String method,
  String path,
  Set<int> accepted,
) async {
  await response.drain<void>();
  if (!accepted.contains(response.statusCode)) {
    throw _davWriteException(response, method, path);
  }
}

NetworkException _davWriteException(
  HttpClientResponse response,
  String method,
  String path,
) {
  final status = response.statusCode;
  return NetworkException(
    '$method $path failed: $status ${response.reasonPhrase}',
    type: switch (status) {
      HttpStatus.unauthorized ||
      HttpStatus.forbidden => NetworkErrorType.authentication,
      >= 500 && < 600 => NetworkErrorType.server,
      _ => NetworkErrorType.client,
    },
    statusCode: status,
  );
}

FileSystemException _davRequestException(
  String operation,
  String path,
  HttpClientResponse response,
) => FileSystemException(
  operation,
  path,
  OSError('${response.statusCode} ${response.reasonPhrase}'),
);

Future<Never> _throwDavRequestException(
  String operation,
  String path,
  HttpClientResponse response,
) async {
  final exception = _davRequestException(operation, path, response);
  await response.drain<void>();
  throw exception;
}

bool _isNotFoundDavBody(String content) {
  final lower = content.toLowerCase();
  return lower.contains(r'exception\notfound') ||
      lower.contains('could not be located');
}

List<int> _readDavStatusCodes(XmlElement element) {
  final statusCodes = <int>[];
  for (final status in element.findElements('status', namespace: '*')) {
    for (final match in _davStatusPattern.allMatches(status.innerText)) {
      statusCodes.add(int.parse(match.group(1)!));
    }
  }
  return statusCodes;
}

// Servers may escape more characters than Dart does in request paths.
// Normalize each segment separately so encoded separators stay encoded.
String? _davHrefPath(String href) {
  final path = Uri.tryParse(href)?.path;
  if (path == null || !path.contains('%')) return path;
  try {
    return Uri(pathSegments: path.split('/').map(Uri.decodeComponent)).path;
  } on FormatException {
    return null;
  }
}

class _DavResponse {
  final String? path;
  final List<XmlElement> successfulProps;
  final bool isSuccessful;
  final bool isNotFound;
  final bool hasError;

  const _DavResponse({
    required this.path,
    required this.successfulProps,
    required this.isSuccessful,
    required this.isNotFound,
    required this.hasError,
  });

  factory _DavResponse.fromXml(XmlElement response) {
    final successfulProps = <XmlElement>[];
    var hasPropstat = false;
    for (final propstat in response.findElements('propstat', namespace: '*')) {
      hasPropstat = true;
      final statusCodes = _readDavStatusCodes(propstat);
      if (statusCodes.isEmpty || statusCodes.any(_isSuccessfulStatus)) {
        successfulProps.addAll(propstat.findElements('prop', namespace: '*'));
      }
    }
    if (!hasPropstat) {
      // Tolerate older servers that put DAV:prop directly in DAV:response.
      successfulProps.addAll(response.findElements('prop', namespace: '*'));
    }

    final href = response
        .findElements('href', namespace: '*')
        .firstOrNull
        ?.innerText;
    final statusCodes = _readDavStatusCodes(response);
    final hasSuccessfulStatus = statusCodes.any(_isSuccessfulStatus);
    final hasResponseStatus = statusCodes.isNotEmpty;
    return _DavResponse(
      path: href == null ? null : _davHrefPath(href),
      successfulProps: successfulProps,
      isSuccessful: hasResponseStatus
          ? hasSuccessfulStatus
          : successfulProps.isNotEmpty,
      isNotFound:
          statusCodes.contains(HttpStatus.notFound) && !hasSuccessfulStatus,
      hasError: hasResponseStatus && !hasSuccessfulStatus,
    );
  }
}

XmlDocument? _parseDavMultiStatus(String content, String path) {
  try {
    final xml = XmlDocument.parse(content);
    final root = xml.rootElement;
    if (root.name.local == 'error') {
      if (_isNotFoundDavBody(content)) return null;
      throw FileSystemException('WebDAV returned an error response', path);
    }
    if (root.name.local != 'multistatus') {
      throw FileSystemException(
        'WebDAV response did not contain a multistatus document',
        path,
      );
    }
    final responses = root.findElements('response', namespace: '*');
    if (responses.isEmpty &&
        root.findElements('error', namespace: '*').isNotEmpty) {
      if (_isNotFoundDavBody(content)) return null;
      throw FileSystemException('WebDAV returned an error response', path);
    }
    return xml;
  } on FileSystemException {
    rethrow;
  } on XmlParserException catch (error) {
    if (_isNotFoundDavBody(content)) return null;
    if (_davErrorElementPattern.hasMatch(content)) {
      throw FileSystemException(
        'WebDAV returned a malformed error response',
        path,
        OSError(error.message),
      );
    }
    throw FileSystemException(
      'WebDAV returned malformed XML',
      path,
      OSError(error.message),
    );
  }
}

List<_DavResponse> _readDavResponses(XmlDocument xml) => [
  for (final response in xml.rootElement.findElements(
    'response',
    namespace: '*',
  ))
    _DavResponse.fromXml(response),
];

_DavResponse? _matchingDavResponse(
  Iterable<_DavResponse> responses,
  String fileName,
) {
  _DavResponse? fallback;
  for (final response in responses) {
    if (response.path != fileName && response.path != '$fileName/') continue;
    fallback ??= response;
    if (!response.hasError) return response;
  }
  return fallback;
}

bool _isDirectDavChild(String? path, String collectionPath) {
  if (path == null || !path.startsWith(collectionPath)) return false;
  var relativePath = path.substring(collectionPath.length);
  if (relativePath.endsWith('/')) {
    relativePath = relativePath.substring(0, relativePath.length - 1);
  }
  return relativePath.isNotEmpty && !relativePath.contains('/');
}

String? _strongEtag(String? value) {
  final tag = value?.trim();
  return tag != null && RegExp(r'^"[^"\r\n]*"$').hasMatch(tag) ? tag : null;
}

class _DavMetadata {
  final bool isCollection;
  final DateTime? lastModified;
  final String? etag;
  final DateTime? creationTime;
  final int? size;

  const _DavMetadata({
    required this.isCollection,
    this.lastModified,
    this.etag,
    this.creationTime,
    this.size,
  });

  static _DavMetadata fromProps(Iterable<XmlElement> props) {
    XmlElement? resourceType;
    String? lastModified;
    String? etag;
    String? creationDate;
    String? contentLength;

    for (final prop in props) {
      for (final property in prop.childElements) {
        switch (property.name.local) {
          case 'resourcetype':
            resourceType ??= property;
          case 'getetag':
            etag ??= _strongEtag(property.innerText);
          case 'getlastmodified':
            lastModified ??= property.innerText;
          case 'creationdate':
            creationDate ??= property.innerText;
          case 'getcontentlength':
            contentLength ??= property.innerText;
        }
      }
    }

    final isCollection =
        resourceType?.findElements('collection', namespace: '*').isNotEmpty ??
        false;

    return _DavMetadata(
      isCollection: isCollection,
      lastModified: _parseDavDate(lastModified),
      etag: etag,
      creationTime: creationDate != null
          ? DateTime.tryParse(creationDate)
          : null,
      size: contentLength != null ? int.tryParse(contentLength) : null,
    );
  }
}

bool _matchesDavMetadata(
  _DavMetadata metadata, {
  required int? size,
  required DateTime? lastModified,
}) =>
    metadata.size == size &&
    metadata.lastModified != null &&
    lastModified != null &&
    metadata.lastModified!.difference(lastModified).abs().inSeconds < 2;

class DavRemoteDirectoryFileSystem extends RemoteFileSystem {
  @override
  final DavRemoteStorage storage;

  DavRemoteDirectoryFileSystem({
    required super.config,
    required this.storage,
    super.createDefault,
  });
  static Future<bool> checkConnectivity({
    required DavRemoteStorage storage,
    required PasswordStorage? passwordStorage,
    String variant = '',
    String? certificateSha1,
  }) async {
    final client = HttpClient();
    try {
      client.badCertificateCallback =
          (X509Certificate cert, String host, int port) =>
              String.fromCharCodes(cert.sha1) ==
              (certificateSha1 ?? storage.certificateSha1);

      final url = storage.buildVariantUri(variant: variant);
      if (url == null) return false;

      final request = await client.openUrl('PROPFIND', url);
      request.headers.add('Depth', '0');
      final password = await passwordStorage?.read(storage);
      if (password != null) {
        request.headers.add(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('${storage.username}:$password'))}',
        );
      }

      final response = await request.close().timeout(
        RemoteFileSystem.defaultTimeout,
      );

      if (response.statusCode == HttpStatus.ok) {
        await response.drain<void>();
        return true;
      }
      if (response.statusCode != HttpStatus.multiStatus) {
        await response.drain<void>();
        return false;
      }
      final content = await utf8.decoder.bind(response).join();
      final xml = _parseDavMultiStatus(content, url.path);
      return xml != null &&
          _readDavResponses(xml).any((item) => item.isSuccessful);
    } on NetworkException {
      return false;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  String _normalizePath(String path) {
    path = normalizeRelativePath(path);
    return path == '.' ? '' : path;
  }

  String _fullPath(String path) => storage.buildVariantPath(
    variant: config.currentPathVariant,
    path: path.isEmpty ? const [] : path.split('/'),
  );

  // Some servers return 404 instead of 409 for a missing parent. A MOVE
  // can also fail because its source is missing, so leave that 404 intact.
  Future<HttpClientResponse> _writeWithParents(
    String method,
    String destination,
    Future<HttpClientResponse> Function(String method) send,
  ) async {
    final response = await send(method);
    final notFound =
        response.statusCode == HttpStatus.notFound && method != 'MOVE';
    if (!notFound && response.statusCode != HttpStatus.conflict) {
      return response;
    }
    final parent = p.url.dirname(destination);
    if (parent == '.' || parent == '/' || parent == destination) {
      return response;
    }
    await response.drain<void>();
    if (notFound && await _directoryExists(parent)) {
      throw _davWriteException(response, method, destination);
    }
    await _createRemoteDirectory(parent);
    return send(method);
  }

  @override
  Future<void> createRemoteDirectory(String path) =>
      _createRemoteDirectory(_fullPath(_normalizePath(path)));

  Future<void> _createRemoteDirectory(String path) async {
    final uri = storage.buildUri(path: path.split('/'));
    final response = await _writeWithParents(
      'MKCOL',
      path,
      (method) => createUriRequest(uri, method: method),
    );
    if (response.statusCode != HttpStatus.methodNotAllowed) {
      return _checkDavWrite(response, 'MKCOL', path, const {
        HttpStatus.created,
      });
    }
    // A mapped URI may also be a regular file. Only a collection makes this
    // request idempotent.
    await response.drain<void>();
    if (!await _directoryExists(path)) {
      throw FileSystemException(
        'Cannot confirm existing WebDAV directory',
        path,
      );
    }
  }

  Future<bool> _directoryExists(String path) async {
    final uri = storage.buildUri(path: path.split('/'));
    final existing = await createUriRequest(
      uri,
      method: 'PROPFIND',
      headers: const {'Depth': '0'},
    );
    if (existing.statusCode == HttpStatus.notFound) {
      await existing.drain<void>();
      return false;
    }
    if (existing.statusCode != HttpStatus.multiStatus) {
      await existing.drain<void>();
      throw _davWriteException(existing, 'PROPFIND', path);
    }
    final xml = _parseDavMultiStatus(await getBodyString(existing), path);
    if (xml == null) return false;
    final entry = _matchingDavResponse(_readDavResponses(xml), uri.path);
    if (entry?.isNotFound == true) return false;
    if (entry == null ||
        !entry.isSuccessful ||
        !_DavMetadata.fromProps(entry.successfulProps).isCollection) {
      throw FileSystemException(
        'Cannot confirm existing WebDAV directory',
        path,
      );
    }
    return true;
  }

  @override
  Future<void> moveRemoteAsset(String path, String newPath) async {
    path = _normalizePath(path);
    newPath = _normalizePath(newPath);
    if (path == newPath) return;

    final source = storage.buildUri(path: _fullPath(path).split('/'));
    final destination = _fullPath(newPath);
    final target = storage.buildUri(path: destination.split('/'));
    final response = await _writeWithParents(
      'MOVE',
      destination,
      (method) => createUriRequest(
        source,
        method: method,
        headers: {'Destination': target.toString(), 'Overwrite': 'F'},
      ),
    );
    await _checkDavWrite(response, 'MOVE', path, _successfulMoveStatuses);
  }

  @override
  Future<void> deleteRemoteAsset(String path) => _delete(path);

  @override
  Future<void> deleteVersion(String path, RemoteFileVersion expected) async {
    final headers = await _matchVersion(path, expected);
    if (headers != null) await _delete(path, headers);
  }

  Future<void> _delete(String path, [Map<String, String>? headers]) async {
    path = _normalizePath(path);
    final response = await createRequest(
      path.split('/'),
      method: 'DELETE',
      headers: headers,
    );
    if (response == null) {
      throw FileSystemException('Failed to delete asset: Request failed', path);
    }
    await _checkDavWrite(response, 'DELETE', path, {
      HttpStatus.noContent,
      HttpStatus.notFound,
      // The requested revision is gone. Never retry against its replacement.
      if (headers != null) HttpStatus.preconditionFailed,
    });
  }

  Future<Map<String, String>?> _matchVersion(
    String path,
    RemoteFileVersion expected,
  ) async {
    final tag = _strongEtag(expected.etag);
    if (tag != null) return {HttpHeaders.ifMatchHeader: tag};
    // A digest identifies the opened bytes even if a PUT returned no
    // validator. Bind the write to a fresh response for those same bytes.
    final current = await fetchRemoteAsset(path);
    if (current is! VersionedRemoteFile ||
        current.version.digest != expected.digest) {
      return null;
    }
    if (current.version.etag case final etag?) {
      return {HttpHeaders.ifMatchHeader: etag};
    }
    if (current.lastModified case final date?) {
      return {HttpHeaders.ifUnmodifiedSinceHeader: HttpDate.format(date)};
    }
    throw NetworkException(
      'No validator for $path',
      type: NetworkErrorType.client,
      statusCode: HttpStatus.preconditionFailed,
    );
  }

  @override
  Future<RawFileSystemEntity?> fetchRemoteAsset(
    String path, {
    bool readData = true,
    DateTime? currentLastModified,
    int? currentSize,
  }) async {
    path = _normalizePath(path);

    final knownTag = currentSize == null ? null : cachedEtag(path);
    if (readData && currentLastModified != null && currentSize != null) {
      final response = await createRequest(
        path.split('/'),
        method: 'GET',
        headers: {
          // A local write timestamp cannot validate server bytes.
          HttpHeaders.ifNoneMatchHeader: ?knownTag,
        },
        timeout: RemoteFileSystem.transferTimeout,
      );

      if (response != null) {
        switch (response.statusCode) {
          case HttpStatus.notModified:
            await response.drain<void>();
            throw NotModifiedException();
          case HttpStatus.notFound:
            await response.drain<void>();
            return null;
          case HttpStatus.ok:
            final fileContent = await getBodyBytes(response);
            final lastModified = _parseDavDate(
              response.headers.value('last-modified'),
            );
            final size = int.tryParse(
              response.headers.value('content-length') ?? '',
            );

            return VersionedRemoteFile(
              AssetLocation(remote: storage.identifier, path: path),
              etag: _strongEtag(response.headers.value(HttpHeaders.etagHeader)),
              data: fileContent,
              lastModified: lastModified,
              size: size,
            );
          case HttpStatus.methodNotAllowed || HttpStatus.notImplemented:
            await response.drain<void>();
            break;
          default:
            await _throwDavRequestException(
              'Failed to get asset',
              path,
              response,
            );
        }
      }
    }
    final properties = await _readProperties(path, depth: 1);
    if (properties == null) return null;
    final currentMeta = properties.metadata;
    if (!readData &&
        !currentMeta.isCollection &&
        knownTag == null &&
        _matchesDavMetadata(
          currentMeta,
          size: currentSize,
          lastModified: currentLastModified,
        )) {
      throw NotModifiedException();
    }

    if (currentMeta.isCollection) {
      final rootDirectory = storage.buildVariantUri(
        variant: config.currentPathVariant,
      );
      if (rootDirectory == null) return null;
      final fileName = properties.name;
      final collectionPath = fileName.endsWith('/') ? fileName : '$fileName/';
      final assets = await Future.wait(
        properties.responses
            .where(
              (item) =>
                  item.isSuccessful &&
                  _isDirectDavChild(item.path, collectionPath),
            )
            .map((item) async {
              if (item.successfulProps.isEmpty) return null;
              final meta = _DavMetadata.fromProps(item.successfulProps);

              final hrefPath = item.path;
              if (hrefPath == null ||
                  !hrefPath.startsWith(rootDirectory.path)) {
                return null;
              }
              var childPath = hrefPath.substring(rootDirectory.path.length);
              childPath = normalizePath(Uri.decodeComponent(childPath));

              if (meta.isCollection) {
                return RawFileSystemDirectory(
                  AssetLocation(remote: storage.identifier, path: childPath),
                  lastModified: meta.lastModified,
                  creationTime: meta.creationTime,
                  size: meta.size,
                );
              } else {
                final cached = await getCachedContent(
                  childPath,
                  readData: readData,
                );
                final isUpToDate =
                    cached is RawFileSystemFile &&
                    (cached.data != null || !readData) &&
                    (meta.etag != null
                        ? cachedEtag(childPath) == meta.etag
                        : !readData &&
                              _matchesDavMetadata(
                                meta,
                                size: cached.size,
                                lastModified: cached.lastModified,
                              ));
                return RawFileSystemFile(
                  AssetLocation(remote: storage.identifier, path: childPath),
                  data: isUpToDate && readData ? cached.data : null,
                  cached: isUpToDate,
                  lastModified: meta.lastModified,
                  creationTime: meta.creationTime,
                  size: meta.size,
                );
              }
            }),
      );
      return RawFileSystemDirectory(
        AssetLocation(remote: storage.identifier, path: path),
        assets: assets.nonNulls.toList(),
        lastModified: currentMeta.lastModified,
        creationTime: currentMeta.creationTime,
        size: currentMeta.size,
      );
    }
    if (!readData) {
      return RawFileSystemFile(
        AssetLocation(remote: storage.identifier, path: path),
        data: null,
        lastModified: currentMeta.lastModified,
        creationTime: currentMeta.creationTime,
        size: currentMeta.size,
      );
    }
    final response = await createRequest(
      path.split('/'),
      method: 'GET',
      timeout: RemoteFileSystem.transferTimeout,
    );
    if (response == null) {
      return null;
    }
    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      return null;
    }
    if (response.statusCode != HttpStatus.ok) {
      await _throwDavRequestException('Failed to get asset', path, response);
    }
    final fileContent = await getBodyBytes(response);
    return VersionedRemoteFile(
      AssetLocation(remote: storage.identifier, path: path),
      data: fileContent,
      etag: _strongEtag(response.headers.value(HttpHeaders.etagHeader)),
      lastModified:
          _parseDavDate(
            response.headers.value(HttpHeaders.lastModifiedHeader),
          ) ??
          currentMeta.lastModified,
      creationTime: currentMeta.creationTime,
      size: currentMeta.size,
    );
  }

  @override
  Future<DateTime?> getRemoteFileModified(String path) async =>
      (await getRemoteMetadata(path)).modified;

  @override
  Future<({bool isDirectory, DateTime? modified, String? etag})>
  getRemoteMetadata(String path) async {
    final properties = await _readProperties(_normalizePath(path), depth: 0);
    return (
      isDirectory: properties?.metadata.isCollection ?? false,
      modified: properties?.metadata.lastModified,
      etag: properties?.metadata.etag,
    );
  }

  Future<({_DavMetadata metadata, List<_DavResponse> responses, String name})?>
  _readProperties(String path, {required int depth}) async {
    final fullPath = _fullPath(path);
    final uri = storage.buildUri(path: fullPath.split('/'));
    Future<HttpClientResponse> request() =>
        createUriRequest(uri, method: 'PROPFIND', headers: {'Depth': '$depth'});

    var response = await request();
    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      // Only a configured storage root can be created by a read.
      if (path.isNotEmpty || _normalizePath(fullPath).isEmpty) return null;
      await _createRemoteDirectory(fullPath);
      response = await request();
    }
    if (response.statusCode != HttpStatus.multiStatus) {
      await _throwDavRequestException('Failed to read asset', path, response);
    }
    final content = await getBodyString(response);
    // Some SabreDAV servers start a 207 response before discovering an error,
    // then append a second XML document. The status alone is therefore not
    // enough to establish success.
    final xml = _parseDavMultiStatus(content, path);
    if (xml == null) return null;
    final davResponses = _readDavResponses(xml);
    final currentResponse = _matchingDavResponse(davResponses, uri.path);

    if (currentResponse == null) {
      throw FileSystemException(
        'WebDAV response did not contain the requested asset',
        path,
      );
    }

    if (currentResponse.isNotFound) return null;
    if (!currentResponse.isSuccessful) {
      throw FileSystemException('WebDAV returned an error response', path);
    }

    if (currentResponse.successfulProps.isEmpty) {
      throw FileSystemException(
        'WebDAV response did not contain successful properties',
        path,
      );
    }

    return (
      metadata: _DavMetadata.fromProps(currentResponse.successfulProps),
      responses: davResponses,
      name: uri.path,
    );
  }

  @override
  Future<bool> hasAsset(String path) async {
    path = _normalizePath(path);
    final local = await FileSystemEntity.type(await getAbsolutePath(path));
    if (local != FileSystemEntityType.notFound) return true;
    if (!isOnline) return false;

    HttpClientResponse? response;
    try {
      response = await createRequest(
        path.split('/'),
        method: 'PROPFIND',
        headers: {'Depth': '0'},
      );
    } on NetworkException catch (error) {
      // New files and moves still use a server-side no-overwrite condition.
      if (!error.isRecoverable) rethrow;
      return false;
    }
    if (response == null) {
      return false;
    }
    if (response.statusCode == HttpStatus.notFound ||
        response.statusCode == HttpStatus.tooManyRequests ||
        response.statusCode >= 500) {
      await response.drain<void>();
      return false;
    }
    if (response.statusCode == HttpStatus.ok) {
      await response.drain<void>();
      return true;
    }
    if (response.statusCode != HttpStatus.multiStatus) {
      await _throwDavRequestException('Failed to check asset', path, response);
    }
    final body = await getBodyString(response);
    final xml = _parseDavMultiStatus(body, path);
    if (xml == null) return false;
    final fileName = storage
        .buildVariantUri(
          path: path.split('/'),
          variant: config.currentPathVariant,
        )
        ?.path;
    if (fileName == null) return false;
    final current = _matchingDavResponse(_readDavResponses(xml), fileName);
    if (current == null || current.isNotFound) return false;
    if (current.hasError) {
      throw FileSystemException('WebDAV returned an error response', path);
    }
    // A matching response identifies the resource. Failed propstats only mean
    // individual requested properties are unavailable, not that the resource
    // itself is missing.
    return true;
  }

  @override
  Future<void> uploadFile(String path, Uint8List data) async {
    await uploadVersion(path, data);
  }

  @override
  Future<void> uploadNewFile(String path, Uint8List data) async {
    await uploadVersion(path, data, createOnly: true);
  }

  @override
  Future<RemoteFileVersion> uploadVersion(
    String path,
    Uint8List data, {
    bool createOnly = false,
    RemoteFileVersion? expected,
  }) async {
    final headers = <String, String>{};
    if (createOnly || (expected != null && expected.digest == null)) {
      headers[HttpHeaders.ifNoneMatchHeader] = '*';
    } else if (expected != null) {
      final match = await _matchVersion(path, expected);
      if (match == null) {
        throw NetworkException(
          'Server file changed: $path',
          type: NetworkErrorType.client,
          statusCode: HttpStatus.preconditionFailed,
        );
      }
      headers.addAll(match);
    }
    final destination = _fullPath(_normalizePath(path));
    final uri = storage.buildUri(path: destination.split('/'));
    final response = await _writeWithParents(
      'PUT',
      destination,
      (method) => createUriRequest(
        uri,
        method: method,
        headers: headers,
        bodyBytes: data,
        timeout: RemoteFileSystem.transferTimeout,
      ),
    );
    await _checkDavWrite(response, 'PUT', path, _successfulUploadStatuses);
    return RemoteFileVersion.fromBytes(
      data,
      etag: _strongEtag(response.headers.value(HttpHeaders.etagHeader)),
    );
  }

  @override
  Future<bool> isInitialized() async {
    try {
      final response = await createRequest([]);
      if (response == null) return false;
      final initialized = response.statusCode == HttpStatus.ok;
      await response.drain<void>();
      return initialized;
    } on NetworkException {
      return false;
    }
  }

  @override
  Future<void> runInitialize() async {
    await createDirectory('', forceSync: true);
    await createDefault(this);
  }
}
