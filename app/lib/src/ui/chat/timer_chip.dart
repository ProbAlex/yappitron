// The chat header's title: the name, and a small chip with a clock when disappearing messages are
// on (the timer that applies to new messages in this chat).

import 'package:material_ui/material_ui.dart';

import '../strings/timer.dart';

/// The name of a chat, with the timer chip after it when [seconds] is more than zero.
class ChatTimerTitle extends StatelessWidget {
  const ChatTimerTitle({super.key, required this.name, required this.seconds});

  final String name;

  /// The timer in seconds (0: off, no chip).
  final int seconds;

  @override
  Widget build(BuildContext context) {
    if (seconds <= 0) return Text(name, overflow: TextOverflow.ellipsis);
    return Row(
      children: [
        Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        TimerChip(seconds: seconds),
      ],
    );
  }
}

/// A small chip: a clock and the timer's name.
class TimerChip extends StatelessWidget {
  const TimerChip({super.key, required this.seconds});
  final int seconds;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme.labelSmall;
    return Tooltip(
      message: TimerStrings.chip(seconds),
      child: Semantics(
        label: TimerStrings.chip(seconds),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.schedule,
                size: 14,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(width: 4),
              Text(
                TimerStrings.label(seconds),
                style: text?.copyWith(color: scheme.onSecondaryContainer),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
