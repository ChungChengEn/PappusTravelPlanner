import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'session_store_io.dart'
    if (dart.library.js_interop) 'session_store_web.dart';

final sessionStoreProvider = Provider<SessionStore>((ref) => SessionStore());

/// Never pass platform errors or JSON excerpts containing tokens to the UI.
class SessionStoreException implements Exception {
  const SessionStoreException();
}

/// One snapshot per database. The caller keeps its live shortcuts in memory
/// even when the device keyring or browser storage is unavailable.
class SessionStore {
  SessionStore({SessionBackend backend = const SessionBackend()})
    : _backend = backend;

  final SessionBackend _backend;
  final _unreadable = <String>{};
  Future<void> _pending = Future.value();

  // A late save must not resurrect a forgotten identity. Keep the queue
  // usable after a failure, but deliver the failure to the original caller.
  Future<T> _serial<T>(Future<T> Function() operation) {
    final result = _pending.then((_) async {
      try {
        return await operation();
      } catch (_) {
        throw const SessionStoreException();
      }
    });
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<List<Map<String, dynamic>>> read(String scope) => _serial(() async {
    _unreadable.add(scope);
    final value = await _backend.read(scope);
    final rooms = value == null
        ? <Map<String, dynamic>>[]
        : List<Map<String, dynamic>>.from(jsonDecode(value) as List);
    _unreadable.remove(scope);
    return rooms;
  });

  Future<void> write(String scope, List<Map<String, dynamic>> rooms) async {
    // Capture a copy before any pending writes finish or the UI changes it.
    final String? value;
    try {
      value = rooms.isEmpty ? null : jsonEncode(rooms);
    } catch (_) {
      throw const SessionStoreException();
    }
    await _serial(() async {
      if (value != null && _unreadable.contains(scope)) {
        throw const SessionStoreException();
      }
      await _backend.write(scope, value);
      _unreadable.remove(scope);
    });
  }
}
