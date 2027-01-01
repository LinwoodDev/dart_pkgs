import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:lw_file_system/lw_file_system.dart';

class SecureStoragePasswordStorage implements PasswordStorage {
  final FlutterSecureStorage secureStorage;
  final String namespace;
  final IOSOptions? iOptions;
  final AndroidOptions? aOptions;
  final LinuxOptions? lOptions;
  final WebOptions? webOptions;
  final MacOsOptions? mOptions;
  final WindowsOptions? wOptions;

  SecureStoragePasswordStorage({
    this.secureStorage = const FlutterSecureStorage(),
    this.namespace = 'remote',
    this.iOptions,
    this.aOptions,
    this.lOptions,
    this.webOptions,
    this.mOptions,
    this.wOptions,
  });

  String _key(RemoteStorage storage) =>
      '$namespace v2 ${storage.connectionKey}';

  /// Only migrate credentials for connections already saved before upgrade.
  /// Never fall back to a name-only credential during a request.
  Future<void> migrate(RemoteStorage storage) async {
    final oldKey = '$namespace ${storage.encodeIdentifier()}';
    final old = await _read(oldKey);
    if (old == null) return;
    if (await read(storage) == null) await write(storage, old);
    await _delete(oldKey);
  }

  @override
  Future<String?> read(RemoteStorage storage) => _read(_key(storage));

  Future<String?> _read(String key) {
    return secureStorage.read(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }

  @override
  Future<void> write(RemoteStorage storage, String password) {
    return secureStorage.write(
      key: _key(storage),
      value: password,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }

  Future<void> delete(RemoteStorage storage) => _delete(_key(storage));

  Future<void> _delete(String key) => secureStorage.delete(
    key: key,
    iOptions: iOptions,
    aOptions: aOptions,
    lOptions: lOptions,
    webOptions: webOptions,
    mOptions: mOptions,
    wOptions: wOptions,
  );
}
