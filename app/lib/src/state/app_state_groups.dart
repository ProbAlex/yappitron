// Group chats: creating, inviting, removing, leaving, renaming, and finishing departures (MLS
// Remove commits). Part of [YapApp] (see app_state.dart).
//
// Every entry point that the UI calls runs through [_exclusive], so it never interleaves with the
// log. Code that already runs inside the event queue (`_onEvent`, `_refresh`) calls the plain
// helpers directly: awaiting `_exclusive` from inside the queue would wait on itself.

part of 'app_state.dart';

extension YapAppGroups on YapApp {
  // ------------------------------------------------------------ creating

  /// Start a group with [usernames] (2 to 9 other people) and an optional [name]. Returns its id.
  Future<String> startGroup(List<String> usernames, String name) => _exclusive(() async {
        final peers = {for (final u in usernames) _canonical(u)};
        if (peers.contains(username)) throw ApiException(0, GroupStrings.cannotAddYourself);
        if (peers.length < 2 || peers.length > 9) throw ApiException(0, GroupStrings.needTwoToNine);
        final theirs = <({String deviceId, Uint8List keyPackage})>[];
        for (final p in peers) {
          final kps = await api.takeKeyPackages(p);
          if (kps.isEmpty) throw ApiException(409, GroupStrings.noDeviceReady(p));
          theirs.addAll(kps);
        }
        // My own other devices join too, so they can read and send from the start.
        final mine = await api.takeKeyPackages(username!);
        final all = [...theirs, ...mine];
        final id = newUuid();
        final gid = uuidBytes(id);
        core.convCreate(_device!, gid);
        final added = core.convAddMembers(_device!, gid, [for (final d in all) d.keyPackage]);
        await _saveDevice();
        await api.createGroup(
          id: id,
          members: peers.toList(),
          welcome: added.welcome,
          recipients: [for (final d in all) d.deviceId],
        );
        final me = username!;
        final c = Conversation(
          id: id,
          peer: peers.join(', '),
          state: ConversationState.joined,
          kind: 'group',
          creator: me,
          members: [
            GroupMember(username: me, state: 'joined'),
            for (final p in peers) GroupMember(username: p, state: 'invited'),
          ],
        );
        _convs[id] = c;
        await _saveConvs();
        await _syncMembers(c);
        final trimmed = name.trim();
        if (trimmed.isNotEmpty) await _send(c, ctl: 'meta', data: {'n': trimmed});
        await _send(c, ctl: 'sys', body: GroupStrings.sysCreated(me), data: {'e': 'created'});
        notifyListeners();
        return id;
      });

  // ------------------------------------------------------------ members

  /// Invite one more account. Any joined member may do it. The server refuses with a plain
  /// reason (for example "this person can't be added" or "this group is full").
  Future<void> addMember(Conversation c, String input) => _exclusive(() async {
        _checkGroupOpen(c);
        final who = _canonical(input);
        if (who == username) throw ApiException(0, GroupStrings.cannotAddYourself);
        if (c.members.any((m) => m.username == who && m.active)) {
          throw ApiException(409, GroupStrings.alreadyInGroup(who));
        }
        final theirs = await api.takeKeyPackages(who);
        if (theirs.isEmpty) throw ApiException(409, GroupStrings.noDeviceReady(who));
        final gid = uuidBytes(c.id);
        // The key packages are used once; a retry after a conflict rebuilds the commit from them.
        for (var attempt = 0; attempt < 5; attempt++) {
          await _fetchMissing(c);
          if (c.stale) throw ApiException(0, GroupStrings.readOnlyGroup);
          if (c.pendingCommitHash != null && _device != null) {
            try {
              core.convCommitDiscard(_device!, gid);
            } on CoreException {
              // Already discarded or confirmed.
            }
            c.pendingCommitHash = null;
            await _saveDeviceAndConvs();
          }
          final staged = core.convAddMembersStaged(_device!, gid, [for (final d in theirs) d.keyPackage]);
          c.pendingCommitHash = _commitHash(staged.commit);
          await _saveDeviceAndConvs();
          try {
            final seq = await api.addMember(c.id,
                username: who,
                commit: staged.commit,
                welcome: staged.welcome,
                recipients: [for (final d in theirs) d.deviceId],
                baseSeq: c.lastSeq);
            core.convCommitConfirm(_device!, gid);
            c.pendingCommitHash = null;
            c.sentSeqs.add(seq);
            _advanceOwn(c);
            _setMember(c, who, 'invited');
            await _saveDeviceAndConvs();
            await _send(c, ctl: 'sys', body: GroupStrings.sysAdded(username!, who), data: {'e': 'added', 'u': who});
            _notifyStateChange(mlsChanged: true);
            return;
          } on ApiException catch (e) {
            if (e.status >= 400 && e.status < 500) {
              if (_device != null) {
                try {
                  core.convCommitDiscard(_device!, gid);
                } on CoreException {
                  // Already discarded or group no longer present.
                }
              }
              c.pendingCommitHash = null;
              await _saveDeviceAndConvs();
            }
            if (e.status == 409 && e.message.contains('already')) throw ApiException(409, GroupStrings.alreadyInGroup(who));
            if (e.status == 409 && e.message.contains('changed')) continue;
            rethrow;
          }
        }
        throw ApiException(409, GroupStrings.groupBusy);
      });

