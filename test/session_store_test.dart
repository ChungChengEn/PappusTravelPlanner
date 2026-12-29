import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelplanner/features/collaboration/session_store.dart';
import 'package:travelplanner/features/collaboration/session_store_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const first = '/private/plans.sqlite';
  const second = '/other/plans.sqlite';
  const keys = FlutterSecureStorage();
  final token = 'a' * 43;
  final rooms = [
    <String, dynamic>{
      'server': 'https://example.org',
      'token': token,
      'memberId': 'member',
      'roomId': 'room',
      'title': '台北',
      'name': 'Sam',
      'localTripId': 3,
      'startDate': '2026-04-03',
      'entries': [
        for (var i = 0; i < 1000; i++) {'localId': i, 'title': '站 $i'},
      ],
    },
  ];
  final failed = throwsA(isA<SessionStoreException>());
  late Directory directory;
  late SessionStore store;

  SessionStore open() => SessionStore(
    backend: SessionBackend(directory: () async => directory),
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('pappus-rooms-');
    store = open();
  });

  tearDown(() => directory.delete(recursive: true));

  test('only a key goes into the keyring, even for a full plan', () async {
    expect(await store.read(first), isEmpty);
    expect(await keys.readAll(), isEmpty);
    await store.write(first, rooms);
    final saved = await keys.readAll();
    expect(base64Decode(saved.values.single), hasLength(32));
    expect(saved.keys.single, isNot(contains('plans.sqlite')));
    final file = directory.listSync().single as File;
    final bytes = await file.readAsBytes();
    expect(latin1.decode(bytes), isNot(contains(token)));
    expect(await open().read(first), rooms);
  });

  test('forgetting a database leaves the other database intact', () async {
    await store.write(first, rooms);
    expect(await store.read(second), isEmpty);
    await store.write(second, rooms);
    await store.write(first, []);
    expect(await open().read(first), isEmpty);
    expect(await open().read(second), rooms);
    expect(await keys.readAll(), hasLength(1));
    expect(directory.listSync(), hasLength(1));
  });

  test('a queued save cannot outlive the following removal', () async {
    final save = store.write(first, rooms);
    final forget = store.write(first, []);
    await Future.wait([save, forget]);
    expect(await open().read(first), isEmpty);
    expect(await keys.readAll(), isEmpty);
    expect(directory.listSync(), isEmpty);
  });

  test('corruption blocks overwrites until a read succeeds', () async {
    await store.write(first, rooms);
    final file = directory.listSync().single as File;
    final bytes = await file.readAsBytes();
    final damaged = [...bytes];
    damaged.last ^= 1;
    await file.writeAsBytes(damaged);
    await expectLater(store.read(first), failed);
    await expectLater(store.write(first, rooms), failed);
    expect(await file.readAsBytes(), damaged);
    await file.writeAsBytes(bytes);
    expect(await store.read(first), rooms);
    await store.write(first, []);
  });

  test('a missing key never gets replaced under an existing file', () async {
    await store.write(first, rooms);
    FlutterSecureStorage.setMockInitialValues({});
    await expectLater(open().read(first), failed);
    await expectLater(open().write(first, rooms), failed);
    expect(await keys.readAll(), isEmpty);
    expect(directory.listSync(), hasLength(1));
  });
}
