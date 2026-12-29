// Run from the repository root after flutter pub get.
// Exercise the exact Dart client and HTTP handler on a disposable loopback port.
import 'dart:convert';
import 'dart:io';

import 'package:travelplanner/features/collaboration/collaboration_api.dart';

const _key = 'ephemeral-local-test-key-only';

void _check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<void> _reject(Future<Object?> request, int status) async {
  try {
    await request;
  } on CollaborationError catch (error) {
    if (error.status == status) return;
    rethrow;
  }
  throw StateError('Expected a rejection with HTTP $status.');
}

Future<void> main() async {
  final storage = await Directory.systemTemp.createTemp('pappus-collab-');
  Process? service;
  try {
    final process = await Process.start(
      'python3',
      ['-B', 'server/collab.py', '--port', '0', '--db', '${storage.path}/db'],
      environment: {'PAPPUS_CREATE_KEY': _key, 'PAPPUS_ORIGINS': ''},
    );
    service = process;
    process.stderr.listen(stderr.add);
    final ready = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 15));
    final uri = Uri.parse(ready.split(' ').last);
    _check(uri.host == '127.0.0.1' && uri.port > 0, 'Expected loopback.');
    final a = CollaborationApi(uri);
    final b = CollaborationApi(uri);
    try {
      await _exercise(a, b);
    } finally {
      a.close();
      b.close();
    }
  } finally {
    if (service != null) {
      service.kill();
      await service.exitCode;
    }
    await storage.delete(recursive: true);
  }
  stdout.writeln('Two live Pappus clients passed the shared-trip lifecycle.');
}

Future<void> _exercise(CollaborationApi a, CollaborationApi b) async {
  const stop = PlanEntry(day: 1, title: '三峽老街', time: '10:00');
  final owner = await a.create(_key, '甲', '小旅行', [stop]);
  final invite = CollaborationApi.parseInvite(
    await a.invite(owner.token, 'viewer'),
  );
  final guest = await b.join(invite.token, '乙');
  _check(guest.state.role == 'viewer', 'Incorrect initial access.');
  await _reject(b.join(invite.token, '丙'), 401);
  final plan = (await a.fetch(owner.token, since: owner.state.rev))!;
  _check(plan.members.length == 2, 'Membership did not propagate.');
  final change = {
    'op': 'edit',
    'id': plan.items.single.id,
    'baseItem': stop.toJson(),
    'item': {...stop.toJson(), 'time': '11:30'},
  };
  await _reject(b.change(guest.token, plan.rev, change), 403);
  final upgraded = (await a.change(owner.token, plan.rev, {
    'op': 'role',
    'id': guest.state.me,
    'role': 'editor',
  }))!;
  final access = CollaborationApi.parseAccess(b.accessLink(guest.token));
  final current = (await b.fetch(access.token, since: plan.rev))!;
  _check(current.role == 'editor', 'Promotion did not propagate.');
  final saved = (await b.change(guest.token, current.rev, change))!;
  await _reject(
    a.change(owner.token, upgraded.rev, {
      'op': 'delete',
      'id': plan.items.single.id,
    }),
    409,
  );
  final synced = (await a.fetch(owner.token, since: upgraded.rev))!;
  _check(
    synced.rev == saved.rev &&
        synced.lastEdit?.name == '乙' &&
        synced.lastEdit?.at.isUtc == true &&
        synced.items.single.time == '11:30' &&
        synced.items.single.title == stop.title,
    'Stale delete overwrote an edit or UTF-8 did not round-trip.',
  );
  _check(
    await b.fetch(access.token, since: synced.rev) == null,
    'Expected 204.',
  );
  final alone = (await a.change(owner.token, synced.rev, {
    'op': 'remove',
    'id': guest.state.me,
  }))!;
  await _reject(b.fetch(access.token), 401);
  await _reject(b.change(access.token, alone.rev, change), 401);
  await a.change(owner.token, alone.rev, {'op': 'close'});
  await _reject(a.fetch(owner.token), 401);
}
