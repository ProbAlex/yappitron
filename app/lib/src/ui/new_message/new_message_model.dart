// State of the "New message" sheet: the people chosen (chips), lookups, group mode and sending.
// It talks to the app through [NewMessageActions] so the rules can be tested without a YapApp.

import 'package:flutter/foundation.dart';

import '../../state/models.dart';
import '../strings/new_message.dart';

/// The app calls the sheet needs. [YapNewMessageActions] (new_message_actions.dart) is the real one.
abstract interface class NewMessageActions {
  /// My username, or null while signed out.
  String? get me;

  /// The chats on this device that are shown in the list (blocked and deleted ones are left out).
  List<Conversation> get chats;

  bool isBlocked(String name);

  /// The canonical name when [name] can be messaged (or added to a group when [forGroup]), or null
  /// when it cannot. Throws when the check itself fails.
  Future<String?> lookup(String name, {required bool forGroup});

  /// The id of an existing direct chat with [peer], or null.
  String? existingDirectId(String peer);

  /// Starts a direct chat and returns its id. Nothing is posted.
  Future<String> startDirect(String peer);

  /// Creates a group with [peers] (not me) and returns its id.
  Future<String> startGroup(List<String> peers, String title);

  /// Posts [text] into the chat [conversationId].
  Future<void> sendText(String conversationId, String text);
}

/// Other people in a group, not counting me. With me that makes the cap of 10.
const maxOtherPeople = 9;

/// Shown in the group as a whole: 10 people including me.
const maxGroupPeople = maxOtherPeople + 1;

enum GroupCheck { ok, refused, unknown }

/// One chip in the To: field.
class Person {
  Person(this.name);
  final String name;

  /// A group re-check is running for this person.
  bool checking = false;
  GroupCheck groupCheck = GroupCheck.ok;
}

/// Suggestions under the To: field. Both lists are most recent first and leave out the people
/// already chosen, me and blocked people.
class Suggestions {
  const Suggestions({required this.recent, required this.fromGroups});
  final List<String> recent;
  final List<String> fromGroups;
  bool get isEmpty => recent.isEmpty && fromGroups.isEmpty;
}

/// Works out the suggestions from the chat list.
Suggestions suggestionsFor({
  required List<Conversation> chats,
  required String? me,
  required bool Function(String) isBlocked,
  required Set<String> exclude,
  int limit = 8,
}) {
  final ordered = [...chats]
    ..sort(
      (a, b) =>
          (b.last?.time ?? DateTime(0)).compareTo(a.last?.time ?? DateTime(0)),
    );
  final seen = <String>{...exclude, ?me};
  bool usable(String name) =>
      name.isNotEmpty && !seen.contains(name) && !isBlocked(name);

  final recent = <String>[];
  for (final c in ordered) {
    if (c.isGroup || recent.length >= limit) continue;
    if (usable(c.peer)) {
      recent.add(c.peer);
      seen.add(c.peer);
    }
  }
  final fromGroups = <String>[];
  for (final c in ordered) {
    if (!c.isGroup) continue;
    for (final m in c.members) {
      if (fromGroups.length >= limit) break;
      if (m.active && usable(m.username)) {
        fromGroups.add(m.username);
        seen.add(m.username);
      }
    }
  }
  return Suggestions(recent: recent, fromGroups: fromGroups);
}

class NewMessageModel extends ChangeNotifier {
  NewMessageModel(this.actions);

  final NewMessageActions actions;
  bool _disposed = false;
  final List<Person> people = [];

  /// The last thing said to the person: an error, or a short confirmation for screen readers.
  String? notice;
  bool noticeIsError = false;

  /// A lookup for the name typed in the To: field is running.
  bool checkingInput = false;

  /// True while a send is running.
  bool busy = false;

  /// Set once the chat or group exists. From then on the people are fixed and a failed send is
  /// retried into the same chat.
  String? createdId;

  bool get isGroup => people.length >= 2;
  bool get locked => createdId != null;
  List<String> get names => [for (final p in people) p.name];
  bool get anyChecking => checkingInput || people.any((p) => p.checking);

  /// Some chip cannot join a group, so a group cannot be sent yet.
  bool get groupBlocked =>
      isGroup && people.any((p) => p.groupCheck != GroupCheck.ok);

  bool canSend(String text) =>
      !busy &&
      !anyChecking &&
      !groupBlocked &&
      people.isNotEmpty &&
      text.trim().isNotEmpty;

