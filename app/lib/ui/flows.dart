import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';
import 'widgets/common.dart';
import 'widgets/param_controls.dart';

/// "WRITE": every edit is already saved automatically; this flushes the
/// pending save and confirms.
Future<void> writeFlow(BuildContext context) async {
  final gb = SessionScope.of(context);
  await gb.session.flushSave();
  gb.session.message.value =
      'Pattern ${pad3(gb.patterns.currentIndex + 1)} written';
}

/// "SAVE AS…": pick a target slot and a name, then copy the current pattern
/// there and select it.
Future<void> saveAsFlow(BuildContext context) async {
  final gb = SessionScope.of(context);
  final pc = gb.patterns;
  final target = await showPatternPicker(
    context,
    title: 'Save pattern as… (choose slot)',
    selected: pc.currentIndex,
  );
  if (target == null || target < 0 || !context.mounted) return;
  if (!pc.isEmptySlot(target) && target != pc.currentIndex) {
    final ok = await confirm(
      context,
      title: 'Overwrite pattern ${pad3(target + 1)}?',
      message: '"${pc.nameOf(target)}" will be replaced (undoable).',
      action: 'Overwrite',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
  }
  final name = await showTextInputDialog(
    context,
    title: 'Pattern name',
    initial: pc.pattern.name,
    maxLength: 24,
  );
  if (name == null) return;
  pc.saveAs(target, name: name.trim().isEmpty ? null : name.trim());
  gb.session.message.value = 'Saved as ${pad3(target + 1)}';
}

/// Copy pattern [from] to a picked slot.
Future<void> copyPatternFlow(BuildContext context, int from) async {
  final gb = SessionScope.of(context);
  final to = await showPatternPicker(
    context,
    title: 'Copy pattern ${pad3(from + 1)} to…',
  );
  if (to == null || to < 0 || to == from || !context.mounted) return;
  if (!gb.patterns.isEmptySlot(to)) {
    final ok = await confirm(
      context,
      title: 'Overwrite pattern ${pad3(to + 1)}?',
      message: '"${gb.patterns.nameOf(to)}" will be replaced (undoable).',
      action: 'Overwrite',
      destructive: true,
    );
    if (!ok) return;
  }
  gb.patterns.copyPattern(from, to);
  gb.session.message.value = 'Copied to ${pad3(to + 1)}';
}

/// Rename the current pattern.
Future<void> renamePatternFlow(BuildContext context) async {
  final gb = SessionScope.of(context);
  final name = await showTextInputDialog(
    context,
    title: 'Rename pattern',
    initial: gb.patterns.pattern.name,
    maxLength: 24,
  );
  if (name != null) gb.patterns.rename(name);
}

/// Initialize slot [index] after confirmation.
Future<void> initPatternFlow(BuildContext context, int index) async {
  final gb = SessionScope.of(context);
  final ok = await confirm(
    context,
    title: 'Init pattern ${pad3(index + 1)}?',
    message: '"${gb.patterns.nameOf(index)}" is reset to an empty pattern '
        '(undoable).',
    action: 'Init',
    destructive: true,
  );
  if (ok) gb.patterns.initPattern(index);
}

/// Rename the selected part.
Future<void> renamePartFlow(BuildContext context, {int? part}) async {
  final gb = SessionScope.of(context);
  final p = part ?? gb.partEditor.partIndex;
  final name = await showTextInputDialog(
    context,
    title: 'Rename part ${p + 1}',
    initial: gb.patterns.pattern.parts[p].name,
    maxLength: 12,
  );
  if (name != null) gb.partEditor.rename(name, part: p);
}

/// Shows a list of files stored in the app folder (native, no system
/// picker) and returns the chosen name.
Future<String?> pickStoredFile(
  BuildContext context, {
  required List<String> extensions,
  required String title,
}) async {
  final gb = SessionScope.of(context);
  final files = await gb.session.platform.files.listFiles(
    extensions: extensions,
  );
  final location = await gb.session.platform.files.storageLocation();
  if (!context.mounted) return null;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (location != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Copy files into: $location',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            Expanded(
              child: files.isEmpty
                  ? Center(
                      child: Text(
                        'No .${extensions.join('/.')} files found.',
                      ),
                    )
                  : ListView(
                      children: <Widget>[
                        for (final f in files)
                          ListTile(
                            leading: const Icon(Icons.description_outlined),
                            title: Text(f),
                            onTap: () => Navigator.of(context).pop(f),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
}

/// Imports a WAV into the sampler (system picker on web, stored files on
/// native).
Future<SampleMeta?> importWavFlow(BuildContext context, {int? slot}) async {
  final gb = SessionScope.of(context);
  if (gb.session.platform.files.hasSystemPicker) {
    return gb.sampler.pickAndImportWav(slot: slot);
  }
  final name = await pickStoredFile(
    context,
    extensions: const <String>['wav'],
    title: 'Import WAV',
  );
  if (name == null) return null;
  return gb.sampler.importStoredWav(name, slot: slot);
}

void unawaitedFlow(Future<void> f) => unawaited(f);

/// "New" / "Duplicate": asks for a name and creates the pattern in the next
/// free slot (selected; one undo step).
Future<void> newPatternFlow(BuildContext context, {bool duplicate = false}) async {
  final gb = SessionScope.of(context);
  final pc = gb.patterns;
  final slot = pc.nextFreeSlot;
  if (slot == null) {
    gb.session.message.value = 'All ${Project.patternCount} slots are used';
    return;
  }
  final name = await showTextInputDialog(
    context,
    title: duplicate
        ? 'Duplicate to ${Project.patternLabel(slot)}'
        : 'New pattern in ${Project.patternLabel(slot)}',
    initial: duplicate ? pc.pattern.name : 'PATTERN ${slot + 1}',
    maxLength: 24,
  );
  if (name == null) return;
  final i = duplicate
      ? pc.duplicatePattern(name: name.trim().isEmpty ? null : name.trim())
      : pc.newPattern(name: name);
  if (i != null) {
    gb.session.message.value = 'Pattern ${Project.patternLabel(i)} created';
  }
}