  /// Remove [input] from the group (the creator does this; the server enforces it too).
  Future<void> removeMember(Conversation c, String input) => _exclusive(() async {
        _checkGroupOpen(c);
        final who = _canonical(input);
        if (who == username) throw ApiException(0, GroupStrings.cannotAddYourself);
        final removed = await _removeFromGroup(c, who);
        if (removed) {
          _setMember(c, who, 'removed');
          await _send(c, ctl: 'sys', body: GroupStrings.sysRemoved(username!, who), data: {'e': 'removed', 'u': who});
        }
        await _syncMembers(c);
        notifyListeners();
      });

  /// Leave the group. A line says so first (while still a member); then the server marks this
  /// account `left`, and this device forgets the chat.
  Future<void> leaveGroup(Conversation c) => _exclusive(() => _leaveNow(c));

  /// The body of [leaveGroup]. Must run inside the event queue (see [_exclusive]).
  Future<void> _leaveNow(Conversation c) async {
    if (!c.isGroup) throw ApiException(0, GroupStrings.notAGroup);
    final me = username!;
    if (c.state == ConversationState.joined && !c.stale) {
      await _send(c, ctl: 'sys', body: GroupStrings.sysLeft(me), data: {'e': 'left', 'u': me});
    }
    await api.leave(c.id);
    _forgetConversation(c.id);
    await _saveConvs();
    notifyListeners();
  }

  /// Rename the group (or clear the name with an empty string). The name is inside the
  /// encrypted log, never on the server.
  Future<void> renameGroup(Conversation c, String name) => _exclusive(() async {
        _checkGroupOpen(c);
        final n = name.trim();
        if (n.length > 64) throw ApiException(0, 'The name is too long.');
        final me = username!;
        await _send(c, ctl: 'meta', data: {'n': n});
        await _send(c,
            ctl: 'sys',
            body: n.isEmpty ? GroupStrings.sysClearedName(me) : GroupStrings.sysRenamed(me, n),
            data: {'e': 'renamed'});
        notifyListeners();
      });

  // ------------------------------------------------------------ departures

  /// Commit the removal of every account the server shows as `left` or `declined` (a leaver's
  /// MLS leaves stay in the group until a remaining member removes them). Must run inside the
  /// event queue. Quietly does nothing when there is nothing to do.
  Future<void> _finalizeDepartures(Conversation c) async {
    if (!c.isGroup || c.stale || c.state != ConversationState.joined || _device == null) return;
    final gone = [
      for (final m in c.members)
        if ((m.state == 'left' || m.state == 'declined') && m.username != username) m.username,
    ];
    for (final who in gone) {
      try {
        if (await _removeFromGroup(c, who)) _setMember(c, who, 'removed');
      } on CoreException catch (e, st) {
        onBackgroundError?.call(e, st);
      } on ApiException catch (e, st) {
        onBackgroundError?.call(e, st);
      }
      if (c.stale) return;
    }
  }

