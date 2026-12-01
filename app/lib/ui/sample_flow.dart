import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';
import '../theme/pulse_theme.dart';
import 'flows.dart';
import 'pages/sampler_page.dart';
import 'widgets/common.dart';
import 'widgets/param_controls.dart';

/// Where a new sample for a part comes from.
enum SampleSource {
  importWav('Import WAV file', Icons.file_upload_rounded),
  record('Record from mic / line-in', Icons.mic_rounded),
  resample('Resample the output', Icons.graphic_eq_rounded),
  library('Pick from sample library', Icons.library_music_rounded);

  const SampleSource(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// "Sample…" for [part]: choose the source; the resulting sample is
/// assigned to the part (User Sample oscillator + slot) and its waveform
/// editor opens.
Future<void> showSampleSourceSheet(BuildContext context, {required int part}) async {
  final gb = SessionScope.of(context);
  final src = await showModalBottomSheet<SampleSource>(
    context: context,
    useSafeArea: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'SAMPLE FOR PART ${part + 1} · '
              '${gb.patterns.pattern.parts[part].name}',
              style: PulseText.caption,
            ),
          ),
          for (final s in SampleSource.values)
            ListTile(
              key: ValueKey<String>('sample-src-${s.name}'),
              leading: Icon(s.icon, color: Pc.accent),
              title: Text(s.label),
              enabled: s != SampleSource.library || gb.sampler.samples.isNotEmpty,
              onTap: () => Navigator.of(context).pop(s),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (src == null || !context.mounted) return;
  await runSampleSource(context, part: part, source: src);
}

/// Runs one [source] flow for [part] (see [showSampleSourceSheet]).
Future<void> runSampleSource(
  BuildContext context, {
  required int part,
  required SampleSource source,
}) async {
  final gb = SessionScope.of(context);
  final src = source;
  if (src == SampleSource.library && gb.sampler.samples.isEmpty) {
    gb.session.message.value = 'The sample library is empty';
    return;
  }
  SampleMeta? meta;
  switch (src) {
    case SampleSource.importWav:
      meta = await importWavFlow(context);
    case SampleSource.record:
    case SampleSource.resample:
      meta = await showModalBottomSheet<SampleMeta>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        isDismissible: false,
        builder: (_) => SessionScope(
          groovebox: gb,
          child: SampleRecorder(
            source: src == SampleSource.record
                ? CaptureSource.input
                : CaptureSource.resample,
          ),
        ),
      );
    case SampleSource.library:
      final list = List<SampleMeta>.of(gb.sampler.samples)
        ..sort((a, b) => a.slot.compareTo(b.slot));
      meta = await showChoiceDialog<SampleMeta>(
        context,
        title: 'Sample library',
        values: list,
        labelOf: (m) => '${pad3(m.slot + 1)}  ${m.name}',
      );
  }
  if (meta == null || !context.mounted) return;
  gb.sampler.assignToPart(meta.slot, part: part);
  gb.session.message.value = '${meta.name} → part ${part + 1}';
  await showSampleEditorSheet(context, meta.slot);
}

/// Waveform editor for [slot] in a sheet.
Future<void> showSampleEditorSheet(BuildContext context, int slot) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(
      groovebox: gb,
      child: ListenableBuilder(
        listenable: gb.sampler,
        builder: (context, _) => SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.8,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: <Widget>[SampleEditor(slot: slot)],
          ),
        ),
      ),
    ),
  );
}

/// Record (input) / resample sheet: permission, meter, mono/stereo,
/// record/stop with progress. Pops with the new [SampleMeta].
class SampleRecorder extends StatefulWidget {
  const SampleRecorder({super.key, required this.source});

  final CaptureSource source;

  @override
  State<SampleRecorder> createState() => _SampleRecorderState();
}

class _SampleRecorderState extends State<SampleRecorder> {
  int _channels = 1;
  final double _maxSeconds = 30;

  Future<void> _toggle(Groovebox gb) async {
    final s = gb.sampler;
    if (s.sampling.value) {
      final meta = await s.stopSampling();
      if (mounted) Navigator.of(context).pop(meta);
    } else {
      await s.startSampling(
        source: widget.source,
        channels: _channels,
        maxSeconds: _maxSeconds,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final s = gb.sampler;
    final input = widget.source == CaptureSource.input;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[s, s.sampling]),
      builder: (context, _) {
        final sampling = s.sampling.value;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                input ? 'RECORD FROM INPUT' : 'RESAMPLE OUTPUT',
                style: PulseText.caption,
              ),
              const SizedBox(height: 12),
              if (input && !s.inputEnabled) ...<Widget>[
                Text(
                  'Pulsebox needs access to your microphone or line input. '
                  'Your browser / system will ask for permission.',
                  style: TextStyle(color: Pc.textMuted),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey<String>('rec-enable-input'),
                  onPressed: () => unawaited(s.enableInput()),
                  icon: const Icon(Icons.mic_rounded),
                  label: const Text('Allow audio input'),
                ),
              ] else if (input)
                Row(
                  children: <Widget>[
                    Icon(Icons.mic_rounded, color: Pc.play),
                    const SizedBox(width: 8),
                    Expanded(child: LevelBar(level: s.inputLevel, height: 12)),
                  ],
                )
              else
                Text(
                  'Captures the master output – start playback to resample '
                  'your pattern.',
                  style: TextStyle(color: Pc.textMuted),
                ),
              const SizedBox(height: 12),
              SegmentedButton<int>(
                segments: const <ButtonSegment<int>>[
                  ButtonSegment<int>(value: 1, label: Text('Mono')),
                  ButtonSegment<int>(value: 2, label: Text('Stereo')),
                ],
                selected: <int>{_channels},
                onSelectionChanged: sampling
                    ? null
                    : (v) => setState(() => _channels = v.first),
              ),
              const SizedBox(height: 12),
              LampButton(
                key: const ValueKey<String>('rec-toggle'),
                label: sampling ? 'STOP' : 'RECORD',
                icon: sampling ? Icons.stop_rounded : Icons.fiber_manual_record,
                lit: sampling,
                blink: sampling,
                color: Pc.record,
                height: 52,
                onPressed: (input && !s.inputEnabled)
                    ? null
                    : () => unawaited(_toggle(gb)),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<double>(
                valueListenable: s.captureProgress,
                builder: (context, p, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    LinearProgressIndicator(value: sampling ? p : 0),
                    const SizedBox(height: 4),
                    Text(
                      '${(p * _maxSeconds).toStringAsFixed(1)} s / '
                      '${_maxSeconds.round()} s max',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () async {
                  if (s.sampling.value) await s.stopSampling();
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
      },
    );
  }
}
