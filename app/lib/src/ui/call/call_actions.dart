// The places a call is started or joined from: the chat header and a ring. Errors are shown as a
// plain message; the call state itself lives in the app state.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../strings/calls.dart';

Future<void> startCallFromUi(
  BuildContext context,
  YapApp app,
  Conversation c, {
  required bool video,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await app.startCall(c, video: video);
    app.setCallScreenOpen(true);
  } on ApiException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

Future<void> joinOngoingCallFromUi(
  BuildContext context,
  YapApp app,
  Conversation c,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await app.refreshActiveCall(c.id, force: true);
    if (app.calls.activeCallLookupFailed.contains(c.id)) {
      throw ApiException(0, CallText.errCheckCall);
    }
    final active = app.ongoingCallFor(c.id);
    if (active == null) {
      throw ApiException(0, CallText.errCallEnded);
    }
    await app.joinCall(c, active.callId, video: false);
    app.setCallScreenOpen(true);
  } on ApiException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

Future<void> joinRingingCallFromUi(
  BuildContext context,
  YapApp app,
  Conversation c, {
  required bool video,
}) async {
  final ring = c.incomingCall;
  if (ring == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final nativeUuid = ring.nativeUuid;
  if (nativeUuid != null) {
    // Clear the in-app banner locally without dismissing the native CallKit/Telecom call;
    // joinCall notifies native via reportIncomingCallAnswered to transition it cleanly to active.
    app.dismissIncomingCall(c, fromNative: true);
  } else {
    app.dismissIncomingCall(c);
  }
  try {
    await app.joinCall(
      c,
      ring.callId,
      video: video,
      nativeUuid: nativeUuid,
      answeredNativeIncoming: nativeUuid != null,
      nativeCaller: ring.from,
    );
    app.setCallScreenOpen(true);
  } on ApiException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}
