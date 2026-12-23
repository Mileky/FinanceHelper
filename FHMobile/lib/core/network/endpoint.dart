import 'package:flutter/foundation.dart';

Uri apiOrigin() {
  const address = String.fromEnvironment('API_URL');
  if (address.isEmpty && kIsWeb) return checkedOrigin(Uri.base.origin);
  final host = defaultTargetPlatform == TargetPlatform.android
      ? '10.0.2.2'
      : '127.0.0.1';
  return checkedOrigin(address.isEmpty ? 'http://$host:8080' : address);
}

Uri checkedOrigin(String address) {
  final uri = Uri.parse(address);
  const local = {'127.0.0.1', 'localhost', '::1', '10.0.2.2'};
  if (uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      !(uri.scheme == 'https' ||
          (uri.scheme == 'http' && local.contains(uri.host)))) {
    throw const FormatException('Укажите HTTPS-адрес API или локальный сервер');
  }
  return uri;
}
