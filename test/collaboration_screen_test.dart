import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:travelplanner/core/providers.dart';
import 'package:travelplanner/data/database/app_database.dart';
import 'package:travelplanner/data/database/tables.dart';
import 'package:travelplanner/data/repositories/trip_repository.dart';
import 'package:travelplanner/features/collaboration/collaboration_api.dart';
import 'package:travelplanner/features/collaboration/collaboration_screen.dart';
import 'package:travelplanner/features/collaboration/labels.dart';
import 'package:travelplanner/features/collaboration/session_store.dart';
import 'package:travelplanner/l10n/app_localizations.dart';

final _trip = Trip(
  id: 1,
  title: 'Taipei',
  destination: '',
  startDate: null,
  endDate: null,
  notes: 'Private booking',
  kind: TripKind.trip,
  colorValue: 0xFF00695C,
  coverHidden: false,
  photosCollapsed: false,
  createdAt: DateTime(2026),
);

// Simulate local reads and record confirmed updates without Drift streams.
class _Repository extends Fake implements TripRepository {
  _Repository(this.failPreview);

  final bool failPreview;
  ItineraryItem? saved;

  @override
  Future<T> transaction<T>(Future<T> Function() action) => action();

  @override
  Future<Trip?> findTrip(int id) async => id == _trip.id ? _trip : null;

  @override
  Future<bool> updateItem(ItineraryItem item) async {
    saved = item;
    return true;
  }

  @override
  Future<List<ItineraryItem>> itemsFor(int tripId) async {
    if (failPreview) throw StateError('Unavailable');
    return [
      ItineraryItem(
        id: 2,
        tripId: tripId,
        date: DateTime(2026, 3, 28),
        kind: ItemKind.place,
        title: 'Museum',
        location: 'Zhongzheng',
        startMinutes: 605,
        notes: 'Private PIN',
        sortOrder: 0,
        endDayOffset: 0,
        chordDisplay: TrackDisplay.auto,
      ),
    ];
  }

  @override
  Future<Map<int, AlternativeSet>> alternativeSetsFor(int tripId) async => {};

  @override
  Future<Map<int, List<Alternative>>> alternativeBranchesFor(
    int tripId,
  ) async => {};
}

class _Store implements SessionStore {
  List<Map<String, dynamic>> saved = [];

  @override
  Future<List<Map<String, dynamic>>> read(String scope) async => saved;

