import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../flows.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Sampler: audio input (permission), meter, thru/gain, capture from input
/// or resample, sample library, waveform editor (start/end/loop/root),
/// assign, slice, import/export WAV.
class SamplerPage extends StatefulWidget {
  const SamplerPage({super.key});

  @override
  State<SamplerPage> createState() => _SamplerPageState();
}

class _SamplerPageState extends State<SamplerPage> {
  CaptureSource _source = CaptureSource.input;
  int _channels = 1;
  double _maxSeconds = 10;
  int? _selected;

  Future<void> _record() async {
    final gb = SessionScope.of(context);
    await gb.sampler.startSampling(
      source: _source,
      channels: _channels,
      maxSeconds: _maxSeconds,
    );
  }

  Future<void> _stop() async {
    final gb = SessionScope.of(context);
    final meta = await gb.sampler.stopSampling();
    if (meta != null && mounted) setState(() => _selected = meta.slot);
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final s = gb.sampler;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[s, gb.settings]),
      builder: (context, _) {
        final samples = List<SampleMeta>.of(s.samples)
          ..sort((a, b) => a.slot.compareTo(b.slot));
        final sel = _selected != null && s.sample(_selected!) != null
            ? _selected
            : (samples.isEmpty ? null : samples.first.slot);
        final settings = gb.settings.settings;
        return PulsePageScaffold(
          title: 'Sampler',
          actions: <Widget>[
            IconButton(
              tooltip: 'Import WAV',
              onPressed: () async {
                final m = await importWavFlow(context);
                if (m != null && mounted) setState(() => _selected = m.slot);
              },
              icon: const Icon(Icons.file_upload_rounded),
            ),
          ],
          children: <Widget>[
            if (!s.persistentStorage)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Pc.warning,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'In the browser, sample audio is kept in memory only and is '
                  'lost on reload. Export important samples as WAV.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            const PageSection('Audio input'),
            if (!s.inputEnabled)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: const ValueKey<String>('enable-input'),
                  onPressed: () => unawaited(s.enableInput()),
                  icon: const Icon(Icons.mic_rounded),
                  label: const Text('Enable audio input'),
                ),
              )
            else
              Row(
                children: <Widget>[
                  Icon(Icons.mic_rounded, color: Pc.play),
                  const SizedBox(width: 8),
                  Expanded(child: LevelBar(level: s.inputLevel, height: 10)),
                ],
              ),
            if (!s.inputEnabled)
              Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Your browser / system will ask for microphone permission.',
                  style: TextStyle(color: Pc.textMuted, fontSize: 12),
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Input thru (monitor)'),
              value: settings.audioInThru,
              onChanged: gb.settings.setAudioInThru,
            ),
            SliderRow(
              label: 'Input gain',
              value: settings.inputGain,
              max: 4,
              format: (v) => '${(v * 100).round()}%',
              onChanged: gb.settings.setInputGain,
            ),
            const PageSection('Capture'),
            SegmentedButton<CaptureSource>(
              segments: const <ButtonSegment<CaptureSource>>[
                ButtonSegment<CaptureSource>(
                  value: CaptureSource.input,
                  label: Text('Input'),
                  icon: Icon(Icons.mic_rounded),
                ),
                ButtonSegment<CaptureSource>(
                  value: CaptureSource.resample,
                  label: Text('Resample'),
                  icon: Icon(Icons.graphic_eq_rounded),
                ),
              ],
              selected: <CaptureSource>{_source},
              onSelectionChanged: (v) => setState(() => _source = v.first),
            ),
            const SizedBox(height: 8),
            SegmentedButton<int>(
              segments: const <ButtonSegment<int>>[
                ButtonSegment<int>(value: 1, label: Text('Mono')),
                ButtonSegment<int>(value: 2, label: Text('Stereo')),
              ],
              selected: <int>{_channels},
              onSelectionChanged: (v) => setState(() => _channels = v.first),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: <Widget>[
                for (final sec in const <double>[5, 10, 30, 60])
                  ChoiceChip(
                    label: Text('max ${sec.round()} s'),
                    selected: _maxSeconds == sec,
                    onSelected: (_) => setState(() => _maxSeconds = sec),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<bool>(
              valueListenable: s.sampling,
              builder: (context, sampling, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  LampButton(
                    key: const ValueKey<String>('sample-rec'),
                    label: sampling ? 'STOP SAMPLING' : 'START SAMPLING',
                    icon: sampling ? Icons.stop_rounded : Icons.fiber_manual_record,
                    lit: sampling,
                    blink: sampling,
                    color: Pc.record,
                    onPressed: () => unawaited(sampling ? _stop() : _record()),
                  ),
                  const SizedBox(height: 6),
                  if (sampling)
                    ValueListenableBuilder<double>(
                      valueListenable: s.captureProgress,
                      builder: (context, p, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          LinearProgressIndicator(value: p),
                          const SizedBox(height: 4),
                          Text(
                            '${(p * _maxSeconds).toStringAsFixed(1)} s / '
                            '${_maxSeconds.round()} s',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            PageSection('Library (${samples.length}/${PeConst.maxSamples})'),
            if (samples.isEmpty)
              Text(
                'No samples yet. Record one above or import a WAV file.',
                style: TextStyle(color: Pc.textMuted),
              ),
            SizedBox(
              height: samples.isEmpty ? 0 : 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: <Widget>[
                  for (final m in samples)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        key: ValueKey<String>('sample-${m.slot}'),
                        avatar: s.isLoaded(m.slot)
                            ? null
                            : const Icon(Icons.warning_amber_rounded, size: 16),
                        label: Text('${pad3(m.slot + 1)} ${m.name}'),
                        selected: m.slot == sel,
                        onSelected: (_) => setState(() => _selected = m.slot),
                      ),
                    ),
                ],
              ),
            ),
            if (sel != null) ...<Widget>[
              const SizedBox(height: 12),
              SampleEditor(key: ValueKey<int>(sel), slot: sel),
            ],
          ],
        );
      },
    );
  }
}

