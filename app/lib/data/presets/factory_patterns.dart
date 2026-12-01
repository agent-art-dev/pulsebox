import 'package:pulse_engine/pulse_engine.dart';

import '../models/models.dart';

/// Factory content: ten demo patterns in different styles in slots A01–A10
/// (pattern-set group A, pads 1–10) – the last four show the v3 features
/// (accent tracks, legato gates, rolls, choke, odd meters, 8 bars, FX slots
/// and chains) – plus two demo songs (S01, S02). INIT patterns with the
/// default kit in all other slots.
///
/// Sounds are referenced by *table queries* (see `DefaultKit`, resolved by
/// `TableResolver` against the engine tables after start), so the patterns
/// adapt to whatever oscillator/filter/effect names the engine provides.
abstract final class FactoryPatterns {
  static const int count = 10;

  /// Number of factory songs (S01, S02).
  static const int songCount = 2;

  /// A fresh project with all factory patterns and songs.
  static Project project() => Project(
    patterns: patterns(),
    patternSets: <List<int?>>[
      <int?>[for (var i = 0; i < count; i++) i],
    ],
    songs: songs(),
  );

  static List<GroovePattern> patterns() => <GroovePattern>[
    deepHouse(),
    techno(),
    hipHop(),
    drumAndBass(),
    electro(),
    ambient(),
    acidLine(),
    oddSeven(),
    roller(),
    longHaul(),
  ];

  // Slot indices of the factory patterns.
  static const int _deepHouse = 0;
  static const int _techno = 1;
  static const int _electro = 4;
  static const int _ambient = 5;
  static const int _acid = 6;
  static const int _odd = 7;
  static const int _roller = 8;
  static const int _long = 9;

  /// The two demo songs.
  static List<Song> songs() => <Song>[pulseTour(), oddJourney()];

  /// S01: house → acid → warehouse, tempo-locked at 126 BPM, with a key
  /// change (note offset), recorded mutes and a filter sweep.
  static Song pulseTour() {
    const p = SongPosition.new;
    final positions = <SongPosition>[
      p(pattern: _deepHouse),
      p(pattern: _deepHouse, repeat: true), // one block: deep house ×2
      p(pattern: _acid),
      p(pattern: _acid, noteOffset: 3),
      p(pattern: _techno),
      p(pattern: _techno, mutes: 1 << DefaultKit.bass),
      p(pattern: _acid, noteOffset: -2),
      p(pattern: _deepHouse),
    ];
    // Cutoff sweep of the acid bass in position 3, mutes in position 4.
    final events = <SongEvent>[
      for (var i = 0; i < 8; i++)
        SongEvent(2, i * 96, SongEventType.param, <num>[
          DefaultKit.bass,
          PartParam.cutoff.value,
          0.2 + i * 0.07,
        ]),
      SongEvent(4, 0, SongEventType.mute, <num>[DefaultKit.closedHat, 1]),
      SongEvent(4, 384, SongEventType.mute, <num>[DefaultKit.closedHat, 0]),
      SongEvent(7, 576, SongEventType.mute, <num>[DefaultKit.kick, 1]),
    ];
    return Song(
      name: 'PULSE TOUR',
      bpm: 126,
      tempoLock: true,
      positions: positions,
      events: events,
      nextSong: 1,
    );
  }

