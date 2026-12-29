import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:travelplanner/features/collaboration/collaboration_api.dart';

final _host = Uri.parse('https://travel.example:9443');
final _invite = 'i' * 43;
final _member = 'm' * 43;
final _key = 'k' * 24;
const _item = PlanEntry(
  id: 'local-id',
  day: 2,
  time: '09:30',
  title: '大學',
  location: '三峽',
);

Map<String, Object> _state() => {
  'id': 'trip',
  'title': '台北',
  'rev': 2,
  'me': 'a',
  'members': [
    {'id': 'a', 'name': '甲', 'role': 'owner'},
  ],
  'items': [
    {'id': 'shared-id', ..._item.toJson()},
  ],
};

http.Response _json(Object value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

CollaborationApi _api(MockClientHandler handler) {
  final api = CollaborationApi(_host, client: MockClient(handler));
  addTearDown(api.close);
  return api;
}

Matcher _error(int status) => throwsA(
  isA<CollaborationError>().having((e) => e.status, 'status', status),
);

void main() {
  test('accepts only HTTPS origins and HTTP loopback development servers', () {
    for (final origin in [
      'https://travel.example:9443',
      'http://localhost:8000',
      'http://127.0.0.1',
      'http://[::1]:8080',
    ]) {
      expect(CollaborationApi.parseServer('$origin/').origin, origin);
    }
    for (final input in [
      'http://travel.example',
      'http://localhost.evil.example',
      'https://user@travel.example',
      'https://@travel.example',
      'https://travel.example:70000',
      'https://travel.example/path/..',
      'https://travel.example?x=1',
      'https://travel.example#fragment',
      'file:///tmp/plan',
    ]) {
      expect(() => CollaborationApi.parseServer(input), throwsFormatException);
    }
  });

  test('invites and private access links cannot be interchanged', () {
    final api = _api((_) async => fail('Parsing must never contact a server'));
    final invite = api.inviteLink(_invite);
    final access = api.accessLink(_member);
    expect(invite, '$_host/#pappus-invite=$_invite');
    expect(access, '$_host/#pappus-access=$_member');
    final invitation = CollaborationApi.parseInvite(invite);
    expect(invitation, (server: _host, token: _invite));
    final owner = CollaborationApi.parseAccess(access);
    expect(owner, (server: _host, token: _member));
    expect(() => CollaborationApi.parseInvite(access), throwsFormatException);
    expect(() => CollaborationApi.parseAccess(invite), throwsFormatException);
    expect(
      () => CollaborationApi.parseInvite('${invite}x'),
      throwsFormatException,
    );
  });

  test('create, issue and redeem use distinct credentials and UTF-8', () async {
    final api = _api((request) async {
      expect(request.method, 'POST');
      expect(request.followRedirects, isFalse);
      expect(request.url.origin, _host.origin);
      expect(request.url.hasQuery || request.url.hasFragment, isFalse);
      final body = jsonDecode(utf8.decode(request.bodyBytes));
      final auth = request.headers['Authorization'];
      switch (request.url.path) {
        case '/v1/create':
          expect(auth, 'Bearer $_key');
          expect(body, {
            'name': '甲',
            'title': '台北',
            'items': [
              {'day': 2, 'title': '大學', 'time': '09:30', 'location': '三峽'},
            ],
          });
          return _json({'token': _member, 'state': _state()}, 201);
        case '/v1/invite':
          expect(auth, 'Bearer $_member');
          expect(body, {'role': 'viewer'});
          return _json({'token': _invite});
        case '/v1/join':
          expect(auth, 'Bearer $_invite');
          expect(body, {'name': '乙'});
          return _json({'token': _member, 'state': _state()});
        default:
          fail('Unexpected endpoint');
      }
    });
    final session = await api.create(_key, '甲', '台北', [_item]);
    expect(session.state.role, 'owner');
    expect(session.state.items.single.id, 'shared-id');
    expect(session.state.items.single.location, '三峽');
    final link = await api.invite(session.token, 'viewer');
    final invitation = CollaborationApi.parseInvite(link);
    final joined = await api.join(invitation.token, '乙');
    expect(joined.state.title, '台北');
  });

  test('polling detects no changes and keeps HTTP conflicts visible', () async {
    final api = _api((request) async {
      expect(request.headers['Authorization'], 'Bearer $_member');
      if (request.method == 'GET') {
        expect(request.url.path, '/v1/state');
        if (!request.url.hasQuery) return _json(_state());
        expect(request.url.queryParameters, {'since': '2'});
        return http.Response('', 204);
      }
      expect(request.url.path, '/v1/change');
      final data = jsonDecode(request.body);
      if (data['op'] == 'leave') return _json({});
      expect(data, {'op': 'delete', 'id': 'shared-id', 'rev': 2});
      return _json({'error': 'conflict'}, 409);
    });
    expect((await api.fetch(_member))!.rev, 2);
    expect(await api.fetch(_member, since: 2), isNull);
    await expectLater(
      api.change(_member, 2, {'op': 'delete', 'id': 'shared-id', 'rev': 9}),
      _error(409),
    );
    expect(await api.change(_member, 3, {'op': 'leave'}), isNull);
  });

  test('never displays an echoed member credential as an invitation', () async {
    final api = _api((_) async => _json({'token': _member}));
    await expectLater(api.invite(_member, 'editor'), _error(-1));
  });

  test('rejects invalid credentials without sending a request', () async {
    final api = _api(
      (_) async => fail('Malformed credentials left the device'),
    );
    await expectLater(api.create('short', 'A', 'Trip', []), _error(-1));
    await expectLater(api.join('not-an-invite', 'A'), _error(-1));
    await expectLater(api.fetch('$_member\r\n'), _error(-1));
  });

  test('rejects malformed remote responses before using them', () async {
    final invalid = [
      http.Response('not JSON', 200),
      _json({}),
      _json({..._state(), 'me': 'missing'}),
      _json({..._state(), 'title': '😄' * 61}),
      _json({
        ..._state(),
        'items': [false],
      }),
      _json({
        ..._state(),
        'items': [
          {'id': 'x', ..._item.toJson(), 'time': '24:00'},
        ],
      }),
    ];
    final api = _api((_) async => invalid.removeAt(0));
    while (invalid.isNotEmpty) {
      await expectLater(api.fetch(_member, since: 1), _error(-1));
    }
  });

  test('does not follow redirects and normalizes transport errors', () async {
    final api = _api((request) async {
      expect(request.followRedirects, isFalse);
      if (request.url.hasQuery) throw http.ClientException('unreachable');
      const headers = {'location': 'https://other.test'};
      return http.Response('', 302, headers: headers);
    });
    await expectLater(api.fetch(_member), _error(302));
    await expectLater(api.fetch(_member, since: 1), _error(0));
  });
}
