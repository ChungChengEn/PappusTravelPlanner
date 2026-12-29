part of 'collaboration_screen.dart';

class _SharedPlanScreen extends ConsumerStatefulWidget {
  const _SharedPlanScreen({
    required this.server,
    required this.session,
    required this.firstVisit,
    required this.start,
    required this.room,
    required this.scope,
    required this.linkFailed,
  });

  final Uri server;
  final CollabSession session;
  final bool firstVisit;
  final DateTime? start;
  final Room room;
  final String scope;
  final bool linkFailed;

  @override
  ConsumerState<_SharedPlanScreen> createState() => _SharedPlanState();
}

class _SharedPlanState extends ConsumerState<_SharedPlanScreen> {
  late final CollaborationApi _api;
  late SharedPlan _plan = widget.session.state;
  late final Timer _timer;
  String get _token => widget.session.token;
  bool _writing = false;
  // A write invalidates pending reads even if its acknowledgement is lost.
  int _epoch = 0;
  int? _reading;
  bool _offline = false;
  bool _lost = false;
  bool _membersOpen = false;
  final _drafts = <String, PlanEntry>{};
  late Room _room = widget.room;
  bool get _active =>
      mounted &&
      ref.read(activeDbPathProvider) == widget.scope &&
      ref.read(roomBookProvider).value?.rooms[_room.id]?.token == _token;
  Future<void> _forget() async {
    if (_active) await ref.read(roomBookProvider.notifier).forget(_room.id);
  }

  String? _notice;

