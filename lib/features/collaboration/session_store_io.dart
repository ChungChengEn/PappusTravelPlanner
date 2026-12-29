import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A plan with 1,000 mapped stops can far exceed a keyring item's capacity.
/// Keep just the per-database key there, outside the portable trip database.
class SessionBackend {
  const SessionBackend({this.directory = getApplicationSupportDirectory});

  final Future<Directory> Function() directory;

  static const _keys = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    // No sharing with other apps or provisioning profile required on macOS.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  static final _cipher = AesGcm.with256bits();

  Future<(File, String)> _location(String scope) async {
    final dir = await directory();
    // Include the app directory to isolate side-by-side desktop builds even
    // if both were explicitly pointed at the same database.
    final path = jsonEncode([dir.path, scope]);
    final hash = await Sha256().hash(utf8.encode(path));
    final name = 'pappus.rooms.v1.${base64Url.encode(hash.bytes)}';
    return (File(p.join(dir.path, name)), name);
  }

  Future<String?> read(String scope) async {
    final (file, name) = await _location(scope);
    if (!await file.exists()) return null;
    final key = await _keys.read(key: name);
    if (key == null) throw StateError('Missing session key');
    final box = SecretBox.fromConcatenation(
      await file.readAsBytes(),
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
      copy: false,
    );
    final bytes = await _cipher.decrypt(
      box,
      secretKey: SecretKey(base64Decode(key)),
      aad: utf8.encode(name),
    );
    return utf8.decode(bytes);
  }

  Future<void> write(String scope, String? value) async {
    final (file, name) = await _location(scope);
    if (value == null) {
      if (await file.exists()) await file.delete();
      await _keys.delete(key: name);
      return;
    }

    var key = await _keys.read(key: name);
    if (key == null) {
      if (await file.exists()) throw StateError('Missing session key');
      final secret = await _cipher.newSecretKey();
      key = base64Encode(await secret.extractBytes());
      await _keys.write(key: name, value: key);
      if (await _keys.read(key: name) != key) {
        throw StateError('Session key was not saved');
      }
    }
    final box = await _cipher.encrypt(
      utf8.encode(value),
      secretKey: SecretKey(base64Decode(key)),
      aad: utf8.encode(name),
    );
    // Only replace a usable snapshot once the new one is fully written.
    final temp = File('${file.path}.${base64Url.encode(box.nonce)}');
    try {
      await temp.writeAsBytes(box.concatenation(), flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
