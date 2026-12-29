import 'dart:math' show max;

import 'package:drift/drift.dart' show Value;

import '../../core/format/civil_date.dart';
import '../../data/database/app_database.dart';
import '../../data/database/tables.dart';
import '../../data/repositories/trip_repository.dart';
import '../itinerary/entry_times.dart';
import 'collaboration_api.dart';
import 'plan_snapshot.dart';

bool _same(PlanEntry a, PlanEntry b) =>
    a.day == b.day &&
    a.title == b.title &&
    a.time == b.time &&
    a.location == b.location;

/// Local-only link to the exact trip and values approved for sharing. Neither
/// the row IDs nor the trip's calendar dates belong in a request to the relay.
class PlanBinding {
  PlanBinding._(
    this.tripId,
    this._createdAt,
    this.anchor,
    this.planId,
    this._rev,
    List<SelectedStop> stops,
  ) {
    if (tripId <= 0 ||
        planId.trim().isEmpty ||
        _rev < 1 ||
        stops.length > 1000) {
      throw const FormatException('Invalid shared trip link');
    }
    final localIds = <int>{};
    for (final stop in stops) {
      final id = stop.entry.id;
      if (stop.localId <= 0 ||
          !localIds.add(stop.localId) ||
          id.trim().isEmpty ||
          _stops.containsKey(id)) {
        throw const FormatException('Invalid shared stop link');
      }
      _stops[id] = stop;
    }
  }

  final int tripId;
  final int _createdAt;
  final DateTime anchor;
  final String planId;
  final int _rev;
  final _stops = <String, SelectedStop>{};

  int? localIdFor(String id) => _stops[id]?.localId;

  bool matches(Trip trip) =>
      trip.kind == TripKind.trip &&
      trip.id == tripId &&
      trip.createdAt.microsecondsSinceEpoch == _createdAt;

  factory PlanBinding.create(
    Trip trip,
    DateTime anchor,
    List<SelectedStop> selected,
    SharedPlan plan,
  ) {
    if (trip.kind != TripKind.trip || selected.length != plan.items.length) {
      throw const FormatException('Shared trip does not match selection');
    }
    final stops = <SelectedStop>[];
    for (final (index, stop) in selected.indexed) {
      final remote = plan.items[index];
      if (!_same(stop.entry, remote)) {
        throw const FormatException('Shared stop does not match selection');
      }
      stops.add((localId: stop.localId, entry: remote));
    }
    return PlanBinding._(
      trip.id,
      trip.createdAt.microsecondsSinceEpoch,
      normalizeDay(anchor),
      plan.id,
      plan.rev,
      stops,
    );
  }

  factory PlanBinding.fromJson(Map<String, dynamic> json) => PlanBinding._(
    json['tripId'] as int,
    json['createdAt'] as int,
    normalizeDay(DateTime.parse(json['anchor'] as String)),
    json['planId'] as String,
    json['rev'] as int,
    [
      for (final row in (json['stops'] as List).cast<Map<String, dynamic>>())
        (localId: row['localId'] as int, entry: PlanEntry.fromJson(row)),
    ],
  );

  Map<String, dynamic> toJson() => {
    'tripId': tripId,
    'createdAt': _createdAt,
    'anchor': anchor.toIso8601String(),
    'planId': planId,
    'rev': _rev,
    'stops': [
      for (final stop in _stops.values)
        {'localId': stop.localId, 'id': stop.entry.id, ...stop.entry.toJson()},
    ],
  };

  /// Called only after confirmation. Keep the returned link for the next apply.
  /// An absent remote ID retires its mapping without deleting the local entry.
  Future<({PlanBinding binding, int changed, int skipped})> apply(
    TripRepository repository,
    SharedPlan plan, {
    Future<void> Function(PlanBinding binding)? beforeCommit,
  }) => repository.transaction(() async {
    final trip = await repository.findTrip(tripId);
    if (trip == null ||
        !matches(trip) ||
        plan.id != planId ||
        plan.rev < _rev) {
      throw StateError('Trip or shared revision changed');
    }

    final local = {for (final i in await repository.itemsFor(tripId)) i.id: i};
    final sets = await repository.alternativeSetsFor(tripId);
    // Decisions share the day's slots with loose entries. Read both lists
    // once rather than issuing two maximum queries per incoming day.
    final slots = <DateTime, int>{};
    void reserve(DateTime date, int order) {
      final day = normalizeDay(date);
      slots[day] = max(slots[day] ?? 0, order + 1);
    }

    for (final item in local.values) {
      if (item.alternativeId == null) reserve(item.date, item.sortOrder);
    }
    for (final set in sets.values) {
      reserve(set.date, set.sortOrder);
    }

    int append(DateTime date) {
      final order = slots[date] ?? 0;
      slots[date] = order + 1;
      return order;
    }

    final next = <SelectedStop>[];
    final ids = plan.items.map((e) => e.id).toSet();
    var skipped = _stops.keys.where((id) => !ids.contains(id)).length;
    var changed = 0;
    for (final remote in plan.items) {
      final previous = _stops[remote.id];
      final date = addDays(anchor, remote.day - 1);
      final location = remote.location.isEmpty ? null : remote.location;
      if (previous == null) {
        final id = await repository.addItem(
          ItineraryItemsCompanion.insert(
            tripId: tripId,
            date: date,
            kind: ItemKind.place,
            sortOrder: Value(append(date)),
            title: Value(remote.title),
            startMinutes: Value(remote.startMinutes),
            location: Value(location),
          ),
        );
        next.add((localId: id, entry: remote));
        changed++;
        continue;
      }

      next.add(previous);
      if (_same(remote, previous.entry)) continue;
      final item = local[previous.localId];
      if (item == null ||
          item.kind != ItemKind.place ||
          item.groupId != null ||
          item.alternativeId != null) {
        skipped++;
        continue;
      }
      final PlanEntry current;
      try {
        current = projectStop(item, daysBetween(anchor, item.date) + 1);
      } on FormatException {
        // A local edit can exceed the relay limits. Leave the whole row alone.
        skipped++;
        continue;
      }
      if (!_same(current, remote)) {
        final moving = remote.day != current.day;
        final hasActual =
            item.actualStartMinutes != null || item.actualEndMinutes != null;
        if (!_same(current, previous.entry) || (moving && hasActual)) {
          skipped++;
          continue;
        }
        // A missing local title can project as the location. Preserve that
        // distinction unless the location changes and needs its own title.
        final keepLocation = remote.location == current.location;
        final keepTitle =
            remote.title == current.title &&
            (keepLocation || (item.title?.trim().isNotEmpty ?? false));
        final updated = item.copyWith(
          date: moving ? date : item.date,
          sortOrder: moving ? append(date) : item.sortOrder,
          title: Value(keepTitle ? item.title : remote.title),
          startMinutes: Value(remote.startMinutes),
          location: Value(keepLocation ? item.location : location),
        );
        if (endsBeforeStart(updated.times)) {
          skipped++;
          continue;
        }
        if (!await repository.updateItem(updated)) {
          throw StateError('Local stop disappeared');
        }
        changed++;
      }
      // A manually uploaded local edit may already equal the server value.
      next.last = (localId: item.id, entry: remote);
    }
    final binding = PlanBinding._(
      tripId,
      _createdAt,
      anchor,
      planId,
      plan.rev,
      next,
    );
    // A failed credential-store write must also roll back new local rows.
    if (beforeCommit != null) await beforeCommit(binding);
    return (binding: binding, changed: changed, skipped: skipped);
  });
}
