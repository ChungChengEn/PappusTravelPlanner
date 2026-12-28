import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelplanner/data/database/app_database.dart';
import 'package:travelplanner/data/database/tables.dart';
import 'package:travelplanner/data/repositories/trip_repository.dart';
import 'package:travelplanner/features/collaboration/collaboration_api.dart';
import 'package:travelplanner/features/collaboration/plan_snapshot.dart';

void main() {
  late AppDatabase db;
  late TripRepository repo;
  final day = DateTime(2026, 3, 30);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = TripRepository(db);
  });
  tearDown(() => db.close());

  Future<Trip> createTrip({DateTime? start}) async {
    final id = await repo.createTrip(
      TripsCompanion.insert(
        title: 'Trip',
        startDate: Value(start),
        notes: const Value('Private booking'),
      ),
    );
    return (await repo.findTrip(id))!;
  }

  Future<int> place(
    Trip trip,
    String title,
    int slot, {
    int? branch,
    DateTime? date,
  }) => repo.addItem(
    ItineraryItemsCompanion.insert(
      tripId: trip.id,
      date: date ?? day,
      kind: ItemKind.place,
      title: Value(title),
      alternativeId: Value(branch),
      sortOrder: Value(slot),
      notes: const Value('Private PIN'),
    ),
  );

  test('shares the chosen stops in order inside a group', () async {
    final trip = await createTrip(start: DateTime(2026, 3, 28));
    await place(trip, 'Meet', 0);
    final first = await place(trip, 'Station', 1);
    final hidden = await place(trip, 'Private detour', 2);
    final last = await place(trip, 'Hotel', 3);
    await repo.groupItems(first, hidden);
    await repo.groupItems(hidden, last);
    final set = await repo.createAlternativeSetInRun([hidden]);
    final choices = (await repo.alternativeBranchesFor(trip.id))[set]!;
    await place(trip, 'Museum', 0, branch: choices.last.id);
    await repo.chooseAlternative(choices.last.id);

    final entries = await snapshotEntries(repo, trip);
    expect(entries.map((e) => e.title), ['Meet', 'Station', 'Museum', 'Hotel']);
    expect(entries.map((e) => e.day), everyElement(3));
    expect(entries.map((e) => e.id), everyElement(isEmpty));
    expect(entries[2].toJson(), {
      'day': 3,
      'title': 'Museum',
      'time': '',
      'location': '',
    });
  });

  test('undated plans use the first day and planned times', () async {
    final trip = await createTrip();
    await repo.addItem(
      ItineraryItemsCompanion.insert(
        tripId: trip.id,
        date: day,
        kind: ItemKind.transport,
        fromLocation: const Value('A'),
        toLocation: const Value('B'),
        startMinutes: const Value(485),
        actualStartMinutes: const Value(501),
        fromLat: const Value(25.1),
        fromLon: const Value(121.5),
        notes: const Value('Private reservation'),
      ),
    );
    await place(trip, 'Park', 0, date: DateTime(2026, 4, 1));
    final entries = await snapshotEntries(repo, trip);
    expect(entries.first.toJson(), {
      'day': 1,
      'title': 'A → B',
      'time': '08:05',
      'location': '',
    });
    expect(entries.last.day, 3);
  });

  test('refuses dates beyond the server limit before sharing', () async {
    final trip = await createTrip(start: DateTime(2010));
    await place(trip, 'Late addition', 0);
    await expectLater(snapshotEntries(repo, trip), throwsFormatException);
  });

  test('save copies the shared plan, retaining gaps and order', () async {
    final original = await createTrip();
    await place(original, 'Home', 0);
    const plan = SharedPlan(
      id: 'shared',
      title: 'Trip',
      rev: 4,
      me: 'a',
      members: [PlanMember(id: 'a', name: 'Alex', role: 'owner')],
      items: [
        PlanEntry(id: 'x', day: 1, title: 'Start'),
        PlanEntry(
          id: 'y',
          day: 3,
          title: 'Tea',
          time: '14:05',
          location: 'Taipei',
        ),
        PlanEntry(id: 'z', day: 3, title: 'Dinner'),
      ],
    );
    final id = await savePlanCopy(repo, plan, DateTime(2026, 3, 28, 11));
    expect(id, isNot(original.id));
    final copy = (await repo.findTrip(id))!;
    expect(copy.title, 'Trip');
    expect(copy.startDate, DateTime(2026, 3, 28));
    expect(copy.endDate, day);
    expect(copy.notes, isNull);
    final rows = await repo.itemsFor(id);
    expect(rows.map((item) => item.kind), everyElement(ItemKind.place));
    expect(rows.map((item) => item.sortOrder), [0, 0, 1]);
    expect(rows[1].date, day);
    expect(rows[1].startMinutes, 845);
    expect(rows[1].location, 'Taipei');
    expect(await repo.watchParticipants(id).first, isEmpty);
    expect((await repo.itemsFor(original.id)).single.title, 'Home');
    expect(
      (await snapshotEntries(repo, copy)).map((e) => e.toJson()),
      plan.items.map((e) => e.toJson()),
    );
  });
}