  /// S02: odd meters into rolls and the long 8-bar pattern, with tempo
  /// changes per position and a final ritardando (tempo events).
  static Song oddJourney() {
    const p = SongPosition.new;
    return Song(
      name: 'ODD JOURNEY',
      bpm: 118,
      positions: <SongPosition>[
        p(pattern: _odd),
        p(pattern: _odd, noteOffset: 5),
        p(pattern: _roller, bpm: 124),
        p(pattern: _roller, bpm: 128),
        p(pattern: _electro),
        p(pattern: _long),
        p(pattern: _ambient),
      ],
      events: <SongEvent>[
        SongEvent(3, 0, SongEventType.rollHold, <num>[DefaultKit.snare, 1]),
        SongEvent(3, 96, SongEventType.rollHold, <num>[DefaultKit.snare, 0]),
        SongEvent(6, 1152, SongEventType.tempo, <num>[72]),
        SongEvent(6, 1344, SongEventType.tempo, <num>[64]),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // 1. Deep house – A minor, 124 BPM
  // -------------------------------------------------------------------------
  static GroovePattern deepHouse() {
    final b = _Builder(bars: 2);
    const k = DefaultKit.kick;
    b
      ..drum(k, 'X...x...x...x...')
      ..drum(DefaultKit.clap, '....x.......x...')
      ..drum(DefaultKit.closedHat, '.o.o.o.o.o.o.o.o')
      ..drum(DefaultKit.openHat, '..x...x...x...x.')
      ..drum(DefaultKit.shaker, 'oooooooooooooooo', soft: 0.3)
      ..drum(DefaultKit.rim, '................' '..........o..o..')
      ..set(DefaultKit.openHat, {PartParam.decay: 0.32})
      ..notes(DefaultKit.bass, {
        2: [33], 6: [33], 10: [36], 14: [31],
        18: [38], 22: [38], 26: [41], 30: [40],
      }, gate: 0.45)
      ..set(DefaultKit.bass, {PartParam.cutoff: 0.32, PartParam.egInt: 0.45})
      ..rename(DefaultKit.chord, 'STAB');
    final am7 = ChordSet.seventh.chordFor(Scale.minor, 57, 0);
    final dm7 = ChordSet.seventh.chordFor(Scale.minor, 57, 3);
    b
      ..notes(DefaultKit.chord, {
        3: am7, 10: am7, 19: dm7, 26: dm7, 29: dm7,
      }, gate: 0.3, velocity: 0.8)
      ..set(DefaultKit.chord, {
        PartParam.decay: 0.32,
        PartParam.resonance: 0.35,
      })
      ..motion(DefaultKit.chord, PartParam.cutoff, {
        0: 0.28, 12: 0.55, 20: 0.78, 31: 0.4,
      });
    return b.build(
      name: 'DEEP HOUSE',
      bpm: 124,
      key: 9,
      scale: Scale.minor,
      chordSet: ChordSet.seventh.index,
      swing: 0.08,
      grooveDepth: 0.35,
      tables: {
        PatternTable.mfx: 'tape delay|delay',
        PatternTable.groove: 'shuffle|swing|groove',
        PatternTable.arp: 'up|gate',
      },
    );
  }

  // -------------------------------------------------------------------------
  // 2. Techno – E minor, 130 BPM
  // -------------------------------------------------------------------------
  static GroovePattern techno() {
    final b = _Builder(bars: 2)
      ..osc(DefaultKit.kick, 'kick hard|kick punch|kick#kick')
      ..drum(DefaultKit.kick, 'X...X...X...X...')
      ..drum(DefaultKit.rim, '...x..x....x..x.', normal: 0.6)
      ..drum(DefaultKit.closedHat, 'oxoxoxoxoxoxoxox', normal: 0.75, soft: 0.4)
      ..drum(DefaultKit.openHat, '..x...x...x...x.')
      ..drum(DefaultKit.clap, '....o.......o...')
      ..drum(DefaultKit.perc, '................' '..........x....x', normal: 0.55)
      ..set(DefaultKit.openHat, {PartParam.decay: 0.38})
      ..notes(DefaultKit.bass, {
        for (var s = 0; s < 32; s++)
          if (s % 4 != 0) s: [s % 8 == 7 ? 40 : 28],
      }, gate: 0.3, velocity: 0.8)
      ..set(DefaultKit.bass, {
        PartParam.resonance: 0.55,
        PartParam.egInt: 0.35,
        PartParam.decay: 0.25,
        PartParam.glide: 0,
      })
      ..motion(DefaultKit.bass, PartParam.cutoff, {0: 0.18, 24: 0.5, 31: 0.3});
    final power = ChordSet.power.chordFor(Scale.minor, 52, 0);
    b
      ..rename(DefaultKit.chord, 'STAB')
      ..notes(DefaultKit.chord, {16: power, 22: power, 28: power},
          gate: 0.2, velocity: 0.75)
      ..set(DefaultKit.chord, {
        PartParam.decay: 0.25,
        PartParam.resonance: 0.5,
        PartParam.cutoff: 0.45,
      });
    final mfx = MfxMotion()
        .withPoint(0, on: false, x: 0.2, y: 0.3)
        .withPoint(27, on: false, x: 0.2, y: 0.3)
        .withPoint(28, on: true, x: 0.45, y: 0.6)
        .withPoint(31, on: true, x: 0.85, y: 0.85);
    return b.build(
      name: 'WAREHOUSE',
      bpm: 130,
      key: 4,
      scale: Scale.minor,
      mfxMotion: mfx,
      tables: {
        PatternTable.mfx: 'reverb hall|hall|reverb',
        PatternTable.groove: 'off',
        PatternTable.arp: 'up|gate',
      },
    );
  }

  // -------------------------------------------------------------------------
  // 3. Hip-hop – C minor, 88 BPM, heavy swing
  // -------------------------------------------------------------------------
  static GroovePattern hipHop() {
    final b = _Builder(bars: 2)
      ..osc(DefaultKit.kick, 'kick 808|808|kick deep|kick#kick')
      ..drum(DefaultKit.kick, 'X.....x...x.....' 'X..x......x..x..')
      ..drum(DefaultKit.snare, '....X.......X...')
      ..drum(DefaultKit.closedHat, 'x.o.x.o.x.o.x.o.', normal: 0.7, soft: 0.4)
      ..drum(DefaultKit.openHat, '................' '..............x.')
      ..drum(DefaultKit.rim, '................' '......o.........')
      ..set(DefaultKit.kick, {PartParam.decay: 0.65})
      ..rename(DefaultKit.bass, '808')
      ..osc(DefaultKit.bass, 'sine#synth')
      ..filter(DefaultKit.bass, 'off#off')
      ..set(DefaultKit.bass, {
        PartParam.decay: 0.75,
        PartParam.glide: 0.3,
        PartParam.egInt: 0,
        PartParam.cutoff: 1,
        PartParam.level: 0.85,
      })
      ..hold(DefaultKit.bass, 0, 3, [36])
      ..hold(DefaultKit.bass, 7, 2, [36])
      ..hold(DefaultKit.bass, 10, 4, [39])
      ..hold(DefaultKit.bass, 16, 3, [32])
      ..hold(DefaultKit.bass, 23, 2, [32])
      ..hold(DefaultKit.bass, 26, 4, [34])
      ..rename(DefaultKit.pluck, 'KEYS')
      ..set(DefaultKit.pluck, {
        PartParam.decay: 0.6,
        PartParam.cutoff: 0.55,
        PartParam.attack: 0.05,
        PartParam.level: 0.5,
      });
    final cm9 = ChordSet.add9.chordFor(Scale.minor, 48, 0);
    final abmaj7 = ChordSet.seventh.chordFor(Scale.minor, 48, 5);
    b
      ..hold(DefaultKit.pluck, 0, 6, cm9, velocity: 0.6)
      ..hold(DefaultKit.pluck, 16, 6, abmaj7.map((n) => n - 12).toList(),
          velocity: 0.6)
      ..set(DefaultKit.pluck, {PartParam.voiceAssign: 2});
    return b.build(
      name: 'DUSTY BOOM',
      bpm: 88,
      key: 0,
      scale: Scale.minor,
      chordSet: ChordSet.add9.index,
      swing: 0.3,
      tables: {
        PatternTable.mfx: 'tape delay|delay',
        PatternTable.groove: 'lazy|humanize|off',
        PatternTable.arp: 'up|gate',
      },
      grooveDepth: 0.4,
    );
  }

  // -------------------------------------------------------------------------
  // 4. Drum & bass – F minor, 172 BPM
  // -------------------------------------------------------------------------
  static GroovePattern drumAndBass() {
    final b = _Builder(bars: 2)
      ..drum(DefaultKit.kick, 'X.........x.....' 'X.........x..x..')
      ..drum(DefaultKit.snare, '....X.......X...' '....X..o....X..o', soft: 0.35)
      ..drum(DefaultKit.closedHat, 'x.x.x.x.x.x.x.x.', normal: 0.5)
      ..osc(DefaultKit.cymbal, 'ride|cymbal#cymbal')
      ..drum(DefaultKit.cymbal, '..o...o...o...o.', soft: 0.35)
      ..rename(DefaultKit.bass, 'REESE')
      ..osc(DefaultKit.bass, 'supersaw|super saw|saw#synth')
      ..set(DefaultKit.bass, {
        PartParam.resonance: 0.3,
        PartParam.egInt: 0.1,
        PartParam.decay: 0.9,
        PartParam.glide: 0.15,
      })
      ..hold(DefaultKit.bass, 0, 8, [29])
      ..hold(DefaultKit.bass, 8, 8, [32])
      ..hold(DefaultKit.bass, 16, 8, [37])
      ..hold(DefaultKit.bass, 24, 8, [36])
      ..motion(DefaultKit.bass, PartParam.cutoff, {
        for (var s = 0; s < 32; s += 4) s: s % 8 == 0 ? 0.2 : 0.42,
      });
    final fm7 = ChordSet.seventh.chordFor(Scale.minor, 53, 0);
    final dbmaj7 = ChordSet.seventh.chordFor(Scale.minor, 53, 5);
    b
      ..hold(DefaultKit.pad, 0, 16, fm7, velocity: 0.6)
      ..hold(DefaultKit.pad, 16, 16, dbmaj7.map((n) => n - 12).toList(),
          velocity: 0.6)
      ..set(DefaultKit.pad, {PartParam.attack: 0.55, PartParam.cutoff: 0.5});
    return b.build(
      name: 'LIQUID RUSH',
      bpm: 172,
      key: 5,
      scale: Scale.minor,
      tables: {
        PatternTable.mfx: 'reverb room|room|reverb',
        PatternTable.groove: 'off',
        PatternTable.arp: 'up|gate',
      },
    );
  }

  // -------------------------------------------------------------------------
  // 5. Electro – D minor, 112 BPM
  // -------------------------------------------------------------------------
  static GroovePattern electro() {
    final b = _Builder(bars: 2)
      ..osc(DefaultKit.kick, 'kick 808|808|kick#kick')
      ..drum(DefaultKit.kick, 'X.....x...x.....' 'X.....x...x..x..')
      ..drum(DefaultKit.clap, '....x.......x...')
      ..drum(DefaultKit.closedHat, 'xoxoxoxoxoxoxoxo', normal: 0.65, soft: 0.35)
      ..drum(DefaultKit.perc, '..x..x.....x....', normal: 0.55)
      ..drum(DefaultKit.tom, '................' '............x.o.')
      ..osc(DefaultKit.bass, 'square|pulse#synth')
      ..notes(DefaultKit.bass, {
        0: [38], 2: [38], 3: [50], 6: [38], 8: [41], 10: [38], 11: [50], 14: [36],
        16: [38], 18: [38], 19: [50], 22: [38], 24: [43], 26: [41], 27: [45],
        30: [36],
      }, gate: 0.4)
      ..set(DefaultKit.bass, {PartParam.cutoff: 0.4, PartParam.resonance: 0.45})
      ..osc(DefaultKit.lead, 'sync|pulse|square#synth')
      ..ifx(DefaultKit.lead, 'bitcrusher|crush|lofi|distortion')
      ..set(DefaultKit.lead, {PartParam.ifxOn: 1, PartParam.ifxEdit: 0.3});
    final penta = Scale.minorPentatonic.notes(62, 8);
    b
      ..notes(DefaultKit.lead, {
        for (var s = 16; s < 32; s += 2) s: [penta[(s ~/ 2) % penta.length]],
      }, gate: 0.35, velocity: 0.7)
      ..motion(DefaultKit.lead, PartParam.oscEdit, {16: 0.2, 31: 0.85});
    return b.build(
      name: 'ROBO FUNK',
      bpm: 112,
      key: 2,
      scale: Scale.minor,
      tables: {
        PatternTable.mfx: 'ping pong|delay',
        PatternTable.groove: 'push|off',
        PatternTable.arp: 'up|gate',
      },
      grooveDepth: 0.3,
    );
  }

  // -------------------------------------------------------------------------
  // 6. Ambient chords – F major, 80 BPM, 4 bars
  // -------------------------------------------------------------------------
  static GroovePattern ambient() {
    final b = _Builder(bars: 4);
    const scale = Scale.major;
    final chords = <List<int>>[
      ChordSet.seventh.chordFor(scale, 53, 0), // Fmaj7
      ChordSet.seventh.chordFor(scale, 53, 2), // Am7
      ChordSet.seventh.chordFor(scale, 53, 5).map((n) => n - 12).toList(), // Dm7
      ChordSet.seventh.chordFor(scale, 53, 3).map((n) => n - 12).toList(), // Bbmaj7
    ];
    for (var bar = 0; bar < 4; bar++) {
      b.hold(DefaultKit.pad, bar * 16, 16, chords[bar], velocity: 0.55);
      final tones = chords[bar];
      b.notes(DefaultKit.pluck, {
        bar * 16 + 0: [tones[0] + 12],
        bar * 16 + 3: [tones[2] + 12],
        bar * 16 + 6: [tones[1] + 12],
        bar * 16 + 10: [tones[3] + 12],
        bar * 16 + 13: [tones[2] + 24],
      }, gate: 0.3, velocity: 0.5);
    }
    b
      ..set(DefaultKit.pad, {
        PartParam.attack: 0.7,
        PartParam.decay: 0.9,
        PartParam.level: 0.5,
      })
      ..motion(DefaultKit.pad, PartParam.cutoff, {0: 0.3, 32: 0.7, 63: 0.35})
      ..set(DefaultKit.pluck, {PartParam.decay: 0.45, PartParam.level: 0.4})
      ..motion(DefaultKit.pluck, PartParam.pan, {0: -0.5, 16: 0.5, 32: -0.3, 48: 0.4})
      ..drum(DefaultKit.kick, 'o...............', soft: 0.6)
      ..set(DefaultKit.kick, {PartParam.decay: 0.7})
      ..drum(DefaultKit.shaker, '....o.......o...', soft: 0.3)
      ..hold(DefaultKit.fx, 48, 16, [60], velocity: 0.5)
      ..set(DefaultKit.fx, {PartParam.attack: 0.85, PartParam.level: 0.25});
    final mfx = MfxMotion().withPoint(0, on: true, x: 0.6, y: 0.7);
    return b.build(
      name: 'CLOUD CHORDS',
      bpm: 80,
      key: 5,
      scale: scale,
      chordSet: ChordSet.seventh.index,
      mfxHold: true,
      mfxMotion: mfx,
      tables: {
        PatternTable.mfx: 'reverb hall|hall|reverb',
        PatternTable.groove: 'off',
        PatternTable.arp: 'up|gate',
      },
    );
  }
}

// ---------------------------------------------------------------------------
// v3 showcase patterns (A07–A10)
// ---------------------------------------------------------------------------

/// 7. Acid line – A minor, 126 BPM: synth accent track, legato slides
/// (gate ≥ 1), roll on the hats, choked hats, drive FX chain.
GroovePattern acidLine() {
  final b = _Builder(bars: 2)
    ..osc(DefaultKit.kick, 'kick hard|kick punch|kick#kick')
    ..drum(DefaultKit.kick, 'X...X...X...X...')
    ..drum(DefaultKit.clap, '....x.......x...')
    ..drum(DefaultKit.closedHat, 'x.xxx.xxx.xxx.xx', normal: 0.6)
    ..drum(DefaultKit.openHat, '......x.......x.')
    ..roll(DefaultKit.closedHat, '................' '............x.x.')
    ..rename(DefaultKit.bass, 'ACID')
    ..osc(DefaultKit.bass, 'saw#synth')
    ..set(DefaultKit.bass, {
      PartParam.cutoff: 0.28,
      PartParam.resonance: 0.78,
      PartParam.egInt: 0.6,
      PartParam.decay: 0.3,
      PartParam.drive: 0.45,
      PartParam.glide: 0.25,
      PartParam.glideMode: 1,
      PartParam.mfxSend: 1,
      PartParam.fxSelect: 1,
    })
    ..notes(DefaultKit.bass, {
      0: [33], 2: [45], 3: [33], 6: [36], 8: [33], 10: [43], 11: [45],
      14: [40], 16: [33], 18: [45], 20: [33], 22: [48], 24: [47], 26: [45],
      28: [43], 30: [40],
    }, gate: 0.45)
    // Slides: gates >= 1 play legato into the next note.
    ..gate(DefaultKit.bass, const [2, 10, 22, 24, 26], 1.0)
    ..gate(DefaultKit.bass, const [14], 1.5)
    ..motion(DefaultKit.bass, PartParam.cutoff, {0: 0.22, 16: 0.45, 31: 0.3})
    ..accent(AccentGroup.synth, '..x...x...xx..x.' '..x..x..x...x..x', level: 0.7)
    ..accent(AccentGroup.drum, 'x.......x.......', level: 0.4);
  return b.build(
    name: 'ACID LINE',
    bpm: 126,
    key: 9,
    scale: Scale.minor,
    tables: {
      PatternTable.groove: 'off',
      PatternTable.arp: 'up|gate',
    },
    fx: <FxSlot>[
      FxSlot(typeName: 'bpm delay|delay', p1: 0.6, p2: 0.35, on: false),
      FxSlot(typeName: 'drive|distortion', p1: 0.55, p2: 0.6),
      FxSlot(typeName: 'reverb room|room|reverb', p1: 0.35, p2: 0.25),
    ],
    fxChain: FxChain.b2c,
  );
}

/// 8. Odd seven – D dorian, 118 BPM, 7/8 (last step 14) over 4 bars
/// (grids are 16 wide; steps 15/16 of each bar are hidden):
/// drum accents, chords, and a pluck slider-scale melody.
GroovePattern oddSeven() {
  final b = _Builder(bars: 4)
    ..drum(DefaultKit.kick, 'x.....x...x.....')
    ..drum(DefaultKit.snare, '....x.....x.....', normal: 0.8)
    ..drum(DefaultKit.closedHat, 'x.x.x.x.x.x.x...', normal: 0.6)
    ..drum(DefaultKit.rim, '..x.....x.......', normal: 0.5)
    ..drum(DefaultKit.perc, '.......x....x...', normal: 0.45)
    ..accent(AccentGroup.drum, 'x.....x...x.....', level: 0.5);
  final chords = <List<int>>[
    ChordSet.seventh.chordFor(Scale.dorian, 50, 0),
    ChordSet.seventh.chordFor(Scale.dorian, 50, 3),
    ChordSet.seventh.chordFor(Scale.dorian, 50, 4),
    ChordSet.seventh.chordFor(Scale.dorian, 50, 0),
  ];
  for (var bar = 0; bar < 4; bar++) {
    b.notes(DefaultKit.chord, {bar * 16: chords[bar], bar * 16 + 8: chords[bar]},
        gate: 3, velocity: 0.7);
    final t = chords[bar];
    b.notes(DefaultKit.pluck, {
      bar * 16 + 2: [t[1] + 12],
      bar * 16 + 5: [t[2] + 12],
      bar * 16 + 9: [t[3] + 12],
      bar * 16 + 12: [t[0] + 24],
    }, gate: 0.4, velocity: 0.55);
    b.notes(DefaultKit.bass, {bar * 16: [t[0] - 12], bar * 16 + 10: [t[0] - 12]},
        gate: 0.8);
  }
  b.set(DefaultKit.chord, {PartParam.cutoff: 0.5, PartParam.decay: 0.6});
  return b.build(
    name: 'ODD SEVEN',
    bpm: 118,
    key: 2,
    scale: Scale.dorian,
    chordSet: ChordSet.seventh.index,
    lastStep: 14,
    arpScale: ArpScale.dorian,
    tables: {
      PatternTable.mfx: 'tape delay|delay',
      PatternTable.groove: 'off',
      PatternTable.arp: 'up|gate',
    },
  );
}

/// 9. Roller – F minor, 128 BPM: per-step rolls (3 hits), choked hats,
/// FX chain delay → reverb.
GroovePattern roller() {
  final b = _Builder(bars: 2)
    ..drum(DefaultKit.kick, 'X...X...X...X..x')
    ..drum(DefaultKit.snare, '....x.......x...' '....x.......xxxx', soft: 0.4)
    ..roll(DefaultKit.snare, '................' '............xxxx')
    ..drum(DefaultKit.closedHat, 'xxxxxxxxxxxxxxxx', normal: 0.55)
    ..roll(DefaultKit.closedHat, '...x.......x....')
    ..drum(DefaultKit.openHat, '..x...x...x...x.')
    ..drum(DefaultKit.tom, '................' '.........x.x.x..')
    ..set(DefaultKit.snare, {PartParam.mfxSend: 1, PartParam.fxSelect: 1})
    ..notes(DefaultKit.bass, {
      0: [29], 3: [29], 6: [32], 8: [29], 11: [36], 14: [34],
      16: [29], 19: [29], 22: [32], 24: [37], 27: [36], 30: [34],
    }, gate: 0.6)
    ..accent(AccentGroup.drum, 'x...x...x...x...', level: 0.6);
  return b.build(
    name: 'ROLLER',
    bpm: 128,
    key: 5,
    scale: Scale.minor,
    rollType: 3,
    tables: {
      PatternTable.groove: 'off',
      PatternTable.arp: 'up|gate',
    },
    fx: <FxSlot>[
      FxSlot(typeName: 'reverb hall|hall|reverb', p1: 0.5, p2: 0.4, on: false),
      FxSlot(typeName: 'bpm delay|delay', p1: 0.5, p2: 0.45),
      FxSlot(typeName: 'reverb hall|hall|reverb', p1: 0.6, p2: 0.35),
    ],
    fxChain: FxChain.b2c,
  );
}

/// 10. Long haul – C minor, 100 BPM, 8 bars (128 steps): a 16-step pad
/// gate per bar pair, bass line, fills with rolls in the last bar.
GroovePattern longHaul() {
  final b = _Builder(bars: 8);
  final prog = <List<int>>[
    ChordSet.seventh.chordFor(Scale.minor, 48, 0),
    ChordSet.seventh.chordFor(Scale.minor, 48, 5).map((n) => n - 12).toList(),
    ChordSet.seventh.chordFor(Scale.minor, 48, 3).map((n) => n - 12).toList(),
    ChordSet.seventh.chordFor(Scale.minor, 48, 4).map((n) => n - 12).toList(),
  ];
  for (var i = 0; i < 4; i++) {
    b.notes(DefaultKit.pad, {i * 32: prog[i]}, gate: 31.5, velocity: 0.55);
    b.notes(DefaultKit.bass, {
      i * 32: [prog[i][0] - 12],
      i * 32 + 6: [prog[i][0] - 12],
      i * 32 + 16: [prog[i][0] - 12],
      i * 32 + 22: [prog[i][2] - 12],
    }, gate: 2.5);
  }
  b
    ..drum(DefaultKit.kick, 'x.......x.......')
    ..drum(DefaultKit.snare, '....x.......x...', normal: 0.7)
    ..drum(DefaultKit.shaker, 'o.o.o.o.o.o.o.o.', soft: 0.35)
    ..drum(DefaultKit.closedHat, '................' * 7 + '..x.x.x.x.x.xxxx', normal: 0.6)
    ..roll(DefaultKit.closedHat, '................' * 7 + '............xxxx')
    ..set(DefaultKit.pad, {
      PartParam.attack: 0.6,
      PartParam.decay: 0.85,
      PartParam.mfxSend: 1,
      PartParam.fxSelect: 2,
    })
    ..motion(DefaultKit.pad, PartParam.cutoff, {0: 0.3, 64: 0.75, 127: 0.35});
  return b.build(
    name: 'LONG HAUL',
    bpm: 100,
    key: 0,
    scale: Scale.minor,
    tables: {
      PatternTable.mfx: 'tape delay|delay',
      PatternTable.groove: 'off',
      PatternTable.arp: 'up|gate',
    },
  );
}

/// Small DSL for writing factory patterns.
final class _Builder {
  _Builder({required this.bars});

  final int bars;
  final List<Part> parts = List<Part>.of(DefaultKit.parts);

  int get _steps => bars * PeConst.stepsPerBar;

  /// Drum steps from a string: `X` accent, `x` normal, `o` soft, `.` off.
  /// Spaces are ignored; shorter strings repeat to fill all bars.
  void drum(
    int part,
    String pattern, {
    double accent = 1.0,
    double normal = 0.85,
    double soft = 0.5,
  }) {
    final p = pattern.replaceAll(' ', '');
    var steps = parts[part].steps;
    for (var s = 0; s < _steps; s++) {
      final c = p[s % p.length];
      final v = switch (c) {
        'X' => accent,
        'x' => normal,
        'o' => soft,
        _ => -1.0,
      };
      if (v >= 0) {
        steps = <SeqStep>[...steps]
          ..[s] = SeqStep.withNotes(const <int>[60], velocity: v, gate: 0.5);
      }
    }
    parts[part] = parts[part].copyWith(steps: steps);
  }

  void notes(
    int part,
    Map<int, List<int>> steps, {
    double gate = 0.5,
    double velocity = 0.85,
  }) {
    var p = parts[part];
    for (final e in steps.entries) {
      if (e.key < 0 || e.key >= PeConst.maxSteps) continue;
      p = p.withStep(
        e.key,
        SeqStep.withNotes(e.value, velocity: velocity, gate: gate),
      );
    }
    if (steps.isNotEmpty) {
      p = p.copyWith(lastNote: steps.values.first.first);
    }
    parts[part] = p;
  }

  /// A held note/chord over [length] steps (tied).
  void hold(
    int part,
    int start,
    int length,
    List<int> notes, {
    double velocity = 0.8,
  }) {
    var p = parts[part];
    for (var i = 0; i < length; i++) {
      final s = start + i;
      if (s >= PeConst.maxSteps) break;
      final last = i == length - 1;
      p = p.withStep(
        s,
        SeqStep.withNotes(notes, velocity: velocity, gate: 0.9, tie: !last),
      );
    }
    parts[part] = p.copyWith(lastNote: notes.first);
  }

  /// Sets the gate (steps) of existing steps [steps] of [part].
  void gate(int part, List<int> steps, double gate) {
    var p = parts[part];
    for (final s in steps) {
      if (p.steps[s].on) p = p.withStep(s, p.steps[s].copyWith(gate: gate));
    }
    parts[part] = p;
  }

  /// Per-step roll lane from a grid (`x` = roll, `.` = none); repeats like
  /// [drum].
  void roll(int part, String pattern) {
    final g = pattern.replaceAll(' ', '');
    var p = parts[part];
    for (var s = 0; s < _steps; s++) {
      if (g[s % g.length] == 'x') p = p.withMotionPoint(PartParam.roll, s, 1);
    }
    parts[part] = p;
  }

  AccentTrack accentDrum = AccentTrack.empty;
  AccentTrack accentSynth = AccentTrack.empty;

  /// Accent track [group] from a grid (`x` = accent); repeats like [drum].
  void accent(AccentGroup group, String pattern, {double level = 0.5}) {
    final g = pattern.replaceAll(' ', '');
    final steps = <bool>[
      for (var s = 0; s < PeConst.maxSteps; s++)
        s < _steps && g[s % g.length] == 'x',
    ];
    final t = AccentTrack(steps: steps, level: level);
    if (group == AccentGroup.synth) {
      accentSynth = t;
    } else {
      accentDrum = t;
    }
  }

  void set(int part, Map<PartParam, double> values) {
    var p = parts[part];
    for (final e in values.entries) {
      p = p.withParam(e.key, e.value);
    }
    parts[part] = p;
  }

  void rename(int part, String name) =>
      parts[part] = parts[part].copyWith(name: name);

  void _table(int part, PartParam param, String query) {
    final names = Map<PartParam, String>.of(parts[part].tableNames)
      ..[param] = query;
    parts[part] = parts[part].copyWith(tableNames: names);
  }

  void osc(int part, String query) => _table(part, PartParam.oscType, query);
  void filter(int part, String query) =>
      _table(part, PartParam.filterType, query);
  void ifx(int part, String query) => _table(part, PartParam.ifxType, query);
  void mod(int part, String query) => _table(part, PartParam.modType, query);

  /// Motion points (engine units) + motion sequence mode.
  void motion(
    int part,
    PartParam param,
    Map<int, double> points, {
    MotionSeqMode mode = MotionSeqMode.smooth,
  }) {
    var p = parts[part];
    for (final e in points.entries) {
      p = p.withMotionPoint(param, e.key, e.value);
    }
    parts[part] = p.withParam(PartParam.motionSeq, mode.value.toDouble());
  }

  GroovePattern build({
    required String name,
    required double bpm,
    required int key,
    required Scale scale,
    required Map<String, String> tables,
    int chordSet = 0,
    double swing = 0,
    double grooveDepth = 0.5,
    bool mfxHold = false,
    MfxMotion? mfxMotion,
    int lastStep = 16,
    int rollType = 2,
    List<FxSlot>? fx,
    FxChain fxChain = FxChain.parallel,
    ArpScale arpScale = ArpScale.chromatic,
  }) => GroovePattern(
    name: name,
    bpm: bpm,
    swing: swing,
    lengthBars: bars,
    key: key,
    scale: scale,
    chordSet: chordSet,
    grooveDepth: grooveDepth,
    mfxHold: mfxHold,
    parts: parts,
    fx: fx,
    mfxMotion: mfxMotion,
    tableNames: tables,
    lastStep: lastStep,
    rollType: rollType,
    accentDrum: accentDrum,
    accentSynth: accentSynth,
    fxChain: fxChain,
    arpScale: arpScale,
  );
}
