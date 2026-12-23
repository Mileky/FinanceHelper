import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class TokenStore {
  Future<String?> read();
  Future<void> save(String? value);
}

class MemoryStore implements TokenStore {
  String? _token;

  @override
  Future<String?> read() async => _token;
  @override
  Future<void> save(String? value) async => _token = value;
}

class DeviceStore implements TokenStore {
  DeviceStore(Uri server) : _key = 'finance.refresh.${server.origin}';

  final String _key;
  final _storage = const FlutterSecureStorage();

  @override
  Future<String?> read() => _storage.read(key: _key);
  @override
  Future<void> save(String? value) => value == null
      ? _storage.delete(key: _key)
      : _storage.write(key: _key, value: value);
}
