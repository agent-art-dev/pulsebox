import 'package:pulse_engine/pulse_engine.dart';

import 'part.dart';

/// The default 16-part kit of an INIT pattern.
///
/// v3: parts 1–10 are drum-kind (accent track "drum"), parts 11–16
/// synth-kind (accent track "synth"); closed and open hat share choke
/// group 1 (the open hat is cut by the closed hat).
///
/// FX routing ([parts], v3.1): every drum except the kick and every synth
/// except the bass feeds FX 1 (MFX SEND on, FX SELECT 0), like a typical
/// groovebox default, so the Master FX touch pad is audible on new
/// patterns and the factory content. [v2Parts] is the earlier kit (only
/// LEAD/PAD/CHORD/PLUCK/FX send): it fills parts that a stored or migrated
/// project does not contain, so OLD projects render exactly as before.
///
/// Table references are *queries* resolved against the engine tables at
/// runtime by `TableResolver`: alternatives separated by `|`, an optional
/// `#category` suffix ([OscCategory] / [FilterCategory] name) used as
/// fallback when no name matches.
abstract final class DefaultKit {
  static const int kick = 0;
  static const int snare = 1;
  static const int clap = 2;
  static const int closedHat = 3;
  static const int openHat = 4;
  static const int tom = 5;
  static const int perc = 6;
  static const int cymbal = 7;
  static const int rim = 8;
  static const int shaker = 9;
  static const int bass = 10;
  static const int lead = 11;
  static const int pad = 12;
  static const int chord = 13;
  static const int pluck = 14;
  static const int fx = 15;

  static Part _drum(
    String name,
    String osc, {
    Map<PartParam, double> values = const <PartParam, double>{},
    bool send = false,
  }) => Part.from(
    name: name,
    values: <PartParam, double>{
      PartParam.voiceAssign: VoiceAssign.mono1.value.toDouble(),
      PartParam.decay: 0.5,
      PartParam.partKind: PartKind.drum.value.toDouble(),
      PartParam.accentGroup: AccentGroup.drum.value.toDouble(),
      if (send) PartParam.mfxSend: 1,
      ...values,
    },
    tableNames: <PartParam, String>{
      PartParam.oscType: osc,
      PartParam.filterType: 'off#off',
      PartParam.modType: 'off',
    },
    lastNote: 60,
  );

  static Part _synth(
    String name,
    String osc,
    String filter,
    VoiceAssign voice, {
    Map<PartParam, double> values = const <PartParam, double>{},
    int lastNote = 48,
  }) => Part.from(
    name: name,
    values: <PartParam, double>{
      PartParam.voiceAssign: voice.value.toDouble(),
      PartParam.partKind: PartKind.synth.value.toDouble(),
      PartParam.accentGroup: AccentGroup.synth.value.toDouble(),
      ...values,
    },
    tableNames: <PartParam, String>{
      PartParam.oscType: osc,
      PartParam.filterType: filter,
      PartParam.modType: 'off',
    },
    lastNote: lastNote,
  );

  /// The 16 default parts (no steps) of new patterns, factory content and
  /// part add/init/remove: drums except KICK and synths except BASS feed
  /// FX 1.
  static final List<Part> parts = _kit(drumSends: true);

  /// The pre-v3.1 default kit (drums dry). Only for parts missing from
  /// stored/migrated projects (render equivalence of old projects).
  static final List<Part> v2Parts = _kit(drumSends: false);

  /// Parts that feed FX 1 in [parts].
  static const List<int> fxRouted = <int>[
    snare, clap, closedHat, openHat, tom, perc, cymbal, rim, shaker, //
    lead, pad, chord, pluck, fx,
  ];