  @override
  Future<void> write(String scope, List<Map<String, dynamic>> rooms) async {
    saved = rooms;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  Trip? source,
  String? invite,
  _Store? store,
  _Repository? repo,
  bool resume = false,
  bool failPreview = false,
  MockClientHandler? respond,
}) async {
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        bootstrapDbPathProvider.overrideWithValue('test'),
        sessionStoreProvider.overrideWithValue(store ?? _Store()),
        repositoryProvider.overrideWithValue(repo ?? _Repository(failPreview)),
        collaborationClientProvider.overrideWithValue((server) {
          if (respond == null) fail('Unexpected HTTP');
          return CollaborationApi(server, client: MockClient(respond));
        }),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: CollaborationScreen(
          source: source,
          invite: invite,
          resume: resume,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, Object> _room(int rev) => {
  'id': 'room',
  'title': 'Taipei',
  'me': 'guest',
  'rev': rev,
  if (rev >= 3) 'lastEdit': {'name': 'Alex', 'at': '2026-03-29T10:15:00Z'},
  'members': [
    {'id': 'host', 'name': 'Alex', 'role': 'owner'},
    {'id': 'guest', 'name': 'Sam', 'role': rev == 1 ? 'viewer' : 'editor'},
  ],
  'items': [
    {
      'id': 'stop',
      'title': rev == 3 ? 'Park' : 'Museum',
      'day': 1,
      'time': '10:00',
      'location': '',
    },
  ],
};

void main() {
  final labels = lookupAppLocalizations(const Locale('zh'));
  const origin = 'https://trips.example.org';
  final token = 'a' * 43;

  testWidgets('opening an invitation does not join automatically', (
    tester,
  ) async {
    await _pump(tester, invite: '$origin/#pappus-invite=$token');
    expect(find.text(origin), findsOneWidget);
    expect(find.text(labels.joinPlan), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).obscureText,
      isTrue,
    );
  });

  testWidgets('original trip reopens the saved room without a second create', (
    tester,
  ) async {
    final repo = _Repository(false);
    final store = _Store();
    store.saved = [
      {
        'server': origin,
        'room': 'room',
        'member': 'guest',
        'token': token,
        'title': 'Taipei',
        'name': 'Sam',
        'binding': {
          'tripId': _trip.id,
          'createdAt': _trip.createdAt.microsecondsSinceEpoch,
          'anchor': '2026-03-28',
          'planId': 'room',
          'rev': 1,
          'stops': [
            {
              'localId': 2,
              'id': 'stop',
              'day': 1,
              'time': '10:05',
              'title': 'Museum',
              'location': 'Zhongzheng',
            },
          ],
        },
      },
    ];
    var reads = 0;
    await _pump(
      tester,
      source: _trip,
      resume: true,
      store: store,
      repo: repo,
      respond: (request) async {
        expect(request.url.path, '/v1/state');
        expect(request.headers['Authorization'], 'Bearer $token');
        reads++;
        return http.Response(jsonEncode(_room(2)), 200);
      },
    );
    expect(reads, 1);
    expect(find.text(labels.applyToTrip), findsOneWidget);
    expect(find.text(labels.shareLive), findsNothing);
    expect(repo.saved, isNull);
    await tester.tap(find.text(labels.applyToTrip));
    await tester.pumpAndSettle();
    expect(repo.saved, isNull);
    await tester.tap(find.widgetWithText(FilledButton, labels.applyToTrip));
    await tester.pumpAndSettle();
    expect(repo.saved?.id, 2);
    expect(repo.saved?.notes, 'Private PIN');
    expect(repo.saved?.startMinutes, 600);
    expect(store.saved.single['binding']['rev'], 2);
    expect(reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('joining shows the host and requires a name', (tester) async {
    await _pump(tester);
    final address = find.byType(TextField).first;
    expect(tester.widget<TextField>(address).obscureText, isTrue);
    await tester.enterText(address, '$origin/#pappus-invite=$token');
    await tester.pump();
    expect(find.text(origin), findsOneWidget);
    expect(find.text(labels.joinPlan), findsOneWidget);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(find.text(labels.invalidLink), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('a private link restores an existing identity', (tester) async {
    await _pump(tester);
    final address = find.byType(TextField).first;
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(address, '$origin/#pappus-access=$token');
    await tester.pump();
    expect(find.text(origin), findsOneWidget);
    expect(find.text(labels.resumePlan), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('preview excludes a stop and hides notes', (tester) async {
    final requests = <Object?>[];
    await _pump(
      tester,
      source: _trip,
      respond: (request) async {
        requests.add(jsonDecode(request.body));
        return http.Response('{}', 401);
      },
    );
    expect(find.text(_trip.title), findsOneWidget);
    expect(find.textContaining('10:05 · Zhongzheng'), findsOneWidget);
    expect(find.textContaining('Private'), findsNothing);
    final row = find.byType(CheckboxListTile);
    expect(tester.widget<CheckboxListTile>(row).value, isTrue);
    await tester.tap(find.text('Museum'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(row).value, isFalse);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, origin);
    await tester.pump();
    await tester.enterText(fields.at(1), 'Sam');
    await tester.enterText(fields.last, 'k' * 24);
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(requests, [
      {'name': 'Sam', 'title': 'Taipei', 'items': []},
    ]);
    expect(find.text(labels.badKey), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(row).value, isFalse);
  });

  testWidgets('a failed preview cannot be published', (tester) async {
    await _pump(tester, source: _trip, failPreview: true);
    expect(find.text(labels.invalidFields), findsOneWidget);
    final submit = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(submit.onPressed, isNull);
  });

  testWidgets('promoted editor retains a conflicting draft', (tester) async {
    var rev = 1;
    final changes = <Object?>[];
    var reads = 0;
    await _pump(
      tester,
      respond: (request) async {
        switch (request.url.path) {
          case '/v1/join':
            final session = {'token': 'b' * 43, 'state': _room(rev)};
            return http.Response(jsonEncode(session), 200);
          case '/v1/state':
            reads++;
            if (request.url.queryParameters['since'] == '$rev') {
              return http.Response('', 204);
            }
            return http.Response(jsonEncode(_room(rev)), 200);
          case '/v1/change':
            changes.add(jsonDecode(request.body));
            if (rev == 3) {
              final next = _room(4);
              (next['items'] as List).first['title'] = 'Gallery';
              return http.Response(jsonEncode(next), 200);
            }
            rev = 3; // Another editor changed the same stop.
            return http.Response('{}', 409);
          default:
            fail('Unexpected endpoint');
        }
      },
    );
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, '$origin/#pappus-invite=$token');
    await tester.pump();
    await tester.enterText(fields.last, 'Sam');
    await tester.tap(find.text(labels.joinPlan));
    await tester.pumpAndSettle();
    expect(find.text(labels.accessTitle), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextButton),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.widgetWithText(ListTile, 'Museum');
    expect(tester.widget<ListTile>(row).onTap, isNull);
    expect(find.text(labels.addPlace), findsNothing);
    rev = 2;
    await tester.tap(find.byTooltip(labels.connectionRetry));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(row).onTap, isNotNull);
    expect(find.text(labels.addPlace), findsOneWidget);

    await tester.tap(find.text('Museum'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Gallery');
    await tester.tap(find.text(labels.save));
    await tester.pumpAndSettle();
    expect(changes, [
      {
        'rev': 2,
        'op': 'edit',
        'id': 'stop',
        'baseItem': {
          'title': 'Museum',
          'day': 1,
          'time': '10:00',
          'location': '',
        },
        'item': {'title': 'Gallery', 'day': 1, 'time': '10:00', 'location': ''},
      },
    ]);
    expect(find.text('Park'), findsOneWidget);
    expect(find.textContaining(labels.liveConflict), findsOneWidget);
    expect(find.text(labels.draftLabel), findsOneWidget);
    final draft = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(draft.data, contains('Gallery'));

    expect(find.textContaining('${labels.lastEditor} · Alex'), findsOneWidget);
    await tester.tap(find.text(labels.draftLabel));
    await tester.pumpAndSettle();
    expect(find.textContaining('${labels.currentStop} · Park'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    await tester.tap(find.text(labels.save));
    await tester.pumpAndSettle();
    final retry = changes.last as Map;
    expect(retry['rev'], 3);
    expect(retry['baseItem']['title'], 'Park');
    expect(retry['item']['title'], 'Gallery');
    expect(find.text(labels.draftLabel), findsNothing);

    final beforeDispose = reads;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 8));
    expect(reads, beforeDispose);
  });
}
