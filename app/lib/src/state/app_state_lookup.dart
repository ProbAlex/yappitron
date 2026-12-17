// Exact-name lookups for the "New message" sheet, with a one-minute memory of each answer:
// part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

const _lookupTtl = Duration(seconds: 60);

/// Shape check only, so an obvious typo never leaves the device. The server has the final word.
final _usernameShape = RegExp(r'^[a-z0-9]+(_[a-z0-9]+)*$');

/// One remembered answer. [name] is null when the answer was "no".
class _LookupAnswer {
  _LookupAnswer(this.name, this.at);
  final String? name;
  final DateTime at;
}

extension YapAppLookup on YapApp {
  /// The canonical name when [username] can be messaged (or, with [forGroup], added to a group),
  /// or null when it cannot. Both answers are kept for a minute. A failed request throws and is
  /// not kept.
  Future<String?> lookupUser(String username, {bool forGroup = false}) async {
    final name = username.trim().toLowerCase();
    if (name.length < 3 || name.length > 24 || !_usernameShape.hasMatch(name)) {
      return null;
    }
    final key = '${forGroup ? 'group' : 'chat'}:$name';
    final hit = _lookupCache[key];
    if (hit != null && lookupClock().difference(hit.at) < _lookupTtl) {
      return hit.name;
    }
    final answer = await api.lookupUser(name, forGroup: forGroup);
    _lookupCache[key] = _LookupAnswer(answer, lookupClock());
    return answer;
  }
}
