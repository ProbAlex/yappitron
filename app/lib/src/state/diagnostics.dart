// A short log of what went wrong with photos, videos and sending, kept in memory for the Diagnostics
// screen (Settings > About). It holds the last [Diagnostics.capacity] events and nothing else: it is
// never written to disk or sent anywhere, and it is cleared when the app closes.
//
// What may go in an event: the area ("photo", "video", "send"), a short code, and a short message
// written by us. Never message text, file names, usernames, conversation ids, blob ids, keys or
// server addresses. Callers pass constant strings; the log trims anything long.

import 'package:flutter/foundation.dart';

class DiagnosticEvent {
  const DiagnosticEvent({required this.time, required this.area, required this.code, required this.message});

  final DateTime time;

  /// Where it happened: "photo", "video" or "send".
  final String area;

  /// A short code such as "photo.decode.failed". Stable, so a person can search for it.
  final String code;

  /// One short sentence for a person to read.
  final String message;
}

class Diagnostics extends ChangeNotifier {
  static const capacity = 50;
  static const _maxMessage = 160;

  final List<DiagnosticEvent> _events = [];

  /// Newest first.
  List<DiagnosticEvent> get events => List.unmodifiable(_events.reversed);

  void record(String area, String code, String message) {
    final text = message.length > _maxMessage ? message.substring(0, _maxMessage) : message;
    _events.add(DiagnosticEvent(time: DateTime.now(), area: area, code: code, message: text));
    if (_events.length > capacity) _events.removeRange(0, _events.length - capacity);
    notifyListeners();
  }

  void clear() {
    if (_events.isEmpty) {
      return;
    }
    _events.clear();
    notifyListeners();
  }

  /// The events as plain text, oldest first, for pasting into a bug report.
  String asText() {
    String two(int n) => n.toString().padLeft(2, '0');
    return [
      for (final e in _events.reversed)
        '${e.time.year}-${two(e.time.month)}-${two(e.time.day)} ${two(e.time.hour)}:${two(e.time.minute)}:${two(e.time.second)}'
            ' ${e.area} ${e.code} ${e.message}',
    ].join('\n');
  }
}

/// The one log of this app run.
final Diagnostics diagnostics = Diagnostics();
