import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../../core/format/civil_date.dart';
import '../../core/providers.dart';
import '../../data/database/app_database.dart' show Trip;
import '../../data/database/tables.dart' show ItemKind;
import '../../l10n/app_localizations.dart';
import 'collaboration_api.dart';
import 'labels.dart';
import 'plan_binding.dart';
import 'plan_snapshot.dart';
import 'room_book.dart';

part 'collaboration_dialogs.dart';
part 'shared_plan_screen.dart';

final collaborationClientProvider = Provider<CollaborationApi Function(Uri)>(
  (ref) =>
      (server) => CollaborationApi(server),
);

/// A linked trip can reopen its own room without publishing a second copy.
class LinkedPlanTile extends ConsumerWidget {
  const LinkedPlanTile({super.key, required this.trip});

  final Trip trip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(roomBookProvider);
    if (book.isLoading) return const SizedBox.shrink();
    final room = book.value?.linked(trip);
    if (room == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    return ListTile(
      leading: const Icon(Icons.groups_outlined),
      title: Text(l.sharedTrips),
      subtitle: Text('${room.name} · ${room.id.$1.origin}'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => openCollaboration(context, source: trip, resume: true),
    );
  }
}

void openCollaboration(
  BuildContext context, {
  Trip? source,
  String? invite,
  bool resume = false,
}) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          CollaborationScreen(source: source, invite: invite, resume: resume),
    ),
  );
}

class CollaborationScreen extends ConsumerStatefulWidget {
  const CollaborationScreen({
    super.key,
    this.source,
    this.invite,
    this.resume = false,
  });

  final Trip? source;
  final String? invite;
  final bool resume;

  @override
  ConsumerState<CollaborationScreen> createState() => _CollaborationState();
}

class _CollaborationState extends ConsumerState<CollaborationScreen> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _key = TextEditingController();
  final _skip = <int>{};
  PlanPreview? _previewData;
  bool _busy = false;
  bool _loadFailed = false;
  String? _error;
  late final String _scope;
  bool get _active => mounted && ref.read(activeDbPathProvider) == _scope;

  @override
  void initState() {
    super.initState();
    _scope = ref.read(activeDbPathProvider);
    final source = widget.source;
    final invite = widget.invite;
    if (invite != null) {
      CollaborationApi.parseInvite(invite);
      _address.text = invite;
    }
    if (source == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!_active) return;
      final book = await ref.read(roomBookProvider.future);
      if (!_active) return;
      final linked = book.linked(source);
      if (linked == null) {
        await _preview(source);
      } else if (widget.resume) {
        await _connect(saved: linked);
      }
    });
  }

  Future<void> _preview(Trip source) async {
    try {
      final entries = await previewPlan(ref.read(repositoryProvider), source);
      if (mounted) setState(() => _previewData = entries);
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

  Future<void> _connect({Room? saved}) async {
    final savedToken = saved?.token;
    if (_busy || !_active) return;
    final l = AppLocalizations.of(context);
    final source = widget.source;
    final server = saved?.id.$1 ?? _origin();
    final scope = _scope;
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
    var connected = false;
    final selected = <SelectedStop>[];
    if (creating) {
      for (final (i, stop) in _previewData!.stops.indexed) {
        if (!_skip.contains(i)) selected.add(stop);
      }
    }
    try {
      if (savedToken != null || (source == null && _access)) {
        final token =
            savedToken ?? CollaborationApi.parseAccess(_address.text).token;
        session = CollabSession(token: token, state: (await api.fetch(token))!);
        if (saved != null &&
            saved.id != (server, session.state.id, session.state.me)) {
          throw const CollaborationError(-1);
        }
      } else if (source != null) {
        session = await api.create(_key.text, name, source.title, [
          for (final stop in selected) stop.entry,
        ]);
      } else {
        final invite = CollaborationApi.parseInvite(_address.text);
        session = await api.join(invite.token, name);
      }
      connected = true;
    } on CollaborationError catch (error) {
      if (!mounted) return;
      if (saved != null &&
          error.status == 401 &&
          scope == ref.read(activeDbPathProvider)) {
        await ref.read(roomBookProvider.notifier).forget(saved.id);
        if (!mounted) return;
        if (source != null) await _preview(source);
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
      if (!connected && mounted) setState(() => _busy = false);
    }
    if (!mounted || scope != ref.read(activeDbPathProvider)) return;
    _key.clear();
    _address.clear();
    final state = session.state;
    final id = (server, state.id, state.me);
    final existing = ref.read(roomBookProvider).requireValue.rooms[id];
    PlanBinding? binding = existing?.binding;
    if (creating) {
      try {
        binding = PlanBinding.create(
          source,
          _previewData!.anchor,
          selected,
          state,
        );
      } catch (_) {
        // A nonconforming server must not bind arbitrary rows to this trip.
        // Still show the owner their recovery link.
        binding = null;
      }
    }
    final room = Room(
      id,
      session.token,
      state.title,
      state.members.firstWhere((m) => m.id == state.me).name,
      binding,
    );
    await ref.read(roomBookProvider.notifier).remember(room);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!_active || ModalRoute.of(context)?.isCurrent != true) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => _SharedPlanScreen(
        server: server,
        session: session,
        firstVisit: savedToken == null && !restoring,
        start: binding?.anchor ?? source?.startDate,
        room: room,
        scope: scope,
        linkFailed: creating && binding == null,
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
    if (ref.watch(activeDbPathProvider) != _scope) {
      return Scaffold(
        appBar: AppBar(title: Text(l.sharedTrips)),
        body: Text(l.accessEnded),
      );
    }
    final entries = _previewData?.stops;
    final origin = _origin();
    final book = ref.watch(roomBookProvider);
    final linked = source == null || book.isLoading
        ? null
        : book.value?.linked(source);
    final rooms = book.isLoading || widget.invite != null
        ? const <RoomId, Room>{}
        : book.value?.rooms ?? {};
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
                  if (book.isLoading) const LinearProgressIndicator(),
                  if (book.hasError || book.value?.warning == true)
                    Text(l.sessionWarning),
                  for (final entry in rooms.entries)
                    if (!creating || entry.value == linked)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.groups_outlined),
                        title: Text(entry.value.title),
                        subtitle: Text(
                          '${entry.value.name} · ${entry.key.$1.origin}',
                        ),
                        onTap: _busy
                            ? null
                            : () => _connect(saved: entry.value),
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
                                  if (forget && _active) {
                                    await ref
                                        .read(roomBookProvider.notifier)
                                        .forget(entry.key);
                                    if (_active && source != null) {
                                      await _preview(source);
                                    }
                                  }
                                },
                        ),
                      ),
                  if (linked == null) ...[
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
                      readOnly: widget.invite != null,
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
                        for (final (i, stop) in entries.indexed)
                          CheckboxListTile(
                            value: !_skip.contains(i),
                            title: Text(stop.entry.title),
                            subtitle: Text(_details(l, stop.entry)),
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
                    const SizedBox(height: 16),
                    if (_busy) const LinearProgressIndicator(),
                    FilledButton(
                      onPressed:
                          _busy ||
                              book.isLoading ||
                              !book.hasValue ||
                              (creating && entries == null)
                          ? null
                          : () => _connect(),
                      child: Text(
                        creating
                            ? l.shareLive
                            : (_access ? l.resumePlan : l.joinPlan),
                      ),
                    ),
                  ],
                  if (_error != null) Text(_error!),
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