enum _Marker { start, end, loop }

/// Waveform editor of one sample slot (start/end/loop markers, root note,
/// assign, slice, rename, import/export, delete).
class SampleEditor extends StatefulWidget {
  const SampleEditor({super.key, required this.slot});

  final int slot;

  @override
  State<SampleEditor> createState() => SampleEditorState();
}

class SampleEditorState extends State<SampleEditor> {
  _Marker? _drag;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final s = gb.sampler;
    final m = s.sample(widget.slot);
    if (m == null) return const SizedBox.shrink();
    final pts = m.points;
    final loaded = s.isLoaded(widget.slot);
    final hasAudio = s.audioOf(widget.slot) != null;
    final frames = m.frames <= 0 ? 1 : m.frames;
    String secs(int f) =>
        '${(f / (m.sampleRate <= 0 ? 48000 : m.sampleRate)).toStringAsFixed(3)} s';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '${pad3(m.slot + 1)} ${m.name}',
                style: PulseText.caption.copyWith(color: Pc.text),
              ),
            ),
            Text(
              '${m.channels == 2 ? 'Stereo' : 'Mono'} · ${m.sampleRate} Hz · '
              '${secs(m.frames)}',
              style: TextStyle(fontSize: 12, color: Pc.textMuted),
            ),
          ],
        ),
        if (!loaded)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              '⚠ Audio not loaded (e.g. after a browser reload). Re-import the '
              'WAV into this slot.',
              style: TextStyle(color: Pc.lcdText, fontSize: 12),
            ),
          ),
        const SizedBox(height: 8),
        SizedBox(
          height: 140,
          child: LayoutBuilder(
            builder: (context, c) {
              final w = c.maxWidth;
              final buckets = (w / 2).clamp(16, 600).round();
              final wave = hasAudio ? s.waveform(widget.slot, buckets) : Float32List(0);
              int frameAt(double x) =>
                  (x / w * frames).round().clamp(0, frames).toInt();
              return Semantics(
                label: 'Waveform. Start ${secs(pts.start)}, end ${secs(pts.end)}'
                    '${pts.loops ? ', loop ${secs(pts.loopStart)}' : ''}',
                child: GestureDetector(
                  onHorizontalDragStart: (d) {
                    final x = d.localPosition.dx;
                    final cand = <_Marker, double>{
                      _Marker.start: pts.start / frames * w,
                      _Marker.end: pts.end / frames * w,
                      if (pts.loops) _Marker.loop: pts.loopStart / frames * w,
                    };
                    _Marker? best;
                    var bestD = double.infinity;
                    cand.forEach((k, v) {
                      final dd = (v - x).abs();
                      if (dd < bestD) {
                        bestD = dd;
                        best = k;
                      }
                    });
                    _drag = best;
                  },
                  onHorizontalDragUpdate: (d) {
                    final f = frameAt(d.localPosition.dx);
                    final cur = s.sample(widget.slot)?.points ?? pts;
                    final next = switch (_drag) {
                      _Marker.start => cur.copyWith(start: f),
                      _Marker.end => cur.copyWith(end: f),
                      _Marker.loop => cur.copyWith(loopStart: f),
                      null => cur,
                    };
                    s.setPoints(widget.slot, next.clampTo(frames));
                    setState(() {});
                  },
                  onHorizontalDragEnd: (_) => _drag = null,
                  child: CustomPaint(
                    size: Size(w, 140),
                    painter: _WavePainter(
                      wave: wave,
                      start: pts.start / frames,
                      end: pts.end / frames,
                      loop: pts.loops ? pts.loopStart / frames : null,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Drag the markers: S = start, E = end, L = loop start.',
          style: TextStyle(color: Pc.textMuted, fontSize: 12),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Loop'),
          value: pts.loops,
          onChanged: (v) {
            s.setPoints(
              widget.slot,
              SamplePoints(
                start: pts.start,
                end: pts.end,
                loopStart: v ? pts.start : -1,
                rootNote: pts.rootNote,
              ).clampTo(frames),
            );
            setState(() {});
          },
        ),
        ValueStepper(
          label: 'ROOT NOTE',
          value: noteName(pts.rootNote),
          height: 48,
          onPrevious: pts.rootNote > 0
              ? () {
                  s.setPoints(widget.slot, pts.copyWith(rootNote: pts.rootNote - 1));
                  setState(() {});
                }
              : null,
          onNext: pts.rootNote < 127
              ? () {
                  s.setPoints(widget.slot, pts.copyWith(rootNote: pts.rootNote + 1));
                  setState(() {});
                }
              : null,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton.icon(
              key: const ValueKey<String>('assign-sample'),
              onPressed: () {
                s.assignToPart(widget.slot);
                gb.session.message.value =
                    '${m.name} → part ${gb.partEditor.partIndex + 1}';
              },
              icon: const Icon(Icons.piano_rounded),
              label: Text('Assign to part ${gb.partEditor.partIndex + 1}'),
            ),
            OutlinedButton.icon(
              onPressed: hasAudio ? () => unawaited(_slice(context, m)) : null,
              icon: const Icon(Icons.content_cut_rounded),
              label: const Text('Slice to pads…'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final n = await showTextInputDialog(
                  context,
                  title: 'Rename sample',
                  initial: m.name,
                  maxLength: 16,
                );
                if (n != null) s.rename(widget.slot, n);
              },
              icon: const Icon(Icons.edit_rounded),
              label: const Text('Rename'),
            ),
            OutlinedButton.icon(
              onPressed: () => unawaited(importWavFlow(context, slot: widget.slot)),
              icon: const Icon(Icons.file_upload_rounded),
              label: const Text('Import WAV here'),
            ),
            OutlinedButton.icon(
              onPressed: hasAudio
                  ? () async {
                      final path = await s.exportWav(widget.slot);
                      if (path != null) gb.session.message.value = 'Saved $path';
                    }
                  : null,
              icon: const Icon(Icons.file_download_rounded),
              label: const Text('Export WAV'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await confirm(
                  context,
                  title: 'Delete sample?',
                  message: '"${m.name}" is removed from the library (not undoable).',
                  action: 'Delete',
                  destructive: true,
                );
                if (ok) await s.delete(widget.slot);
              },
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Delete'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _slice(BuildContext context, SampleMeta m) async {
    final gb = SessionScope.of(context);
    final count = await showChoiceDialog<int>(
      context,
      title: 'Slice "${m.name}" into',
      values: const <int>[2, 4, 8, 16],
      labelOf: (n) => '$n slices',
    );
    if (count == null || !context.mounted) return;
    final assign = await confirm(
      context,
      title: 'Assign slices to parts?',
      message: 'Put the $count slices on parts '
          '${gb.partEditor.partIndex + 1}–'
          '${(gb.partEditor.partIndex + count).clamp(1, 16)} (sample oscillator).',
      action: 'Assign',
    );
    final r = await gb.sampler.slice(
      widget.slot,
      count,
      assignFromPart: assign ? gb.partEditor.partIndex : null,
    );
    gb.session.message.value = 'Created ${r.length} slices';
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.wave,
    required this.start,
    required this.end,
    required this.loop,
  });

  final Float32List wave;
  final double start;
  final double end;
  final double? loop;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()..color = Pc.lcdBackground,
    );
    final mid = size.height / 2;
    final n = wave.length ~/ 2;
    if (n > 0) {
      final w = size.width / n;
      for (var i = 0; i < n; i++) {
        final x = i * w;
        final inside = x >= start * size.width && x <= end * size.width;
        final p = Paint()
          ..color = inside ? Pc.lcdText : Pc.lcdDim
          ..strokeWidth = w < 1 ? 1 : w * 0.8;
        canvas.drawLine(
          Offset(x + w / 2, mid - wave[2 * i + 1] * mid * 0.95),
          Offset(x + w / 2, mid - wave[2 * i] * mid * 0.95),
          p,
        );
      }
    } else {
      final tp = TextPainter(
        text: TextSpan(
          text: 'No audio',
          style: TextStyle(color: Pc.lcdDim, fontSize: 12),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(8, mid - 8));
      tp.dispose();
    }
    void marker(double t, Color c, String label) {
      final x = t * size.width;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = c
          ..strokeWidth = 2,
      );
      canvas.drawRect(Rect.fromLTWH(x - 8, 0, 16, 16), Paint()..color = c);
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Colors.black,
            fontSize: 11,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x - tp.width / 2, 1));
      tp.dispose();
    }

    marker(start, Pc.play, 'S');
    marker(end, Pc.record, 'E');
    if (loop != null) marker(loop!, Pc.info, 'L');
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.wave != wave || old.start != start || old.end != end || old.loop != loop;
}