  static List<Part> _kit({required bool drumSends}) => List<Part>.unmodifiable(<Part>[
    _drum('KICK', 'kick deep|kick 1|kick#kick', values: {PartParam.level: 0.95}),
    _drum('SNARE', 'snare tight|snare 1|snare#snare',
        values: {PartParam.level: 0.75}, send: drumSends),
    _drum('CLAP', 'clap#clap', values: {PartParam.level: 0.7}, send: drumSends),
    _drum('C.HAT', 'hat closed|closed hat|closed|chh#hat',
        values: {
          PartParam.level: 0.55,
          PartParam.pan: -0.1,
          PartParam.decay: 0.35,
          PartParam.chokeGroup: 1,
        },
        send: drumSends),
    _drum('O.HAT', 'hat open|open hat|open|ohh#hat',
        values: {
          PartParam.level: 0.5,
          PartParam.pan: 0.1,
          PartParam.chokeGroup: 1,
        },
        send: drumSends),
    _drum('TOM', 'tom low|low tom|tom#tom',
        values: {PartParam.level: 0.7}, send: drumSends),
    _drum('PERC', 'cowbell|conga|perc#perc',
        values: {PartParam.level: 0.55, PartParam.pan: 0.25}, send: drumSends),
    _drum('CYMBAL', 'crash|ride|cymbal#cymbal',
        values: {PartParam.level: 0.45}, send: drumSends),
    _drum('RIM', 'rim|clave|stick#perc',
        values: {PartParam.level: 0.6, PartParam.pan: -0.25}, send: drumSends),
    _drum('SHAKER', 'shaker|maracas|perc#perc',
        values: {PartParam.level: 0.45, PartParam.pan: 0.3}, send: drumSends),
    _synth('BASS', 'saw#synth', 'lpf 24|lp 24|lpf|low#lowPass', VoiceAssign.mono2,
        values: {
          PartParam.level: 0.75,
          PartParam.cutoff: 0.35,
          PartParam.resonance: 0.4,
          PartParam.egInt: 0.5,
          PartParam.decay: 0.35,
          PartParam.glide: 0.1,
        },
        lastNote: 36),
    _synth('LEAD', 'square|pulse#synth', 'lpf 12|lp 12|lpf|low#lowPass',
        VoiceAssign.mono1,
        values: {
          PartParam.level: 0.5,
          PartParam.cutoff: 0.6,
          PartParam.resonance: 0.25,
          PartParam.egInt: 0.3,
          PartParam.decay: 0.4,
          PartParam.mfxSend: 1,
        },
        lastNote: 60),
    _synth('PAD', 'supersaw|super saw|saw#synth', 'lpf 12|lp 12|lpf|low#lowPass',
        VoiceAssign.poly1,
        values: {
          PartParam.level: 0.45,
          PartParam.cutoff: 0.55,
          PartParam.attack: 0.5,
          PartParam.decay: 0.8,
          PartParam.mfxSend: 1,
        },
        lastNote: 60),
    _synth('CHORD', 'saw|pulse#synth', 'lpf 24|lp 24|lpf|low#lowPass',
        VoiceAssign.poly1,
        values: {
          PartParam.level: 0.5,
          PartParam.cutoff: 0.5,
          PartParam.resonance: 0.2,
          PartParam.egInt: 0.35,
          PartParam.decay: 0.45,
          PartParam.mfxSend: 1,
        },
        lastNote: 60),
    _synth('PLUCK', 'triangle|sine#synth', 'lpf 12|lp 12|lpf|low#lowPass',
        VoiceAssign.poly2,
        values: {
          PartParam.level: 0.55,
          PartParam.cutoff: 0.7,
          PartParam.decay: 0.3,
          PartParam.mfxSend: 1,
        },
        lastNote: 72),
    _synth('FX', 'noise white|noise#noise', 'bpf|band#bandPass', VoiceAssign.mono1,
        values: {
          PartParam.level: 0.35,
          PartParam.cutoff: 0.5,
          PartParam.resonance: 0.5,
          PartParam.attack: 0.4,
          PartParam.decay: 0.7,
          PartParam.mfxSend: 1,
        },
        lastNote: 60),
  ]);
}
