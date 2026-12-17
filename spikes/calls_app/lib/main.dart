// Calls spike: minimal Flutter UI over CallController. Standalone; no Yappitron code.
import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:livekit_client/livekit_client.dart';

import 'bridge_select.dart';
import 'env_select.dart';
import 'call_controller.dart';

void main() {
  runApp(const SpikeApp());
}

class SpikeApp extends StatelessWidget {
  const SpikeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Calls spike',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF3B5BDB), useMaterial3: true),
      home: const CallPage(),
    );
  }
}

class CallPage extends StatefulWidget {
  const CallPage({super.key});

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  final CallController _c = CallController();
  final _url = TextEditingController(
    text: const String.fromEnvironment('LK_URL', defaultValue: 'ws://127.0.0.1:17880'),
  );
  final _token = TextEditingController(text: const String.fromEnvironment('LK_TOKEN'));
  final _key = TextEditingController(text: const String.fromEnvironment('LK_KEY'));

  @override
  void initState() {
    super.initState();
    installSpikeBridge(_c);
    _c.addListener(() => setState(() {}));
    if (envValue('LK_AUTOJOIN') == 'true') _autoJoin();
  }

  // Native test hook (Linux): LK_AUTOJOIN=true LK_URL LK_TOKEN LK_KEY [LK_SCREEN=true] [LK_CAM=true] [LK_MIC=true].
  // Prints a STATS line every 2 s so the run can be checked from the log.
  Future<void> _autoJoin() async {
    try {
      debugPrint('JOINING');
      await _c.join(envValue('LK_URL') ?? '', envValue('LK_TOKEN') ?? '', envValue('LK_KEY') ?? '');
      debugPrint('JOINED');
      if (envValue('LK_CAM') == 'true') await _c.setCamera(true).catchError((e) => debugPrint('CAM_ERROR $e'));
      if (envValue('LK_MIC') == 'true') await _c.setMic(true).catchError((e) => debugPrint('MIC_ERROR $e'));
      if (envValue('LK_SCREEN') == 'true') {
        await _c.setScreenShare(true).catchError((e) => debugPrint('SCREEN_ERROR $e'));
      }
    } catch (e) {
      debugPrint('JOIN_ERROR $e');
    }
    Timer.periodic(const Duration(seconds: 2), (_) async {
      debugPrint('STATS ${jsonEncode(await _c.stats())}');
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  List<VideoTrack> _videoTracks() {
    final room = _c.room;
    if (room == null) return const [];
    final out = <VideoTrack>[];
    for (final p in room.remoteParticipants.values) {
      for (final pub in p.videoTrackPublications) {
        final t = pub.track;
        if (t != null) out.add(t);
      }
    }
    for (final pub in room.localParticipant?.videoTrackPublications ?? <LocalTrackPublication>[]) {
      final t = pub.track;
      if (t is LocalVideoTrack) out.add(t);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final connected = _c.connected;
    return Scaffold(
      appBar: AppBar(title: Text('Calls spike: ${_c.status}')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(controller: _url, decoration: const InputDecoration(labelText: 'LiveKit URL')),
            TextField(controller: _token, decoration: const InputDecoration(labelText: 'Token')),
            TextField(controller: _key, decoration: const InputDecoration(labelText: 'Key (64 hex)')),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton(
                onPressed: () => _c.join(_url.text, _token.text, _key.text),
                child: const Text('Join'),
              ),
              OutlinedButton(onPressed: _c.leave, child: const Text('Leave')),
              OutlinedButton(
                onPressed: connected ? () => _c.setCamera(!(_c.local?.isCameraEnabled() ?? false)) : null,
                child: const Text('Camera on/off'),
              ),
              OutlinedButton(
                onPressed: connected ? () => _c.setMic(!(_c.local?.isMicrophoneEnabled() ?? false)) : null,
                child: const Text('Mic on/off'),
              ),
              OutlinedButton(
                onPressed: connected ? () => _c.setScreenShare(!(_c.local?.isScreenShareEnabled() ?? false)) : null,
                child: const Text('Screen share on/off'),
              ),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final t in _videoTracks())
                SizedBox(
                  width: 320,
                  height: 180,
                  child: ColoredBox(
                    color: Colors.black,
                    child: VideoTrackRenderer(t, key: ValueKey(t.mediaStreamTrack.id)),
                  ),
                ),
            ]),
          ],
        ),
      ),
    );
  }
}
