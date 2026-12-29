import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/database/app_database.dart' show Trip;
import 'collaboration_api.dart';
import 'plan_binding.dart';
import 'session_store.dart';

typedef RoomId = (Uri, String, String);

class Room {
  const Room(this.id, this.token, this.title, this.name, this.binding);

  final RoomId id;
  final String token;
  final String title;
  final String name;
  final PlanBinding? binding;

  Room link(PlanBinding value) => Room(id, token, title, name, value);

  Map<String, dynamic> toJson() => {
    'server': id.$1.origin,
    'room': id.$2,
    'member': id.$3,
    'token': token,
    'title': title,
    'name': name,
    if (binding != null) 'binding': binding!.toJson(),
  };

  factory Room.fromJson(Map<String, dynamic> json) {
    final server = CollaborationApi.parseServer(json['server'] as String);
    final token = json['token'] as String;
    final access = CollaborationApi.parseAccess(
      '${server.origin}/#pappus-access=$token',
    );
    return Room(
      (server, json['room'] as String, json['member'] as String),
      access.token,
      json['title'] as String,
      json['name'] as String,
      json['binding'] == null
          ? null
          : PlanBinding.fromJson(json['binding'] as Map<String, dynamic>),
    );
  }
}

class RoomList {
  const RoomList(this.rooms, {this.warning = false});
  final Map<RoomId, Room> rooms;
  final bool warning;

  Room? linked(Trip trip) =>
      rooms.values.where((r) => r.binding?.matches(trip) == true).firstOrNull;
}

final roomBookProvider = AsyncNotifierProvider<RoomBook, RoomList>(
  RoomBook.new,
);

/// Load shortcuts locally. Only opening one makes an authenticated request.
class RoomBook extends AsyncNotifier<RoomList> {
  bool _readable = false;

  @override
  Future<RoomList> build() async {
    final scope = ref.watch(activeDbPathProvider);
    final store = ref.watch(sessionStoreProvider);
    var active = true;
    ref.onDispose(() => active = false);
    _readable = false;
    try {
      final rows = await store.read(scope);
      final rooms = rows.map(Room.fromJson).toList();
      if (active) _readable = true;
      return RoomList({for (final r in rooms) r.id: r});
    } catch (_) {
      // Never replace unreadable credentials with an empty/new collection.
      return const RoomList({}, warning: true);
    }
  }

  Future<void> remember(Room room) => _replace(room.id, room);

  Future<void> forget(RoomId id) => _replace(id, null);

  Future<void> _replace(RoomId id, Room? value) async {
    final scope = ref.read(activeDbPathProvider);
    final store = ref.read(sessionStoreProvider);
    final rooms = {...state.requireValue.rooms};
    if (value == null) {
      rooms.remove(id);
    } else {
      rooms[id] = value;
    }
    final next = RoomList(rooms, warning: !_readable);
    state = AsyncData(next);
    if (!_readable) return;
    // SessionStore orders reads and writes together across database changes.
    try {
      await store.write(scope, [for (final r in rooms.values) r.toJson()]);
    } catch (_) {
      if (ref.mounted && identical(state.value, next)) {
        state = AsyncData(RoomList(rooms, warning: true));
      }
    }
  }

  /// Persist the new mapping inside the SQLite transaction. Keep the previous
  /// mapping when the keyring or tab storage refuses the write.
  Future<void> saveBinding(Room current, Room next) async {
    final previous = state.requireValue;
    if (!_readable || !identical(previous.rooms[current.id], current)) {
      throw const SessionStoreException();
    }
    await remember(next);
    if (!ref.mounted || !identical(state.value?.rooms[current.id], next)) {
      throw const SessionStoreException();
    }
    if (state.requireValue.warning) {
      state = AsyncData(RoomList(previous.rooms, warning: true));
      throw const SessionStoreException();
    }
  }
}
