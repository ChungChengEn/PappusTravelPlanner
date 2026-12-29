import '../../core/format/date_format.dart';
import '../../data/database/app_database.dart';
import '../../data/database/tables.dart';
import '../../data/repositories/trip_repository.dart';
import '../itinerary/day_blocks.dart';
import '../sharing/trip_bundle.dart';
import 'collaboration_api.dart';

/// A deliberately narrow projection. Never export the trip bundle here: it
/// includes every alternative and would read private files into memory.
typedef SelectedStop = ({int localId, PlanEntry entry});
typedef PlanPreview = ({DateTime anchor, List<SelectedStop> stops});

Future<List<PlanEntry>> snapshotEntries(
  TripRepository repository,
  Trip trip,
) async => [
  for (final stop in (await previewPlan(repository, trip)).stops) stop.entry,
];

Future<PlanPreview> previewPlan(TripRepository repository, Trip trip) async {
  final items = await repository.itemsFor(trip.id);
  final sets = await repository.alternativeSetsFor(trip.id);
  final branches = await repository.alternativeBranchesFor(trip.id);

  // Bucket once. A branch entry stands on its decision's day, and a broken
  // decision with no explicit choice must not expose its first option.
  final setsByDay = <DateTime, Map<int, AlternativeSet>>{};
  final chosenDays = <int, DateTime>{};
  for (final set in sets.values) {
    final day = normalizeDay(set.date);
    (setsByDay[day] ??= {})[set.id] = set;
    for (final branch in branches[set.id] ?? const <Alternative>[]) {
      if (branch.chosen) chosenDays[branch.id] = day;
    }
  }
  final byDay = <DateTime, List<ItineraryItem>>{};
  for (final item in items) {
    final day = item.alternativeId == null
        ? normalizeDay(item.date)
        : chosenDays[item.alternativeId];
    if (day != null) (byDay[day] ??= []).add(item);
  }
  if (byDay.isEmpty) {
    return (
      anchor: normalizeDay(trip.startDate ?? DateTime.now()),
      stops: <SelectedStop>[],
    );
  }

  final days = byDay.keys.toList()..sort();
  final start = trip.startDate ?? days.first;
  final first = start.isBefore(days.first) ? start : days.first;
  final entries = <SelectedStop>[];
  for (final day in days) {
    final number = daysBetween(first, day) + 1;
    if (number > 3650) throw const FormatException('Plan spans too many days');
    final blocks = buildDayBlocks(
      day: day,
      items: byDay[day]!,
      sets: setsByDay[day] ?? const {},
      branchesBySet: branches,
    );
    for (final item in itemsInDayOrder(blocks)) {
      if (entries.length >= 1000) throw const FormatException('Too many stops');
      entries.add((localId: item.id, entry: projectStop(item, number)));
    }
  }
  return (anchor: normalizeDay(first), stops: entries);
}

PlanEntry projectStop(ItineraryItem item, int day) {
  var title = item.title?.trim() ?? '';
  var location = item.location?.trim() ?? '';
  if (item.kind == ItemKind.transport) {
    final route = [item.fromLocation, item.toLocation]
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join(' → ');
    if (title.isEmpty) {
      title = route;
    } else if (location.isEmpty) {
      location = route;
    }
  }
  if (title.isEmpty) title = location.isEmpty ? '—' : location;
  if (title.runes.length > 240 || location.runes.length > 500) {
    throw const FormatException('Stop exceeds the shared plan limits');
  }
  return PlanEntry(
    day: day,
    title: title,
    time: formatMinutes(item.startMinutes),
    location: location,
  );
}

/// Imports a fresh, independent trip atomically via the same transaction as a
/// file import. The relay's member IDs and stop IDs have no local meaning.
Future<int> savePlanCopy(
  TripRepository repository,
  SharedPlan plan,
  DateTime start,
) {
  final items = <BundleItem>[];
  final slots = <int, int>{};
  var lastDay = 1;
  for (final entry in plan.items) {
    if (entry.day > lastDay) lastDay = entry.day;
    items.add(
      BundleItem(
        localId: items.length + 1,
        date: addDays(start, entry.day - 1),
        sortOrder: slots.update(entry.day, (i) => i + 1, ifAbsent: () => 0),
        kind: ItemKind.place,
        title: entry.title,
        startMinutes: entry.startMinutes,
        location: entry.location.isEmpty ? null : entry.location,
      ),
    );
  }
  final bundle = TripBundle(
    formatVersion: 1,
    schemaVersion: 0, // There is no source SQLite database for a shared plan.
    trip: BundleTrip(
      title: plan.title,
      destination: '',
      startDate: normalizeDay(start),
      endDate: addDays(start, lastDay - 1),
      colorValue: 0xFF00695C,
      createdAt: DateTime.now(),
    ),
    items: items,
  );
  return repository.importTrip(bundle.encode());
}
