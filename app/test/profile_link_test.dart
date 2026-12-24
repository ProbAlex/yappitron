import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/ui/settings/profile_link.dart';

void main() {
  test('the profile link points to the account server and can be opened as an invite', () {
    final link = profileLink('https://chat.example.org:8443', 'alice_99');
    expect(link.toString(), 'https://chat.example.org:8443/@alice_99');
    expect(inviteUsername(link), 'alice_99');
    expect(inviteUsername(Uri.parse('https://chat.example.org/@Alice')), 'alice');
    expect(inviteUsername(Uri.parse('https://chat.example.org/@alice/other')), isNull);
    expect(inviteUsername(Uri.parse('https://chat.example.org/@a')), isNull);
    expect(inviteUsername(Uri.parse('https://chat.example.org/')), isNull);
  });
}