  bool hasPerson(String name) => people.any((p) => p.name == name);

  void _notify(String text, {bool error = false}) {
    notice = text;
    noticeIsError = error;
    notifyListeners();
  }

  /// Adds the name typed in the To: field after a lookup. Returns true when the person was added
  /// (the caller clears the field then).
  Future<bool> addTyped(String raw) async {
    final name = raw.trim().toLowerCase();
    if (_disposed || name.isEmpty || locked || checkingInput) return false;
    if (hasPerson(name)) {
      _notify(NewMessageStrings.alreadyAdded(name));
      return true;
    }
    if (name == actions.me) {
      _notify(NewMessageStrings.ownName, error: true);
      return false;
    }
    if (people.length >= maxOtherPeople) {
      _notify(NewMessageStrings.capReached, error: true);
      return false;
    }
    if (actions.isBlocked(name)) {
      _notify(NewMessageStrings.notFound, error: true);
      return false;
    }
    checkingInput = true;
    notice = null;
    notifyListeners();
    String? canonical;
    try {
      canonical = await actions.lookup(name, forGroup: people.length + 1 >= 2);
    } catch (_) {
      checkingInput = false;
      _notify(NewMessageStrings.checkFailed, error: true);
      return false;
    }
    checkingInput = false;
    if (_disposed) return false;
    if (canonical == null || actions.isBlocked(canonical)) {
      _notify(NewMessageStrings.notFound, error: true);
      return false;
    }
    if (hasPerson(canonical) || locked) {
      _notify(NewMessageStrings.alreadyAdded(canonical));
      return true;
    }
    if (people.length >= maxOtherPeople) {
      _notify(NewMessageStrings.capReached, error: true);
      return false;
    }
    await _add(canonical);
    return true;
  }

  /// Adds a suggestion. Suggestions come from the chat list, so no lookup runs for them.
  Future<void> addSuggestion(String name) async {
    if (_disposed || locked || checkingInput || hasPerson(name) || name == actions.me) return;
    if (people.length >= maxOtherPeople) {
      _notify(NewMessageStrings.capReached, error: true);
      return;
    }
    await _add(name);
  }

  Future<void> _add(String name) async {
    final becomesGroup = people.length == 1;
    people.add(Person(name));
    _notify(NewMessageStrings.added(name));
    if (becomesGroup) await _recheckForGroup();
  }

  /// Switching to group mode: every chip is checked again for groups.
  Future<void> _recheckForGroup() async {
    final list = List.of(people);
    for (final p in list) {
      p.checking = true;
      p.groupCheck = GroupCheck.ok;
    }
    notifyListeners();
    await Future.wait([
      for (final p in list)
        () async {
          try {
            final answer = await actions.lookup(p.name, forGroup: true);
            p.groupCheck = answer == null ? GroupCheck.refused : GroupCheck.ok;
          } catch (_) {
            p.groupCheck = GroupCheck.unknown;
          }
          p.checking = false;
          notifyListeners();
        }(),
    ]);
  }

  void remove(String name) {
    if (locked) return;
    final before = people.length;
    people.removeWhere((p) => p.name == name);
    if (people.length == before) return;
    _notify(NewMessageStrings.removed(name));
  }

  /// Backspace in an empty To: field takes off the last chip.
  void removeLast() {
    if (locked || people.isEmpty) return;
    remove(people.last.name);
  }

  /// Shows an error the sheet got from the app (a rate limit, say).
  void showError(String text) => _notify(text, error: true);

  void clearNotice() {
    if (notice == null) return;
    notice = null;
    notifyListeners();
  }

  /// Creates the chat or group on the first send, then posts [text]. Returns the conversation id.
  /// A failed send keeps [createdId], so a retry posts again and does not create the chat twice.
  Future<String> send(String text, {String title = ''}) async {
    busy = true;
    notice = null;
    notifyListeners();
    try {
      var id = createdId;
      if (id == null) {
        if (isGroup) {
          id = await actions.startGroup(names, title);
        } else {
          final peer = names.first;
          id =
              actions.existingDirectId(peer) ?? await actions.startDirect(peer);
        }
        createdId = id;
      }
      await actions.sendText(id, text.trim());
      return id;
    } finally {
      busy = false;
      notifyListeners();
    }
  }
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

}