  @override
  void initState() {
    super.initState();
    _api = ref.read(collaborationClientProvider)(widget.server);
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          ModalRoute.of(context)?.isCurrent == true) {
        _refresh();
      }
    });
    if (widget.firstVisit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _access();
      });
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _api.close();
    super.dispose();
  }

  void _access() => _showLink(context, _api.accessLink(_token));

  void _end() {
    _timer.cancel();
    unawaited(_forget());
    setState(() => _lost = true);
  }

  Future<void> _refresh() async {
    if (!_active || _lost || _reading == _epoch || _writing) return;
    final generation = _epoch;
    _reading = generation;
    final l = AppLocalizations.of(context);
    final rev = _plan.rev;
    try {
      final next = await _api.fetch(_token, since: rev);
      // A response that predates a successful write must not rewind the room.
      if (!_active || _lost || _writing || generation != _epoch) return;
      if (next != null &&
          (next.id != _plan.id || next.me != _plan.me || next.rev < rev)) {
        throw const CollaborationError(-1);
      }
      if (next != null && next.rev > rev) {
        final previous = _plan.members.map((m) => m.id).toSet();
        final joined = next.members
            .where((m) => !previous.contains(m.id))
            .map((m) => m.name);
        setState(() {
          _notice = next.role != _plan.role
              ? l.changeRole
              : joined.isNotEmpty
              ? '${l.liveJoined} · ${joined.join(', ')}'
              : l.liveUpdated;
          _plan = next;
          _offline = false;
        });
      } else if (_offline) {
        setState(() => _offline = false);
      }
    } catch (error) {
      if (!mounted || _lost || generation != _epoch || _writing) return;
      if (error is CollaborationError && error.status == 401) {
        _end();
      } else {
        setState(() => _offline = true);
      }
    } finally {
      if (_reading == generation) _reading = null;
    }
  }

  Future<void> _change(
    int expected,
    Map<String, Object?> operation, {
    PlanEntry? draft,
  }) async {
    if (!_active || _writing || _lost) return;
    final l = AppLocalizations.of(context);
    _epoch++;
    setState(() => _writing = true);
    var refresh = false;
    try {
      final next = await _api.change(_token, expected, operation);
      if (!mounted || _lost) return;
      if (next == null) {
        _timer.cancel();
        await _forget();
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context);
        }
        return;
      }
      if (next.id != _plan.id || next.me != _plan.me || next.rev < _plan.rev) {
        throw const CollaborationError(-1);
      }
      setState(() {
        _plan = next;
        _offline = false;
        _notice = l.liveUpdated;
        if (draft != null) _drafts.remove(draft.id);
      });
    } catch (error) {
      if (!mounted) return;
      final code = error is CollaborationError ? error.status : 0;
      if (draft != null) _drafts[draft.id] = draft;
      if (code == 401) {
        _end();
        return;
      }
      refresh = code == 409 || code == 403;
      setState(() {
        _offline = !refresh && code != 400 && code != 422 && code != 413;
        _notice = refresh ? l.liveConflict : l.invalidFields;
      });
    } finally {
      if (mounted) setState(() => _writing = false);
    }
    if (refresh && mounted) {
      await _refresh();
      if (mounted && !_lost) setState(() => _notice = l.liveConflict);
    }
  }

  Future<void> _invite(String role) async {
    final l = AppLocalizations.of(context);
    _epoch++;
    setState(() => _writing = true);
    try {
      final link = await _api.invite(_token, role);
      if (mounted && _active && ModalRoute.of(context)?.isCurrent == true) {
        await _showLink(context, link, role: role);
      }
    } catch (error) {
      if (!mounted) return;
      if (error is CollaborationError && error.status == 401) {
        _end();
      } else {
        setState(() {
          _offline = true;
          _notice = l.liveOffline;
        });
      }
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _edit({PlanEntry? old, PlanEntry? proposed}) async {
    final rev = _plan.rev;
    final draft = proposed ?? _drafts[old?.id ?? ''];
    final entry = await _editStop(
      context,
      draft ?? old,
      compare: draft == null ? null : old,
      asNew: old == null && draft != null,
    );
    if (entry == null || !_active) return;
    if (draft != null && draft.id != entry.id) _drafts.remove(draft.id);
    await _change(rev, {
      'op': old == null ? 'add' : 'edit',
      if (old != null) 'id': old.id,
      if (old != null) 'baseItem': old.toJson(),
      'item': entry.toJson(),
    }, draft: entry);
  }

  Future<void> _publish(PlanEntry old) async {
    final binding = _room.binding!;
    final localId = binding.localIdFor(old.id);
    final l = AppLocalizations.of(context);
    final repo = ref.read(repositoryProvider);
    _epoch++;
    setState(() => _writing = true);
    late PlanEntry proposed;
    try {
      final trip = await repo.findTrip(binding.tripId);
      if (trip == null || !binding.matches(trip)) throw StateError('Unlinked');
      final item = (await repo.itemsFor(
        trip.id,
      )).firstWhere((e) => e.id == localId);
      if (item.tripId != trip.id ||
          item.kind != ItemKind.place ||
          item.groupId != null ||
          item.alternativeId != null) {
        throw StateError('Protected stop');
      }
      final day = daysBetween(binding.anchor, normalizeDay(item.date)) + 1;
      if (day < 1 || day > 3650) throw StateError('Outside plan');
      final row = projectStop(item, day);
      proposed = PlanEntry(
        id: old.id,
        day: day,
        title: row.title,
        time: row.time,
        location: row.location,
      );
    } catch (_) {
      if (mounted) setState(() => _notice = l.cannotSync);
      return;
    } finally {
      if (mounted) setState(() => _writing = false);
    }
    if (_active) await _edit(old: old, proposed: proposed);
  }

  Future<void> _apply() async {
    final l = AppLocalizations.of(context);
    final plan = _plan;
    final binding = _room.binding!;
    if (!await _confirm(context, l.applyWarning, l.applyToTrip) ||
        !_active ||
        _lost) {
      return;
    }
    if (plan.rev != _plan.rev || _offline) {
      setState(() => _notice = l.liveConflict);
      return;
    }
    _epoch++;
    setState(() => _writing = true);
    try {
      final book = ref.read(roomBookProvider.notifier);
      late Room next;
      final result = await binding.apply(
        ref.read(repositoryProvider),
        plan,
        beforeCommit: (binding) async {
          if (!_active) throw StateError('Trip closed');
          next = _room.link(binding);
          await book.saveBinding(_room, next);
        },
      );
      if (!_active) return;
      _room = next;
      setState(() => _notice = l.applied(result.changed, result.skipped));
    } catch (_) {
      if (mounted) setState(() => _notice = l.cannotSync);
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _saveCopy({bool link = false}) async {
    final l = AppLocalizations.of(context);
    final plan = _plan;
    final start = widget.start ?? DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: start,
      firstDate: DateTime(start.year - 100),
      lastDate: DateTime(start.year + 100),
      helpText: link ? l.linkTrip : l.savePlan,
    );
    if (date == null || !_active || _lost) return;
    _epoch++;
    setState(() => _writing = true);
    try {
      final repo = ref.read(repositoryProvider);
      final id = await savePlanCopy(repo, plan, date);
      if (link && _active) {
        final trip = (await repo.findTrip(id))!;
        final preview = await previewPlan(repo, trip);
        final binding = PlanBinding.create(trip, date, preview.stops, plan);
        if (!_active) return;
        _room = _room.link(binding);
        await ref.read(roomBookProvider.notifier).remember(_room);
      }
      if (mounted) setState(() => _notice = link ? l.tripLinked : l.copySaved);
    } catch (_) {
      if (mounted) setState(() => _notice = l.invalidFields);
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _exit() async {
    final l = AppLocalizations.of(context);
    final owner = _plan.role == 'owner';
    final rev = _plan.rev;
    if (await _confirm(
      context,
      owner ? l.closeWarning : '${l.leavePlan}?',
      owner ? l.closePlan : l.leavePlan,
    )) {
      await _change(rev, {'op': owner ? 'close' : 'leave'});
    }
  }

  Widget _members(AppLocalizations l) {
    final owner = _plan.role == 'owner';
    final rev = _plan.rev;
    return ExpansionTile(
      initiallyExpanded: _membersOpen,
      onExpansionChanged: (value) => _membersOpen = value,
      leading: const Icon(Icons.groups_outlined),
      title: Text('${l.liveMembers} · ${_plan.members.length}'),
      subtitle: Text(l.roleLabel(_plan.role)),
      children: [
        for (final member in _plan.members)
          ListTile(
            title: Text(member.name),
            subtitle: Text(
              '${l.roleLabel(member.role)} · ${member.id.substring(0, member.id.length > 6 ? 6 : member.id.length)}',
            ),
            trailing: owner && member.id != _plan.me
                ? PopupMenuButton<String>(
                    enabled: !_writing && !_offline,
                    onSelected: (choice) async {
                      if (choice == 'remove' &&
                          !await _confirm(
                            context,
                            '${l.trackRemove} ${member.name}?',
                            l.trackRemove,
                          )) {
                        return;
                      }
                      await _change(rev, {
                        'op': choice == 'remove' ? 'remove' : 'role',
                        'id': member.id,
                        if (choice != 'remove') 'role': choice,
                      });
                    },
                    itemBuilder: (_) => [
                      for (final role in ['editor', 'viewer'])
                        if (member.role != role)
                          PopupMenuItem(
                            value: role,
                            child: Text(l.roleLabel(role)),
                          ),
                      PopupMenuItem(
                        value: 'remove',
                        child: Text(l.trackRemove),
                      ),
                    ],
                  )
                : null,
          ),
      ],
    );
  }

  Widget _stop(int index, AppLocalizations l) {
    final rows = _plan.items;
    final row = rows[index];
    final first = index == 0 || rows[index - 1].day != row.day;
    final last = index + 1 == rows.length || rows[index + 1].day != row.day;
    final rev = _plan.rev;
    final editable = _plan.role != 'viewer' && !_writing && !_offline;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (first)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              '${l.fieldDay} ${row.day}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ListTile(
          leading: Text(row.time.isEmpty ? '—' : row.time),
          title: Text(row.title),
          subtitle: row.location.isEmpty ? null : Text(row.location),
          onTap: editable ? () => _edit(old: row) : null,
          trailing: !editable
              ? null
              : PopupMenuButton<String>(
                  onSelected: (op) async {
                    if (op == 'publish') {
                      await _publish(row);
                    } else if (op == 'delete') {
                      if (await _confirm(context, l.stopDelete, l.delete)) {
                        await _change(rev, {'op': 'delete', 'id': row.id});
                      }
                    } else {
                      final anchor = op == 'up' ? index - 1 : index + 2;
                      await _change(rev, {
                        'op': 'move',
                        'id': row.id,
                        'before':
                            anchor < rows.length && rows[anchor].day == row.day
                            ? rows[anchor].id
                            : null,
                      });
                    }
                  },
                  itemBuilder: (_) => [
                    if (_room.binding?.localIdFor(row.id) != null &&
                        !_drafts.containsKey(row.id))
                      PopupMenuItem(
                        value: 'publish',
                        child: Text(l.useLocalStop),
                      ),
                    if (!first)
                      PopupMenuItem(value: 'up', child: Text(l.moveEarlier)),
                    if (!last)
                      PopupMenuItem(value: 'down', child: Text(l.moveLater)),
                    PopupMenuItem(value: 'delete', child: Text(l.delete)),
                  ],
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scope = ref.watch(activeDbPathProvider);
    final book = ref.watch(roomBookProvider);
    final warning = book.value?.warning == true;
    if (_lost ||
        scope != widget.scope ||
        book.value?.rooms[_room.id]?.token != _token) {
      return Scaffold(
        appBar: AppBar(title: Text(l.sharedTrips)),
        body: ListView(
          children: [
            Text(l.accessEnded),
            if (warning) Text(l.sessionWarning),
            if (scope == widget.scope)
              for (final draft in _drafts.values)
                SelectableText('${draft.title} · ${_details(l, draft)}'),
          ],
        ),
      );
    }
    final owner = _plan.role == 'owner';
    final editable = _plan.role != 'viewer' && !_writing && !_offline;
    return PopScope(
      canPop: !_writing,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_plan.title),
          actions: [
            IconButton(
              tooltip: l.connectionRetry,
              icon: const Icon(Icons.refresh),
              onPressed: _writing ? null : _refresh,
            ),
            PopupMenuButton<String>(
              enabled: !_writing,
              onSelected: (action) {
                switch (action) {
                  case 'link':
                    _saveCopy(link: true);
                  case 'copy':
                    _saveCopy();
                  case 'access':
                    _access();
                  case 'exit':
                    _exit();
                }
              },
              itemBuilder: (_) => [
                if (_room.binding == null)
                  PopupMenuItem(value: 'link', child: Text(l.linkTrip)),
                PopupMenuItem(value: 'copy', child: Text(l.savePlan)),
                PopupMenuItem(value: 'access', child: Text(l.accessTitle)),
                PopupMenuItem(
                  value: 'exit',
                  enabled: !_offline,
                  child: Text(owner ? l.closePlan : l.leavePlan),
                ),
              ],
            ),
          ],
        ),
        floatingActionButton: editable
            ? FloatingActionButton.extended(
                onPressed: () => _edit(),
                label: Text(l.addPlace),
                icon: const Icon(Icons.add),
              )
            : null,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 96),
                itemCount: _plan.items.length + 1,
                itemBuilder: (context, i) {
                  if (i > 0) return _stop(i - 1, l);
                  final edit = _plan.lastEdit;
                  final at = edit?.at.toLocal();
                  final material = MaterialLocalizations.of(context);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_writing) const LinearProgressIndicator(),
                      if (warning) Text(l.sessionWarning),
                      if (widget.linkFailed && _room.binding == null)
                        Text(l.cannotSync),
                      if (_room.binding != null)
                        ListTile(
                          leading: const Icon(Icons.download_outlined),
                          title: Text(l.applyToTrip),
                          onTap: _writing || _offline ? null : _apply,
                        ),
                      _members(l),
                      if (owner)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: PopupMenuButton<String>(
                            enabled: editable,
                            onSelected: _invite,
                            itemBuilder: (_) => [
                              for (final role in ['viewer', 'editor'])
                                PopupMenuItem(
                                  value: role,
                                  child: Text(l.roleLabel(role)),
                                ),
                            ],
                            child: ListTile(
                              enabled: editable,
                              leading: const Icon(Icons.person_add_outlined),
                              title: Text(l.inviteMember),
                            ),
                          ),
                        ),
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          _offline
                              ? l.liveOffline
                              : '${_notice ?? widget.server.host} · v${_plan.rev}',
                        ),
                      ),
                      if (edit != null && at != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Text(
                            '${l.lastEditor} · ${edit.name} · ${material.formatShortDate(at)} ${material.formatTimeOfDay(TimeOfDay.fromDateTime(at))}',
                          ),
                        ),
                      for (final draft in _drafts.values)
                        ListTile(
                          onTap: !editable
                              ? null
                              : () => _edit(
                                  old: _plan.items
                                      .where((e) => e.id == draft.id)
                                      .firstOrNull,
                                  proposed: draft,
                                ),
                          title: Text(l.draftLabel),
                          subtitle: SelectableText(
                            '${draft.title} · ${_details(l, draft)}',
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                setState(() => _drafts.remove(draft.id)),
                          ),
                        ),
                      if (_plan.items.isEmpty) Center(child: Text(l.emptyPlan)),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
