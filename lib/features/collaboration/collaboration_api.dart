import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Only fields explicitly approved for the shared itinerary go on the wire.
/// The server assigns IDs. Local row IDs never cross the device boundary.
class PlanEntry {
  const PlanEntry({
    this.id = '',
    required this.day,
    required this.title,
    this.time = '',
    this.location = '',
  });

  final String id;
  final int day;
  final String title;
  final String time;
  final String location;

  int? get startMinutes => time.isEmpty
      ? null
      : int.parse(time.substring(0, 2)) * 60 + int.parse(time.substring(3));

  factory PlanEntry.fromJson(Map<String, dynamic> row) {
    final day = row['day'] as int;
    final time = row['time'] as String;
    if (day < 1 || day > 3650 || (time.isNotEmpty && !_time.hasMatch(time))) {
      _invalid();
    }
    return PlanEntry(
      id: _text(row['id']),
      day: day,
      title: _text(row['title']),
      time: time,
      location: _text(row['location'], max: 500, allowEmpty: true),
    );
  }

  Map<String, Object> toJson() => {
    'day': day,
    'title': title,
    'time': time,
    'location': location,
  };
}

class PlanMember {
  const PlanMember({required this.id, required this.name, required this.role});

  final String id;
  final String name;
  final String role;
}

class SharedPlan {
  const SharedPlan({
    required this.id,
    required this.title,
    required this.rev,
    required this.me,
    required this.members,
    required this.items,
    this.lastEdit,
  });

  final String id;
  final String title;
  final int rev;
  final String me;
  final List<PlanMember> members;
  final List<PlanEntry> items;
  final ({String name, DateTime at})? lastEdit;

  String get role => members.firstWhere((m) => m.id == me).role;

  factory SharedPlan.fromJson(Map<String, dynamic> json) {
    final rows = json['items'] as List;
    final people = json['members'] as List;
    final me = _text(json['me']);
    final rev = json['rev'] as int;
    final title = _text(json['title']);
    if (title.length > 120) _invalid();
    if (rows.length > 1000 || people.length > 100 || rev < 0) _invalid();
    final members = [
      for (final m in people.cast<Map<String, dynamic>>())
        PlanMember(
          id: _text(m['id']),
          name: _text(m['name'], max: 80),
          role: _text(m['role']),
        ),
    ];
    const roles = {'owner', 'editor', 'viewer'};
    final ids = members.map((m) => m.id).toSet();
    if (!ids.contains(me) ||
        ids.length != members.length ||
        members.where((m) => m.role == 'owner').length != 1 ||
        members.any((m) => !roles.contains(m.role))) {
      _invalid();
    }

    final items = <PlanEntry>[];
    final seen = <String>{};
    for (final row in rows.cast<Map<String, dynamic>>()) {
      final item = PlanEntry.fromJson(row);
      if (!seen.add(item.id)) _invalid();
      items.add(item);
    }
    final edit = json['lastEdit'] as Map<String, dynamic>?;
    final at = edit == null ? null : DateTime.tryParse(edit['at'] as String);
    if (edit != null && (at == null || !at.isUtc)) _invalid();
    return SharedPlan(
      lastEdit: edit == null
          ? null
          : (name: _text(edit['name'], max: 80), at: at!),
      id: _text(json['id']),
      title: title,
      rev: rev,
      me: me,
      members: members,
      items: items,
    );
  }
}

class CollabSession {
  const CollabSession({required this.token, required this.state});

  final String token;
  final SharedPlan state;
}

/// Status 0 indicates network failure, -1 an invalid response. Do not include
/// server-provided error bodies or credentials in user-visible exceptions.
class CollaborationError implements Exception {
  const CollaborationError(this.status);
  final int status;
}

Never _invalid() => throw const CollaborationError(-1);

final _time = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');
final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');

String _text(Object? value, {int max = 240, bool allowEmpty = false}) {
  if (value is! String ||
      (!allowEmpty && value.trim().isEmpty) ||
      value.runes.length > max) {
    _invalid();
  }
  return value;
}

String _credential(Object? value) {
  if (value is! String || !_token.hasMatch(value)) _invalid();
  return value;
}

class CollaborationApi {
  CollaborationApi(Uri server, {http.Client? client})
    : server = parseServer(server.toString()),
      _client = client ?? http.Client();

  final Uri server;
  final http.Client _client;

