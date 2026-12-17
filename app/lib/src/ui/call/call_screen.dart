// The call itself: the pictures (one remote with a small self view for two people, a grid for
// more, a shared screen with the others in a strip), the controls, and the encryption banner.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../calls/call_media.dart';
import '../../calls/screen_share_support.dart';
import '../../state/app_state.dart';
import '../../state/call_session.dart';
import '../strings/calls.dart';
import '../theme/theme.dart';
import 'call_controls.dart';
import 'call_picker.dart';
import 'participant_tile.dart';

class CallScreen extends StatelessWidget {
  const CallScreen({
    super.key,
    required this.app,
    required this.session,
    required this.title,
  });

  final YapApp app;
  final CallSession session;

  /// The chat's name.
  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final media = session.media;
    final peers = media.peers;
    final local = peers.where((p) => p.isLocal).firstOrNull;
    final remote = [
      for (final p in peers)
        if (!p.isLocal) p,
    ];
    final sharing =
        [
          for (final p in remote)
            if (p.screen != null) p,
        ].firstOrNull ??
        (local?.screen != null ? local : null);

    final stage = _stage(
      context,
      local: local,
      remote: remote,
      sharing: sharing,
      all: peers,
    );

    return Material(
      color: colors.canvas,
      child: SafeArea(
        child: Column(
          children: [
            _Header(
              app: app,
              session: session,
              title: title,
              remoteCount: remote.length,
            ),
            if (session.reconnecting)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: YapSpace.xs),
                  child: Text(
                    CallText.reconnecting,
                    style: TextStyle(color: colors.warning),
                  ),
                ),
              ),
            if (session.notice != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: YapSpace.lg,
                  vertical: YapSpace.xs,
                ),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    callFailureText(session.notice!),
                    style: TextStyle(color: colors.warning),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(YapSpace.sm),
                child: stage,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                YapSpace.lg,
                YapSpace.sm,
                YapSpace.lg,
                YapSpace.lg,
              ),
              child: CallControls(
                micOn: session.mic,
                cameraOn: session.camera,
                screenOn: session.screen,
                onMic: () => app.toggleMic(),
                onCamera: () => app.toggleCamera(),
                onScreen: () => app.toggleScreenShare(
                  pickScreen: kIsWeb ? null : pickScreenDialog,
                ),
                onLeave: () => app.leaveCall(),
                canShareScreen: screenShareAvailable,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stage(
    BuildContext context, {
    required CallPeer? local,
    required List<CallPeer> remote,
    required CallPeer? sharing,
    required List<CallPeer> all,
  }) {
    if (sharing != null) {
      final screenTrack = sharing.screen!;
      final others = [
        for (final p in all)
          if (p != sharing) p,
      ];
      return Column(
        children: [
          Expanded(
            child: ParticipantTile(
              name: sharing.isLocal ? CallText.youLabel : _nameOf(sharing),
              video: screenTrack,
              isScreen: true,
              isLocal: sharing.isLocal,
            ),
          ),
          if (others.isNotEmpty) ...[
            const SizedBox(height: YapSpace.sm),
            SizedBox(height: 110, child: _strip(others)),
          ],
        ],
      );
    }
    if (remote.isEmpty) {
      // Alone in the call (or still connecting): the self view fills the stage, with a line saying why.
      return Column(
        children: [
          if (local != null) Expanded(child: _tile(local)) else const Spacer(),
          const SizedBox(height: YapSpace.sm),
          Text(
            CallText.waitingForOthers,
            style: TextStyle(color: context.yap.textMuted),
            textAlign: TextAlign.center,
          ),
        ],
      );
    }
    if (remote.length == 1 && local != null) {
      // Two people: the other person fills the stage, and I am a small picture in the corner.
      final wide = ScreenClass.of(context) != ScreenClass.compact;
      return Stack(
        children: [
          Positioned.fill(child: _tile(remote.single)),
          Positioned(
            right: YapSpace.sm,
            bottom: YapSpace.sm,
            width: wide ? 200 : 120,
            height: wide ? 150 : 160,
            child: _tile(local),
          ),
        ],
      );
    }
    return _grid(context, all);
  }

  Widget _tile(CallPeer p) => ParticipantTile(
    name: p.isLocal ? CallText.youLabel : _nameOf(p),
    video: p.camera,
    isLocal: p.isLocal,
    micOn: p.micOn,
    speaking: p.speaking,
    decryptFailed: p.decryptFailed,
  );

  Widget _strip(List<CallPeer> peers) => Row(
    children: [
      for (final p in peers)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.xxs),
            child: _tile(p),
          ),
        ),
    ],
  );

  Widget _grid(BuildContext context, List<CallPeer> peers) {
    final width = MediaQuery.sizeOf(context).width;
    final maxCols = width < ScreenClass.mediumMinWidth ? 2 : 4;
    final cols = math.min(maxCols, math.max(1, math.sqrt(peers.length).ceil()));
    final rows = <Widget>[];
    for (var i = 0; i < peers.length; i += cols) {
      final chunk = peers.sublist(i, math.min(i + cols, peers.length));
      rows.add(
        Expanded(
          child: Row(
            children: [
              for (final p in chunk)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(YapSpace.xxs),
                    child: _tile(p),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Column(children: rows);
  }

  String _nameOf(CallPeer p) =>
      app.callNameFor(session.callId, p.identity) ?? CallText.participant;
}

class _Header extends StatelessWidget {
  const _Header({
    required this.app,
    required this.session,
    required this.title,
    required this.remoteCount,
  });

  final YapApp app;
  final CallSession session;
  final String title;
  final int remoteCount;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.xs,
        YapSpace.xs,
        YapSpace.lg,
        0,
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: CallText.minimise,
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: () => app.setCallScreenOpen(false),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
                Row(
                  children: [
                    Icon(Icons.lock_outline, size: 14, color: colors.success),
                    const SizedBox(width: YapSpace.xxs),
                    Flexible(
                      child: Text(
                        CallText.encrypted,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.success, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
