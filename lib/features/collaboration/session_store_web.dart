import 'package:web/web.dart' as web;

/// The tab can survive a reload. Never fall back to persistent localStorage.
class SessionBackend {
  const SessionBackend();

  String _key(String scope) => 'pappus.rooms.v1.$scope';

  Future<String?> read(String scope) async =>
      web.window.sessionStorage.getItem(_key(scope));

  Future<void> write(String scope, String? value) async {
    final storage = web.window.sessionStorage;
    if (value == null) {
      storage.removeItem(_key(scope));
    } else {
      storage.setItem(_key(scope), value);
    }
  }
}
