import 'package:flutter/widgets.dart';

import '../../state/app_state.dart';

/// Tells the app whether it is in the foreground, so an open chat only counts as read while the
/// person can actually see it. Mounted once, above the whole app (see ui/app.dart).
class ReceiptLifecycle extends StatefulWidget {
  const ReceiptLifecycle({super.key, required this.app, required this.child});

  final YapApp app;
  final Widget child;

  /// Hidden, paused and detached are background. Inactive (for example a browser tab without
  /// focus) still counts as foreground, so a visible chat reads.
  static bool isForeground(AppLifecycleState? state) =>
      state != AppLifecycleState.hidden &&
      state != AppLifecycleState.paused &&
      state != AppLifecycleState.detached;

  @override
  State<ReceiptLifecycle> createState() => _ReceiptLifecycleState();
}

class _ReceiptLifecycleState extends State<ReceiptLifecycle> {
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    widget.app.setForeground(
      ReceiptLifecycle.isForeground(WidgetsBinding.instance.lifecycleState),
    );
    _listener = AppLifecycleListener(
      onStateChange: (state) =>
          widget.app.setForeground(ReceiptLifecycle.isForeground(state)),
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
