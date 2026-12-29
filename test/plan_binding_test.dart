import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelplanner/data/database/app_database.dart';
import 'package:travelplanner/data/database/tables.dart';
import 'package:travelplanner/data/repositories/trip_repository.dart';
import 'package:travelplanner/features/collaboration/collaboration_api.dart';
import 'package:travelplanner/features/collaboration/plan_binding.dart';
import 'package:travelplanner/features/collaboration/plan_snapshot.dart';

SharedPlan _plan(int rev, List<PlanEntry> stops, {String id = 'room'}) =>
    SharedPlan(
      id: id,
      title: 'Trip',
      rev: rev,
      me: 'owner',
      members: const [PlanMember(id: 'owner', name: 'A', role: 'owner')],
      items: stops,
    );

PlanBinding _restore(PlanBinding binding) => PlanBinding.fromJson(
  jsonDecode(jsonEncode(binding.toJson())) as Map<String, dynamic>,
);

class _FailInsert extends TripRepository {
  _FailInsert(super.db);

  @override
  Future<int> addItem(ItineraryItemsCompanion item) async =>
      throw StateError('Insert failed');
}

void main() {
  late AppDatabase db;
  late TripRepository repo;
  late Trip trip;
  late int museum;
  final anchor = DateTime(2026, 3, 28);
  const stop = PlanEntry(id: 'm', day: 1, title: 'Museum', time: '09:00');
  const tea = PlanEntry(id: 't', day: 1, title: 'Tea');
  const dinner = PlanEntry(id: 'd', day: 3, title: 'Dinner');
  const updated = PlanEntry(
    id: 'm',
    day: 1,
    title: 'Gallery',
    time: '10:30',
    location: 'Taipei',
  );

  Future<int> add(String title, int slot, {ItemKind kind = ItemKind.place}) =>
      repo.addItem(
        ItineraryItemsCompanion.insert(
          tripId: trip.id,
          date: anchor,
          kind: kind,
          title: Value(title),
          sortOrder: Value(slot),
          startMinutes: const Value(540),
          notes: const Value('Private booking'),
          lat: const Value(25.1),
          lon: const Value(121.5),
        ),
      );

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = TripRepository(db);
    final id = await repo.createTrip(
      TripsCompanion.insert(
        title: 'Trip',
        startDate: Value(anchor),
        endDate: Value(anchor),
      ),
    );
    trip = (await repo.findTrip(id))!;
    museum = await add('Museum', 0);
  });
  tearDown(() => db.close());

  PlanBinding link() => PlanBinding.create(trip, anchor, [
    (localId: museum, entry: stop),
  ], _plan(1, [stop]));

  test('restored binding updates selected fields and appends once', () async {
    final hidden = await add('Hidden', 1);
    final entries = await previewPlan(repo, trip);
    final binding = PlanBinding.create(trip, entries.anchor, [
      entries.stops.first,
    ], _plan(1, [stop]));
    final wire = jsonEncode(binding.toJson());
    expect(wire, isNot(contains('Hidden')));
    expect(wire, isNot(contains('Private booking')));
    expect(wire, isNot(contains('25.1')));
    expect(wire, isNot(contains('121.5')));
    final plan = _plan(2, [updated, tea, dinner]);
    final result = await _restore(binding).apply(repo, plan);
    expect((result.changed, result.skipped), (3, 0));
    final restored = _restore(result.binding);
    expect(restored.anchor, anchor);
    expect((await restored.apply(repo, plan)).changed, 0);
    final rows = await repo.itemsFor(trip.id);
    expect(rows.map((i) => i.title), ['Gallery', 'Hidden', 'Tea', 'Dinner']);
    expect(rows.map((i) => i.sortOrder), [0, 1, 2, 0]);
    expect(rows.first.id, museum);
    expect(rows.first.startMinutes, 630);
    expect(rows.first.location, 'Taipei');
    expect(rows.first.notes, 'Private booking');
    expect(rows.first.lat, 25.1);
    expect(rows.first.lon, 121.5);
    expect(rows[1].id, hidden);
    expect(rows[2].id, restored.localIdFor('t'));
    expect(rows.last.date, DateTime(2026, 3, 30));
    expect(await repo.findTrip(trip.id), trip);

    const moved = PlanEntry(id: 't', day: 3, title: 'Tea');
    final next = await restored.apply(repo, _plan(3, [moved, dinner]));
    expect((next.changed, next.skipped), (1, 1));
    expect(next.binding.localIdFor('m'), isNull);
    final after = await repo.itemsFor(trip.id);
    expect(
      after.first.id,
      museum,
    ); // Remote removal never deletes the local row.
    expect(after.last.id, restored.localIdFor('t'));
    expect(after.last.sortOrder, 1);
  });

  test('checks IDs and revisions and rolls back a failed insert', () async {
    final selection = [(localId: museum, entry: stop)];
    for (final bad in [
      _plan(1, []),
      _plan(1, [updated]),
    ]) {
      expect(
        () => PlanBinding.create(trip, anchor, selection, bad),
        throwsFormatException,
      );
    }
    final binding = link();
    await expectLater(
      binding.apply(repo, _plan(2, [updated], id: 'another')),
      throwsStateError,
    );
    await expectLater(
      binding.apply(_FailInsert(db), _plan(2, [updated, tea])),
      throwsStateError,
    );
    expect((await repo.itemsFor(trip.id)).single.title, 'Museum');
    final result = await binding.apply(repo, _plan(2, [updated]));
    await expectLater(
      result.binding.apply(repo, _plan(1, [stop])),
      throwsStateError,
    );
    final replacement = trip.copyWith(createdAt: DateTime(2001));
    expect(binding.matches(replacement), isFalse);
    await repo.updateTrip(replacement);
    await expectLater(binding.apply(repo, _plan(3, [tea])), throwsStateError);
    expect((await repo.itemsFor(trip.id)).single.title, 'Gallery');
  });

  test('storage failure rolls back additions before retry', () async {
    final original = link();
    final plan = _plan(2, [updated, tea]);
    await expectLater(
      original.apply(
        repo,
        plan,
        beforeCommit: (binding) async {
          expect(binding.localIdFor('t'), isNotNull);
          throw StateError('Device storage unavailable');
        },
      ),
      throwsStateError,
    );
    expect((await repo.itemsFor(trip.id)).single.title, 'Museum');
    await original.apply(repo, plan);
    expect((await repo.itemsFor(trip.id)).map((e) => e.title), [
      'Gallery',
      'Tea',
    ]);
  });

  test('protects local changes until both sides agree', () async {
    final binding = link();
    final item = (await repo.itemsFor(trip.id)).single;
    await repo.updateItem(item.copyWith(title: const Value('Local')));
    final conflict = await binding.apply(repo, _plan(2, [updated]));
    expect((conflict.changed, conflict.skipped), (0, 1));
    expect((await repo.itemsFor(trip.id)).single.title, 'Local');
    const same = PlanEntry(id: 'm', day: 1, title: 'Local', time: '09:00');
    final agreed = await conflict.binding.apply(repo, _plan(3, [same]));
    expect((agreed.changed, agreed.skipped), (0, 0));
    final next = await agreed.binding.apply(repo, _plan(4, [updated]));
    expect(next.changed, 1);
    await repo.deleteItem(museum);
    final deleted = await next.binding.apply(repo, _plan(5, [stop]));
    expect((deleted.changed, deleted.skipped), (0, 1));
    expect(await repo.itemsFor(trip.id), isEmpty);
  });

  test(
    'groups, decisions and transport are never rewritten as places',
    () async {
      final park = await add('Park', 1);
      final option = await add('Option', 2);
      await add('Train', 3, kind: ItemKind.transport);
      final selected = (await previewPlan(repo, trip)).stops;
      final initial = _plan(1, [
        for (final s in selected)
          PlanEntry.fromJson({'id': 's${s.localId}', ...s.entry.toJson()}),
      ]);
      final binding = PlanBinding.create(trip, anchor, selected, initial);
      await repo.groupItems(museum, park);
      await repo.createAlternativeSetFromItem(option);
      final before = await repo.itemsFor(trip.id);
      final remote = _plan(2, [
        for (final e in initial.items)
          PlanEntry(id: e.id, title: 'Edit', day: 1),
      ]);
      final result = await binding.apply(repo, remote);
      expect((result.changed, result.skipped), (0, 4));
      expect(await repo.itemsFor(trip.id), before);
    },
  );

  test('preserves actual times and the local planned end', () async {
    final item = (await repo.itemsFor(trip.id)).single;
    final timed = item.copyWith(
      actualStartMinutes: const Value(555),
      endMinutes: const Value(600),
    );
    await repo.updateItem(timed);
    final tooLate = await link().apply(repo, _plan(2, [updated]));
    expect((tooLate.changed, tooLate.skipped), (0, 1));
    const moved = PlanEntry(id: 'm', title: 'Museum', day: 2);
    final next = await tooLate.binding.apply(repo, _plan(3, [moved]));
    expect((next.changed, next.skipped), (0, 1));
    expect((await repo.itemsFor(trip.id)).single, timed);
  });
}
