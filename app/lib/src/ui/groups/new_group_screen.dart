// Starting a group: add people by username (as chips), an optional name, then create it.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../core/codec.dart';
import '../../state/app_state.dart';
import '../strings/groups.dart';
import '../theme/theme.dart';

/// Pops with the new group's conversation id.
class NewGroupScreen extends StatefulWidget {
  const NewGroupScreen({super.key, required this.app});
  final YapApp app;

  static const minPeople = 2;
  static const maxPeople = 9;

  @override
  State<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends State<NewGroupScreen> {
  final _names = <String>[];
  final _input = TextEditingController();
  final _name = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _input.dispose();
    _name.dispose();
    super.dispose();
  }

  bool get _canCreate =>
      !_busy && _names.length >= NewGroupScreen.minPeople && _names.length <= NewGroupScreen.maxPeople;

  /// Adds every username typed (separated by commas or spaces) that is valid and not there yet.
  void _add() {
    final parts = _input.text.split(RegExp(r'[,\s]+')).where((s) => s.trim().isNotEmpty);
    String? problem;
    for (final part in parts) {
      final String name;
      try {
        name = widget.app.core.usernameCanonicalize(part.trim());
      } on CoreException catch (e) {
        problem = e.message;
        continue;
      }
      if (name == widget.app.username) {
        problem = GroupStrings.cannotAddYourself;
      } else if (!_names.contains(name)) {
        if (_names.length >= NewGroupScreen.maxPeople) {
          problem = GroupStrings.needTwoToNine;
          break;
        }
        _names.add(name);
      }
    }
    setState(() {
      _input.clear();
      _error = problem;
    });
  }

  Future<void> _create() async {
    _add();
    if (!_canCreate) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await widget.app.startGroup(List.of(_names), _name.text);
      if (mounted) Navigator.of(context).pop(id);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = _names.length;
    return Scaffold(
      appBar: AppBar(title: const Text(GroupStrings.newGroup)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: YapLayout.maxContentWidth),
          child: ListView(
            padding: const EdgeInsets.all(YapSpace.lg),
            children: [
              Text(GroupStrings.addPeople, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: YapSpace.sm),
              TextField(
                controller: _input,
                autofocus: true,
                autocorrect: false,
                enabled: !_busy,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: GroupStrings.addUsername,
                  suffixIcon: IconButton(
                    tooltip: GroupStrings.addUsernameButton,
                    icon: const Icon(Icons.add),
                    onPressed: _busy ? null : _add,
                  ),
                ),
                onSubmitted: (_) => _add(),
              ),
              const SizedBox(height: YapSpace.md),
              Wrap(
                spacing: YapSpace.sm,
                runSpacing: YapSpace.sm,
                children: [
                  for (final n in _names)
                    InputChip(
                      label: Text(n),
                      deleteButtonTooltipMessage: GroupStrings.removeChip(n),
                      onDeleted: _busy ? null : () => setState(() => _names.remove(n)),
                    ),
                ],
              ),
              const SizedBox(height: YapSpace.sm),
              Text(
                count == 0 ? GroupStrings.pickPeople : GroupStrings.peopleChosen(count),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: YapSpace.xl),
              TextField(
                controller: _name,
                enabled: !_busy,
                textCapitalization: TextCapitalization.sentences,
                maxLength: 64,
                decoration: const InputDecoration(labelText: GroupStrings.groupNameOptional),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: YapSpace.sm),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_error!, style: TextStyle(color: scheme.error)),
                  ),
                ),
              const SizedBox(height: YapSpace.xl),
              FilledButton(
                onPressed: _canCreate ? _create : null,
                child: Text(GroupStrings.createGroup),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