  void close() => _client.close();

  static final _origin = RegExp(
    r'^https?://(\[[0-9a-f:.]+\]|[a-z0-9.-]+)(:\d{1,5})?/?$',
    caseSensitive: false,
  );

  static Uri parseServer(String input) {
    final text = input.trim();
    final uri = Uri.tryParse(text);
    const local = {'localhost', '127.0.0.1', '::1'};
    if (uri == null ||
        !_origin.hasMatch(text) ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (uri.scheme != 'https' && !local.contains(uri.host))) {
      throw const FormatException('Invalid collaboration server');
    }
    return Uri.parse(uri.origin);
  }

  // Fragment credentials stay out of URL paths, query strings and HTTP logs.
  static ({Uri server, String token}) _parse(String link, String kind) {
    final parts = link.trim().split('#pappus-$kind=');
    if (parts.length != 2 || !_token.hasMatch(parts.last)) {
      throw const FormatException('Invalid collaboration link');
    }
    return (server: parseServer(parts.first), token: parts.last);
  }

  static ({Uri server, String token}) parseInvite(String link) =>
      _parse(link, 'invite');

  static ({Uri server, String token}) parseAccess(String link) =>
      _parse(link, 'access');

  String inviteLink(String token) =>
      '${server.origin}/#pappus-invite=${_credential(token)}';

  String accessLink(String token) =>
      '${server.origin}/#pappus-access=${_credential(token)}';

  Future<CollabSession> create(
    String createKey,
    String name,
    String title,
    List<PlanEntry> items,
  ) => _request(
    'create',
    createKey,
    _session,
    body: {
      'name': name,
      'title': title,
      'items': items.map((item) => item.toJson()).toList(),
    },
  );

  Future<CollabSession> join(String invitationToken, String name) =>
      _request('join', invitationToken, _session, body: {'name': name});

  static CollabSession _session(Map<String, dynamic> json) => CollabSession(
    token: _credential(json['token']),
    state: SharedPlan.fromJson(json['state'] as Map<String, dynamic>),
  );

  Future<SharedPlan?> fetch(String token, {int? since}) =>
      _request<SharedPlan?>(
        'state',
        token,
        (json) => json.isEmpty ? null : SharedPlan.fromJson(json),
        since: since,
      );

  Future<String> invite(String token, String role) => _request(
    'invite',
    token,
    (json) {
      final invite = _credential(json['token']);
      if (invite == token) _invalid();
      return inviteLink(invite);
    },
    body: {'role': role},
  );

  Future<SharedPlan?> change(
    String token,
    int rev,
    Map<String, Object?> operation,
  ) => _request<SharedPlan?>(
    'change',
    token,
    (json) => json.isEmpty && const {'leave', 'close'}.contains(operation['op'])
        ? null
        : SharedPlan.fromJson(json),
    body: {...operation, 'rev': rev},
  );

  Future<T> _request<T>(
    String endpoint,
    String token,
    T Function(Map<String, dynamic>) decode, {
    Map<String, Object?>? body,
    int? since,
  }) async {
    final uri = server.replace(
      path: '/v1/$endpoint',
      queryParameters: since == null ? null : {'since': '$since'},
    );
    if (endpoint == 'create') {
      if (!RegExp(r'^[!-~]{24,512}$').hasMatch(token)) _invalid();
    } else {
      _credential(token);
    }
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(
            body == null ? 'GET' : 'POST',
            uri,
            abortTrigger: abort.future,
          )
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    try {
      final data = await _send(request).timeout(const Duration(seconds: 15));
      return decode(data);
    } on TimeoutException {
      abort.complete();
      throw const CollaborationError(0);
    } on http.ClientException {
      throw const CollaborationError(0);
    } on FormatException {
      _invalid();
    } on TypeError {
      _invalid();
    }
  }

  Future<Map<String, dynamic>> _send(http.Request request) async {
    final response = await _client.send(request);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 6 * 1024 * 1024) _invalid();
      bytes.add(chunk);
    }
    final status = response.statusCode;
    if (status == 204 && request.url.queryParameters.containsKey('since')) {
      return {};
    }
    if (status != 200 && status != 201) throw CollaborationError(status);
    final result = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (result is! Map<String, dynamic> ||
        (result.isEmpty && request.method == 'GET')) {
      _invalid();
    }
    return result;
  }
}