  /// One Remove commit for every device of [who], staged, posted with `base_seq`, then confirmed.
  /// Returns false when there was nothing to remove (already gone, or another member finished
  /// it first). Must run inside the event queue.
  Future<bool> _removeFromGroup(Conversation c, String who) async {
    final gid = uuidBytes(c.id);
    for (var attempt = 0; attempt < 5; attempt++) {
      await _fetchMissing(c);
      if (c.stale) return false;
      if (c.pendingCommitHash != null && _device != null) {
        try {
          core.convCommitDiscard(_device!, gid);
        } on CoreException {
          // Already discarded or confirmed.
        }
        c.pendingCommitHash = null;
        await _saveDeviceAndConvs();
      }
      final present = core.convRoster(_device!, gid).any((d) => d.identity.split('/').first == who);
      if (!present) return false;
      final commit = core.convRemoveMembersStaged(_device!, gid, ['$who/']);
      c.pendingCommitHash = _commitHash(commit);
      await _saveDeviceAndConvs();
      try {
        final seq = await api.removeMember(c.id, username: who, commit: commit, baseSeq: c.lastSeq);
        core.convCommitConfirm(_device!, gid);
        c.pendingCommitHash = null;
        c.sentSeqs.add(seq);
        _advanceOwn(c);
        await _saveDeviceAndConvs();
        if (calls.session != null) callsOnStateChanged();
        return true;
      } on ApiException catch (e) {
        if (e.status >= 400 && e.status < 500) {
          if (_device != null) {
            try {
              core.convCommitDiscard(_device!, gid);
            } on CoreException {
              // Already discarded or group no longer present.
            }
          }
          c.pendingCommitHash = null;
          await _saveDeviceAndConvs();
        }
        if (e.status == 409 && e.message.contains('already removed')) return false;
        if (e.status == 409 && e.message.contains('changed')) continue;
        rethrow;
      }
    }
    throw ApiException(409, GroupStrings.groupBusy);
  }

  // ------------------------------------------------------------ helpers

  void _checkGroupOpen(Conversation c) {
    if (!c.isGroup) throw ApiException(0, GroupStrings.notAGroup);
    if (c.stale) throw ApiException(0, GroupStrings.readOnlyGroup);
    if (c.state != ConversationState.joined) throw ApiException(0, GroupStrings.acceptFirst);
  }

  void _forgetConversation(String id) {
    final removed = _convs.remove(id);
    _drafts.remove(id)?.timer?.cancel();
    final name = username;
    if (name != null) unawaited(_deleteMessagesFor(name, id, pages: removed?.messagePages));
  }

  void _setMember(Conversation c, String who, String state) {
    final i = c.members.indexWhere((m) => m.username == who);
    final m = GroupMember(username: who, state: state);
    if (i >= 0) {
      c.members[i] = m;
    } else {
      c.members.add(m);
    }
    if (!m.active) c.typers.remove(who);
    c.touch();
  }

  /// Fill kind, creator, members and (for groups) the names of the other people from the
  /// server's view of the conversation.
  void _applyDto(Conversation c, ConversationDto d) {
    c.kind = d.kind;
    c.creator = d.creator;
    c.members = [for (final m in d.members) GroupMember(username: m.username, state: m.state)];
    if (c.isGroup) {
      c.peer = _peerNames(c.members, username);
    } else {
      final other = d.members.where((m) => m.username != username).firstOrNull?.username;
      if (other != null) c.peer = other;
    }
    c.touch();
  }

  /// "ana, bo": the other people who are in the group (or invited), else everyone else.
  String _peerNames(List<GroupMember> members, String? me) {
    final others = members.where((m) => m.username != me).toList();
    final active = others.where((m) => m.active).map((m) => m.username).toList();
    final names = active.isNotEmpty ? active : others.map((m) => m.username).toList();
    return names.isEmpty ? GroupStrings.groupFallback : names.join(', ');
  }

  /// Refresh the member list of [c] from the server (best effort).
  Future<void> _syncMembers(Conversation c) async {
    try {
      final d = (await api.conversations()).where((x) => x.id == c.id).firstOrNull;
      if (d != null) _applyDto(c, d);
    } on ApiException {
      // Offline: the list is refreshed on the next sync.
    }
  }

  /// A `member` event for a group: keep the member list current, finish departures, and handle
  /// this account being removed or its other device leaving. Runs inside the event queue.
  Future<void> _onGroupMember(Conversation c, String who, String state) async {
    if (who == username) {
      if (state == 'left') {
        // Another device of mine left the group: forget it here too.
        _forgetConversation(c.id);
        await _saveConvs();
        notifyListeners();
        return;
      }
      if (state == 'removed') c.stale = true;
      _setMember(c, who, state);
    } else if (who.isNotEmpty) {
      _setMember(c, who, state);
    }
    await _saveConvs();
    notifyListeners();
    if (state == 'left' || state == 'declined') await _finalizeDepartures(c);
    if (state == 'joined' && who.isNotEmpty && who != username) {
      unawaited(_shareOwnAvatarTo(c, force: hasOwnAvatar));
    }
  }

  /// Whether this device is still a member of the group's encryption state. False once a Remove
  /// commit for this device has been applied (see docs/CORE_API.md).
  bool _stillInGroup(Conversation c) {
    try {
      return core.convIsActive(_device!, uuidBytes(c.id));
    } on CoreException {
      return true;
    }
  }
}
