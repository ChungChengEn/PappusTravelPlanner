import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelplanner/core/providers.dart';
import 'package:travelplanner/core/settings/locale_provider.dart';
import 'package:travelplanner/features/collaboration/room_book.dart';
import 'package:travelplanner/features/collaboration/session_store.dart';

class _Store implements SessionStore {
  final saved = <String, List<Map<String, dynamic>>>{};
  bool failRead = false;
  bool failWrite = false;
  int writes = 0;

  @override
  Future<List<Map<String, dynamic>>> read(String scope) async {
    if (failRead) throw const SessionStoreException();
    return saved[scope] ?? [];
  }

  @override
  Future<void> write(String scope, List<Map<String, dynamic>> rooms) async {
    writes++;
    if (failWrite) throw const SessionStoreException();
    saved[scope] = rooms;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final server = Uri.parse('https://trips.example.org');
  final host = Room((server, 'trip', 'a'), 'a' * 43, '台北', 'Sam', null);
  final guest = Room((server, 'trip', 'b'), 'b' * 43, '台北', 'Jo', null);
  late _Store store;
  late ProviderContainer container;

  Future<RoomList> load() => container.read(roomBookProvider.future);
  RoomList current() => container.read(roomBookProvider).requireValue;
  RoomBook book() => container.read(roomBookProvider.notifier);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    store = _Store();
    container = ProviderContainer(
      overrides: [
        bootstrapDbPathProvider.overrideWithValue('first'),
        sharedPreferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
  });

  test('restores two identities and forgets only the selected one', () async {
    store.saved['first'] = [host.toJson(), guest.toJson()];
    final initial = await load();
    expect(initial.warning, isFalse);
    expect(initial.rooms[host.id]?.toJson(), host.toJson());
    expect(initial.rooms[guest.id]?.toJson(), guest.toJson());
    expect(store.writes, 0);

    await book().forget(host.id);
    container.invalidate(roomBookProvider);
    final restored = await load();
    expect(restored.rooms.keys, [guest.id]);
    expect(restored.rooms[guest.id]?.token, guest.token);
    await book().forget(guest.id);
    expect(store.saved['first'], isEmpty);
  });

  test('switching databases keeps their identities separate', () async {
    final paths = container.read(activeDbPathProvider.notifier);
    expect((await load()).rooms, isEmpty);
    await book().remember(host);
    await paths.setPath('second');
    expect((await load()).rooms, isEmpty);
    await book().remember(guest);
    await paths.setPath('first');
    expect((await load()).rooms.keys, [host.id]);
    expect(store.saved['second'], [guest.toJson()]);
  });

  test('saving a second room preserves the original local mapping', () async {
    final binding = {
      'tripId': 5,
      'createdAt': DateTime(2026).microsecondsSinceEpoch,
      'anchor': DateTime(2026, 4, 3).toIso8601String(),
      'planId': 'trip',
      'rev': 2,
      'stops': [
        {
          'localId': 37,
          'id': 'stop',
          'day': 1,
          'title': '車站',
          'time': '09:15',
          'location': '',
        },
      ],
    };
    store.saved['first'] = [
      {...host.toJson(), 'binding': binding},
    ];
    await load();
    await book().remember(guest);
    container.invalidate(roomBookProvider);
    final restored = (await load()).rooms[host.id]?.binding;
    expect(restored?.localIdFor('stop'), 37);
    expect(restored?.toJson(), binding);
  });

  test('a locked store permits changes only in memory', () async {
    store.saved['first'] = [host.toJson()];
    store.failRead = true;
    expect((await load()).warning, isTrue);
    await book().remember(guest);
    expect(current().warning, isTrue);
    expect(current().rooms.keys, [guest.id]);
    await book().forget(guest.id);
    expect(store.writes, 0);

    store.failRead = false;
    container.invalidate(roomBookProvider);
    expect((await load()).rooms.keys, [host.id]);
  });

  test('invalid credentials cannot be used or silently overwritten', () async {
    store.saved['first'] = [
      {...host.toJson(), 'token': 'broken'},
    ];
    final initial = await load();
    expect(initial.warning, isTrue);
    expect(initial.rooms, isEmpty);
    await book().remember(guest);
    expect(store.writes, 0);
  });

  test('failed writes preserve memory until persistence recovers', () async {
    await load();
    store.failWrite = true;
    await book().remember(host);
    expect(current().warning, isTrue);
    expect(current().rooms[host.id]?.token, host.token);
    expect(store.saved, isEmpty);

    store.failWrite = false;
    await book().remember(guest);
    expect(current().warning, isFalse);
    container.invalidate(roomBookProvider);
    expect((await load()).rooms.keys, unorderedEquals([host.id, guest.id]));
  });

  test('failed mapping write keeps the original room for retry', () async {
    await load();
    await book().remember(host);
    final next = Room(host.id, host.token, 'Updated', host.name, null);
    store.failWrite = true;
    await expectLater(
      book().saveBinding(host, next),
      throwsA(isA<SessionStoreException>()),
    );
    expect(current().rooms[host.id], same(host));
    expect(current().warning, isTrue);
    store.failWrite = false;
    await book().saveBinding(host, next);
    expect(current().rooms[host.id], same(next));
    await book().forget(host.id);
    await expectLater(
      book().saveBinding(next, host),
      throwsA(isA<SessionStoreException>()),
    );
    expect(current().rooms, isEmpty);
  });
}
