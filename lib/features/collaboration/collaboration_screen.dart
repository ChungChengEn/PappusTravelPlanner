import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../../core/providers.dart';
import '../../data/database/app_database.dart' show Trip;
import '../../l10n/app_localizations.dart';
import 'collaboration_api.dart';
import 'labels.dart';
import 'plan_snapshot.dart';

part 'collaboration_dialogs.dart';
part 'shared_plan_screen.dart';

final collaborationClientProvider = Provider<CollaborationApi Function(Uri)>(
  (ref) =>
      (server) => CollaborationApi(server),
);

typedef _Shortcut = ({String token, String title, String name});

/// No credentials are written to SQLite, preferences, the route or a .tpt file.
/// Switching databases invalidates these shortcuts.
final _rooms = Provider<Map<(Uri, String, String), _Shortcut>>((ref) {
  ref.watch(repositoryProvider);
  return {};
});

void openCollaboration(BuildContext context, {Trip? source}) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CollaborationScreen(source: source),
    ),
  );
}

class CollaborationScreen extends ConsumerStatefulWidget {
  const CollaborationScreen({super.key, this.source});

  final Trip? source;

  @override
  ConsumerState<CollaborationScreen> createState() => _CollaborationState();
}

class _CollaborationState extends ConsumerState<CollaborationScreen> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _key = TextEditingController();
  final _skip = <int>{};
  List<PlanEntry>? _entries;
  bool _busy = false;
  bool _loadFailed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final source = widget.source;
    if (source != null) _preview(source);
  }

  Future<void> _preview(Trip source) async {
    try {
      final entries = await snapshotEntries(
        ref.read(repositoryProvider),
        source,
      );
      if (mounted) setState(() => _entries = entries);
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _key.dispose();
    _name.dispose();
    super.dispose();
  }

  bool get _access => _address.text.contains('#pappus-access=');

  Uri? _origin() {
    try {
      if (widget.source != null) {
        return CollaborationApi.parseServer(_address.text);
      }
      return _access
          ? CollaborationApi.parseAccess(_address.text).server
          : CollaborationApi.parseInvite(_address.text).server;
    } on FormatException {
      return null;
    }
  }

  Future<void> _connect({Uri? savedServer, String? savedToken}) async {
    if (_busy) return;
    final l = AppLocalizations.of(context);
    final source = widget.source;
    final server = savedServer ?? _origin();
    final name = _name.text.trim();
    final creating = source != null && savedToken == null;
    final restoring = !creating && _access;
    if (server == null ||
        (savedToken == null && (creating || !_access) && name.isEmpty) ||
        (creating && !RegExp(r'^[!-~]{24,512}$').hasMatch(_key.text))) {
      setState(() => _error = l.invalidLink);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = ref.read(collaborationClientProvider)(server);
    late final CollabSession session;
    try {
      if (savedToken != null || (source == null && _access)) {
        final token =
            savedToken ?? CollaborationApi.parseAccess(_address.text).token;
        session = CollabSession(token: token, state: (await api.fetch(token))!);
      } else if (source != null) {
        final entries = _entries!;
        session = await api.create(_key.text, name, source.title, [
          for (var i = 0; i < entries.length; i++)
            if (!_skip.contains(i)) entries[i],
        ]);
      } else {
        final invite = CollaborationApi.parseInvite(_address.text);
        session = await api.join(invite.token, name);
      }
    } on CollaborationError catch (error) {
      if (!mounted) return;
      if (savedToken != null && error.status == 401) {
        ref.read(_rooms).removeWhere((_, value) => value.token == savedToken);
      }
      _error = switch (error.status) {
        401 => savedToken == null ? l.badKey : l.accessEnded,
        400 || 413 || 422 => l.invalidFields,
        _ => l.liveOffline,
      };
      return;
    } catch (_) {
      if (mounted) _error = l.liveOffline;
      return;
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    _key.clear();
    _address.clear();
    final state = session.state;
    final id = (server, state.id, state.me);
    final rooms = ref.read(_rooms);
    rooms[id] = (
      token: session.token,
      title: state.title,
      name: state.members.firstWhere((m) => m.id == state.me).name,
    );
    final route = MaterialPageRoute<void>(
      builder: (_) => _SharedPlanScreen(
        server: server,
        session: session,
        firstVisit: savedToken == null && !restoring,
        start: source?.startDate,
        onEnd: () => rooms.remove(id),
      ),
    );
    if (source != null) {
      Navigator.of(context).pushReplacement(route);
    } else {
      await Navigator.of(context).push(route);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final source = widget.source;
    final entries = _entries;
    final origin = _origin();
    final rooms = ref.watch(_rooms);
    final creating = source != null;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text(creating ? l.shareLive : l.sharedTrips)),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  if (!creating)
                    for (final entry in rooms.entries)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.groups_outlined),
                        title: Text(entry.value.title),
                        subtitle: Text(
                          '${entry.value.name} · ${entry.key.$1.origin}',
                        ),
                        onTap: _busy
                            ? null
                            : () => _connect(
                                savedServer: entry.key.$1,
                                savedToken: entry.value.token,
                              ),
                        trailing: IconButton(
                          tooltip: l.forgetSession,
                          icon: const Icon(Icons.close),
                          onPressed: _busy
                              ? null
                              : () async {
                                  final forget = await _confirm(
                                    context,
                                    l.accessHint,
                                    l.forgetSession,
                                  );
                                  if (forget && mounted) {
                                    setState(() => rooms.remove(entry.key));
                                  }
                                },
                        ),
                      ),
                  if (source != null) ...[
                    Text(
                      source.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(l.scopeWarning),
                  ],
                  const SizedBox(height: 16),
                  Text(l.trustOrigin),
                  TextField(
                    controller: _address,
                    enabled: !_busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    obscureText: !creating,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: creating ? l.serverOrigin : l.joinLink,
                      hintText: creating ? 'https://trips.example.org' : null,
                    ),
                    onChanged: (_) => setState(() => _error = null),
                  ),
                  if (origin != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.dns_outlined),
                      title: Text(origin.origin),
                    ),
                  if (creating || !_access)
                    TextField(
                      controller: _name,
                      enabled: !_busy,
                      maxLength: 80,
                      decoration: InputDecoration(labelText: l.collabName),
                    ),
                  if (creating) ...[
                    TextField(
                      controller: _key,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      enabled: !_busy,
                      decoration: InputDecoration(labelText: l.createKey),
                    ),
                    const SizedBox(height: 12),
                    if (_loadFailed)
                      Text(l.invalidFields)
                    else if (entries == null)
                      const LinearProgressIndicator()
                    else
                      for (final (i, entry) in entries.indexed)
                        CheckboxListTile(
                          value: !_skip.contains(i),
                          title: Text(entry.title),
                          subtitle: Text(_details(l, entry)),
                          onChanged: _busy
                              ? null
                              : (checked) {
                                  setState(() {
                                    if (checked == true) {
                                      _skip.remove(i);
                                    } else {
                                      _skip.add(i);
                                    }
                                  });
                                },
                        ),
                  ],
                  if (_error != null) Text(_error!),
                  const SizedBox(height: 16),
                  if (_busy) const LinearProgressIndicator(),
                  FilledButton(
                    onPressed: _busy || (creating && entries == null)
                        ? null
                        : () => _connect(),
                    child: Text(
                      creating
                          ? l.shareLive
                          : (_access ? l.resumePlan : l.joinPlan),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _details(AppLocalizations l, PlanEntry entry) => [
  '${l.fieldDay} ${entry.day}',
  if (entry.time.isNotEmpty) entry.time,
  if (entry.location.isNotEmpty) entry.location,
].join(' · ');
