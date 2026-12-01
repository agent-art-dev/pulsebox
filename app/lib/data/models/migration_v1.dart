import 'package:pulse_engine/pulse_engine.dart';

import 'default_kit.dart';
import 'json_utils.dart';
import 'part.dart';
import 'pattern.dart';
import 'project.dart';
import 'seq_step.dart';

/// Converts schema-1 data (Pulsebox v1: 8 patterns, 8 parts, 16 steps,
/// fixed voice/filter/MFX enums) directly to the current (v3) model.
///
/// v1 enums become table *queries* (resolved against the engine tables at
/// runtime): voice `kick` -> `'kick#kick'`, filter `lp` -> `'lpf#lowPass'`,
/// MFX `delay` -> `'delay'`. Parts 9..16 get the v2 default kit.
abstract final class MigrationV1 {
  static const Map<String, String> _voiceQueries = <String, String>{
    'kick': 'kick#kick',
    'snare': 'snare#snare',
    'hatClosed': 'hat closed|closed hat|closed#hat',
    'hatOpen': 'hat open|open hat|open#hat',
    'clap': 'clap#clap',
    'synthSaw': 'saw#synth',
    'synthSquare': 'square#synth',
    'synthSine': 'sine#synth',
    'synthNoise': 'noise#noise',
  };

  static const Map<String, String> _filterQueries = <String, String>{
    'lp': 'lpf 12|lpf|low#lowPass',
    'hp': 'hpf 12|hpf|high#highPass',
    'bp': 'bpf|band#bandPass',
  };

  static Project project(Map<String, Object?> json) {
    final patterns = asJsonList(json['patterns']);
    if (patterns.isEmpty) throw ProjectFormatException('no patterns (v1)');
    return Project(
      patterns: <GroovePattern>[
        for (final p in patterns) pattern(asJsonMap(p)),
      ],
      currentPatternIndex: readInt(json, 'currentPatternIndex', 0),
      patternSets: <List<int?>>[
        <int?>[for (var i = 0; i < patterns.length && i < 16; i++) i],
      ],
    );
  }

  static GroovePattern pattern(Map<String, Object?> json) {
    final partsJson = asJsonList(json['parts']);
    final stepsJson = asJsonList(json['steps']);
    final parts = <Part>[];
    for (var i = 0; i < PeConst.numParts; i++) {
      if (i < partsJson.length && i < 8) {
        final rows = i < stepsJson.length ? asJsonList(stepsJson[i]) : const <Object?>[];
        parts.add(_part(asJsonMap(partsJson[i]), rows));
      } else {
        parts.add(DefaultKit.v2Parts[i]); // old projects: pre-v3.1 kit
      }
    }
    final mfx = readString(json, 'mfxType', 'delay');
    final length = readInt(json, 'length', 16, min: 1, max: 16);
    return GroovePattern(
      name: readString(json, 'name', 'INIT'),
      bpm: readDouble(json, 'bpm', 120),
      swing: readDouble(json, 'swing', 0),
      lengthBars: 1,
      level: readDouble(json, 'masterLevel', 0.8),
      parts: parts,
      tableNames: <String, String>{
        PatternTable.mfx: mfx == 'reverb' ? 'reverb' : 'delay',
        PatternTable.groove: 'off',
        PatternTable.arp: 'up|gate',
      },
    ).copyWith(
      // v1 LENGTH < 16 cannot be represented in bars: steps beyond it are
      // dropped instead.
      parts: length < 16
          ? <Part>[
              for (final p in parts)
                p.copyWith(
                  steps: <SeqStep>[
                    for (var s = 0; s < PeConst.maxSteps; s++)
                      s < length ? p.steps[s] : SeqStep.off,
                  ],
                ),
            ]
          : null,
    );
  }

  static Part _part(Map<String, Object?> json, List<Object?> rows) {
    final voice = readString(json, 'voice', 'kick');
    final isDrum = const <String>{
      'kick',
      'snare',
      'hatClosed',
      'hatOpen',
      'clap',
    }.contains(voice);
    double r(String key, PartParam p) =>
        readDouble(json, key, p.defaultValue, min: p.min, max: p.max);
    final fxSend = readDouble(json, 'fxSend', 0, min: 0, max: 1);
    final modDepth = r('modDepth', PartParam.modDepth);
    final steps = <SeqStep>[
      for (var s = 0; s < PeConst.maxSteps; s++)
        if (s < rows.length && s < 16)
          _step(asJsonMap(rows[s]))
        else
          SeqStep.off,
    ];
    return Part.from(
      name: readString(json, 'name', 'PART'),
      values: <PartParam, double>{
        PartParam.level: r('level', PartParam.level),
        PartParam.pan: r('pan', PartParam.pan),
        PartParam.pitch: r('pitch', PartParam.pitch),
        PartParam.glide: r('glide', PartParam.glide),
        PartParam.oscEdit: r('oscEdit', PartParam.oscEdit),
        PartParam.cutoff: r('cutoff', PartParam.cutoff),
        PartParam.resonance: r('resonance', PartParam.resonance),
        PartParam.egInt: r('egInt', PartParam.egInt),
        PartParam.attack: r('attack', PartParam.attack),
        PartParam.decay: r('decay', PartParam.decay),
        PartParam.ampEg: readBool(json, 'ampEg', true) ? 1 : 0,
        PartParam.modDepth: modDepth,
        PartParam.modSpeed: r('modSpeed', PartParam.modSpeed),
        PartParam.mfxSend: fxSend >= 0.1 ? 1 : 0,
        PartParam.mute: readBool(json, 'muted', false) ? 1 : 0,
        PartParam.voiceAssign: VoiceAssign.mono1.value.toDouble(),
        PartParam.partKind: (isDrum ? PartKind.drum : PartKind.synth).value
            .toDouble(),
        PartParam.accentGroup: (isDrum ? AccentGroup.drum : AccentGroup.synth)
            .value
            .toDouble(),
      },
      tableNames: <PartParam, String>{
        PartParam.oscType: _voiceQueries[voice] ?? 'kick#kick',
        PartParam.filterType: isDrum
            ? 'off#off'
            : (_filterQueries[readString(json, 'filterType', 'lp')] ??
                  'lpf#lowPass'),
        PartParam.modType: modDepth > 0 ? 'lfo tri pitch|lfo|pitch' : 'off',
      },
      steps: steps,
      lastNote: isDrum ? 60 : 48,
    );
  }

  static SeqStep _step(Map<String, Object?> json) {
    if (!readBool(json, 'on', false)) return SeqStep.off;
    final gate = readDouble(json, 'gate', 0.5, min: 0, max: 1);
    return SeqStep.withNotes(
      <int>[readInt(json, 'note', 60, min: 0, max: 127)],
      velocity: readDouble(json, 'velocity', 0.8, min: 0, max: 1),
      gate: gate >= 1 ? 1 : gate,
      tie: gate >= 1,
    );
  }
}
