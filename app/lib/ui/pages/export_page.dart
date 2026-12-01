import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../flows.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Export / import: audio WAV (pattern N loops, pattern-set range) with
/// progress; pattern and project files.
class ExportPage extends StatefulWidget {
  const ExportPage({super.key});

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends State<ExportPage> {
  int? _pattern;
  int _loops = 2;
  double _tail = 2;
  bool _float = false;
  int _group = 0;
  int _from = 0;
  int _to = 15;
  int _loopsEach = 1;
  String? _location;

  @override
  void initState() {
    super.initState();
    final gb = SessionScope.of(context);
    unawaited(
      gb.session.platform.files.storageLocation().then((l) {
        if (mounted) setState(() => _location = l);
      }),
    );
  }

  WavEncoding get _enc => _float ? WavEncoding.float32 : WavEncoding.pcm16;

  void _done(String? path) {
    if (path == null || !mounted) return;
    SessionScope.of(context).session.message.value = 'Saved $path';
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ex = gb.export;
    final pc = gb.patterns;
    final pattern = _pattern ?? pc.currentIndex;
    final files = gb.session.platform.files;
    return ValueListenableBuilder<ExportStatus>(
      valueListenable: ex.status,
      builder: (context, st, _) {
        return PulsePageScaffold(
          title: 'Export / import',
          children: <Widget>[
            if (st.phase != ExportPhase.idle)
              Card(
                color: Pc.panelRaised,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(switch (st.phase) {
                        ExportPhase.rendering =>
                          'Rendering… ${(st.progress * 100).round()}%',
                        ExportPhase.saving => 'Saving…',
                        ExportPhase.done => 'Done${st.path == null ? '' : ': ${st.path}'}',
                        ExportPhase.error => 'Error: ${st.message ?? ''}',
                        ExportPhase.idle => '',
                      }),
                      const SizedBox(height: 6),
                      if (st.busy)
                        LinearProgressIndicator(
                          value: st.phase == ExportPhase.rendering ? st.progress : null,
                        ),
                      if (st.phase == ExportPhase.rendering)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: const ValueKey<String>('export-page-cancel'),
                            onPressed: ex.cancel,
                            child: const Text('Cancel'),
                          ),
                        ),
                      if (!st.busy)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: ex.resetStatus,
                            child: const Text('Dismiss'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            const PageSection('Audio – pattern'),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Pattern'),
              subtitle: Text('${pad3(pattern + 1)} ${pc.nameOf(pattern)}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final i = await showPatternPicker(
                  context,
                  title: 'Pattern to export',
                  selected: pattern,
                );
                if (i != null && i >= 0) setState(() => _pattern = i);
              },
            ),
            ValueStepper(
              label: 'LOOPS',
              value: '$_loops',
              height: 48,
              onPrevious: _loops > 1 ? () => setState(() => _loops--) : null,
              onNext: _loops < 64 ? () => setState(() => _loops++) : null,
            ),
            SliderRow(
              label: 'Tail',
              value: _tail,
              max: 10,
              divisions: 20,
              format: (v) => '${v.toStringAsFixed(1)} s',
              onChanged: (v) => setState(() => _tail = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('32-bit float WAV'),
              subtitle: const Text('Off = 16-bit PCM'),
              value: _float,
              onChanged: (v) => setState(() => _float = v),
            ),
            FilledButton.icon(
              key: const ValueKey<String>('export-pattern-audio'),
              onPressed: st.busy
                  ? null
                  : () async => _done(
                      await ex.exportPatternAudio(
                        pattern,
                        loops: _loops,
                        tailSeconds: _tail,
                        encoding: _enc,
                      ),
                    ),
              icon: const Icon(Icons.graphic_eq_rounded),
              label: const Text('Export pattern as WAV'),
            ),
            const PageSection('Audio – pattern set'),
            ChoiceRow<int>(
              values: const <int>[0, 1, 2, 3],
              selected: _group,
              labelOf: (g) => String.fromCharCode(65 + g),
              semanticPrefix: 'Group',
              onSelected: (g) => setState(() => _group = g),
            ),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Expanded(
                  child: ValueStepper(
                    label: 'FROM PAD',
                    value: '${_from + 1}',
                    height: 48,
                    onPrevious: _from > 0 ? () => setState(() => _from--) : null,
                    onNext: _from < _to ? () => setState(() => _from++) : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ValueStepper(
                    label: 'TO PAD',
                    value: '${_to + 1}',
                    height: 48,
                    onPrevious: _to > _from ? () => setState(() => _to--) : null,
                    onNext: _to < 15 ? () => setState(() => _to++) : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ValueStepper(
              label: 'LOOPS EACH',
              value: '$_loopsEach',
              height: 48,
              onPrevious: _loopsEach > 1 ? () => setState(() => _loopsEach--) : null,
              onNext: _loopsEach < 16 ? () => setState(() => _loopsEach++) : null,
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const ValueKey<String>('export-set-audio'),
              onPressed: st.busy
                  ? null
                  : () async => _done(
                      await ex.exportPatternSetAudio(
                        _group,
                        fromPad: _from,
                        toPad: _to,
                        loopsEach: _loopsEach,
                        tailSeconds: _tail,
                        encoding: _enc,
                      ),
                    ),
              icon: const Icon(Icons.queue_music_rounded),
              label: const Text('Export pattern set as WAV'),
            ),
            const PageSection('Pattern file (.pulse)'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: () async => _done(await ex.exportPattern(pattern)),
                  icon: const Icon(Icons.file_download_rounded),
                  label: Text('Export pattern ${pad3(pattern + 1)}'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    if (files.hasSystemPicker) {
                      await ex.pickAndImportPattern(into: pattern);
                      return;
                    }
                    final name = await pickStoredFile(
                      context,
                      extensions: const <String>['pulse'],
                      title: 'Import pattern',
                    );
                    if (name != null) {
                      await ex.importStoredPattern(name, into: pattern);
                    }
                  },
                  icon: const Icon(Icons.file_upload_rounded),
                  label: Text('Import into ${pad3(pattern + 1)}'),
                ),
              ],
            ),
            const PageSection('Project file (.pulse)'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: () async => _done(await ex.exportProject()),
                  icon: const Icon(Icons.file_download_rounded),
                  label: const Text('Export project'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Import project?',
                      message: 'This replaces all 250 patterns, pattern sets, '
                          'settings and recordings, and clears undo.',
                      action: 'Import',
                      destructive: true,
                    );
                    if (!ok || !context.mounted) return;
                    if (files.hasSystemPicker) {
                      await ex.pickAndImportProject();
                      return;
                    }
                    final name = await pickStoredFile(
                      context,
                      extensions: const <String>['pulse'],
                      title: 'Import project',
                    );
                    if (name != null) await ex.importStoredProject(name);
                  },
                  icon: const Icon(Icons.file_upload_rounded),
                  label: const Text('Import project…'),
                ),
              ],
            ),
            if (_location != null) ...<Widget>[
              const SizedBox(height: 16),
              Text(
                'Files are saved to: $_location',
                style: TextStyle(color: Pc.textMuted, fontSize: 12),
              ),
            ],
          ],
        );
      },
    );
  }
}
