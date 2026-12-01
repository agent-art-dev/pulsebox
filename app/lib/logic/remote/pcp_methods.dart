import 'dart:async';

import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox.dart';
import 'pcp_protocol.dart';

/// Runs an agent mutation with echo suppression (see AgentLinkController).
typedef AgentRunner = T Function<T>(T Function() action);

/// Reports an agent action in words (activity line; [announce] = also show
/// it as a session message, rate-limited).
typedef AgentReporter = void Function(String text, {bool announce});

/// The PCP request handlers (server → app), independent of the transport.
///
/// Every handler is synchronous, validates its params (throwing
/// [PcpError] -32602 with detail) and returns a JSON-encodable result.
final class PcpMethods {
  PcpMethods(this._gb, {required this.runAsAgent, required this.report});

  final Groovebox _gb;
  final AgentRunner runAsAgent;
  final AgentReporter report;

  /// Note-off timers of `notes.play`, keyed by (part, note).
  final Map<(int, int), Timer> _noteTimers = <(int, int), Timer>{};

  static const int _lastPattern = Project.patternCount - 1;
  static const int _lastPart = PeConst.numParts - 1;

  /// Method names handled here.
  static const List<String> methods = <String>[
    'session.getState',
    'tables.get',
    'project.get',
    'pattern.get',
    'pattern.put',
    'pattern.select',
    'transport.play',
    'transport.stop',
    'notes.play',
    'part.select',
    // v3
    'transport.pause',
    'transport.resume',
    'song.get',
    'song.put',
    'song.select',
  ];

  Object? handle(String method, Object? rawParams) {
    if (!methods.contains(method)) {
      throw PcpError(
        PcpErrorCode.methodNotFound,
        'Method not found: $method',
        <String, Object?>{'methods': methods},
      );
    }
    final p = PcpParams(rawParams);
    return switch (method) {
      'session.getState' => _getState(),
      'tables.get' => _tables(),
      'project.get' => _project(),
      'pattern.get' => _patternGet(p),
      'pattern.put' => _patternPut(p),
      'pattern.select' => _patternSelect(p),
      'transport.play' => _play(),
      'transport.stop' => _stop(),
      'notes.play' => _notesPlay(p),
      'part.select' => _partSelect(p),
      'transport.pause' => _pause(),
      'transport.resume' => _resume(),
      'song.get' => _songGet(p),
      'song.put' => _songPut(p),
      'song.select' => _songSelect(p),
      _ => throw PcpError(
        PcpErrorCode.methodNotFound,
        'Method not found: $method',
        <String, Object?>{'methods': methods},
      ),
    };
  }

  // ---- reads -----------------------------------------------------------------

  Map<String, Object?> _getState() {
    final s = _gb.session;
    return <String, Object?>{
      'playing': s.isPlaying,
      'patternIndex': s.currentPatternIndex,
      'step': s.readouts.playhead.value,
      'bpm': s.pattern.bpm,
      'selectedPart': s.selectedPart,
      'schemaVersion': pcpSchemaVersion,
      'playingPatternIndex': s.playingPatternIndex.value,
      'queuedPatternIndex': s.queuedPatternIndex.value,
      'recording': s.isRecording,
      'patternName': s.pattern.name,
      'paused': s.paused.value,
      'songIndex': s.project.currentSongIndex,
      'songPlaying': _gb.songs.playing.value,
      'songPosition': _gb.songs.position.value,
    };
  }

  Map<String, Object?> _tables() {
    final t = _gb.session.tables;
    return <String, Object?>{
      for (final table in PeTable.values)
        table.name: <Object?>[
          for (final e in t[table])
            <String, Object?>{'name': e.name, 'category': e.category},
        ],
    };
  }

  Map<String, Object?> _project() {
    report('Agent read the project');
    // Sample metadata only; sample audio is never sent.
    return _gb.session.project.toJson();
  }

  Map<String, Object?> _patternGet(PcpParams p) {
    final index = p.requireInt('index', 0, _lastPattern);
    final pattern = _gb.session.patternAt(index);
    report('Agent read pattern ${_label(index, pattern)}');
    return pattern.toJson();
  }

  // ---- writes ----------------------------------------------------------------

  Map<String, Object?> _patternPut(PcpParams p) {
    final index = p.requireInt('index', 0, _lastPattern);
    final json = p.requireObject('pattern');
    final select = p.optionalBool('select', false);
    final commit = p.optionalChoice('commit', const <String>[
      'now',
      'loopEnd',
    ], 'loopEnd');
    final label = p.optionalString('undoLabel', maxLength: 80);
    final version = p.optionalInt('schemaVersion', 2, 3, pcpSchemaVersion);
    _checkWritable();
    validatePatternJson(json);
    final GroovePattern pattern;
    try {
      pattern = Project.patternFromJson(json, version: version);
    } on Object catch (e) {
      throw PcpError(
        PcpErrorCode.invalidParams,
        'Invalid params: "pattern" could not be read ($e)',
        <String, Object?>{'field': 'pattern'},
      );
    }
    final s = _gb.session;
    final undoLabel = (label == null || label.trim().isEmpty)
        ? 'Agent edit'
        : label.trim();
    runAsAgent<void>(
      () => s.replacePattern(
        index,
        pattern,
        select: select,
        commitAtLoopEnd: commit == 'loopEnd',
        undoLabel: undoLabel,
      ),
    );
    final queued = s.queuedPatternIndex.value == index;
    report(
      'Agent replaced pattern ${_label(index, s.patternAt(index))}',
      announce: true,
    );
    return <String, Object?>{
      'ok': true,
      'index': index,
      'name': s.patternAt(index).name,
      'selected': s.currentPatternIndex == index,
      'queued': queued,
      'undoLabel': undoLabel,
    };
  }

  Map<String, Object?> _patternSelect(PcpParams p) {
    final index = p.requireInt('index', 0, _lastPattern);
    final commit = p.optionalChoice('commit', const <String>[
      'now',
      'loopEnd',
    ], 'loopEnd');
    runAsAgent<void>(
      () => _gb.patterns.select(index, immediate: commit == 'now'),
    );
    final s = _gb.session;
    final queued = s.queuedPatternIndex.value == index;
    report(
      'Agent selected pattern ${_label(index, s.patternAt(index))}'
      '${queued ? ' (at loop end)' : ''}',
    );
    return <String, Object?>{'ok': true, 'index': index, 'queued': queued};
  }

  Map<String, Object?> _play() {
    runAsAgent<void>(_gb.transport.play);
    report('Agent started playback');
    return <String, Object?>{'ok': true, 'playing': _gb.session.isPlaying};
  }

  Map<String, Object?> _stop() {
    runAsAgent<void>(_gb.transport.stop);
    report('Agent stopped playback');
    return <String, Object?>{'ok': true, 'playing': _gb.session.isPlaying};
  }

  Map<String, Object?> _notesPlay(PcpParams p) {
    final part = p.requireInt('part', 0, _lastPart);
    final raw = p.requireList('notes', minLength: 1, maxLength: 8);
    final notes = <int>[];
    for (var i = 0; i < raw.length; i++) {
      final n = raw[i];
      if (n is num && n.isFinite && n == n.roundToDouble() && n >= 0 && n <= 127) {
        notes.add(n.toInt());
      } else {
        throw PcpError.invalid('notes[$i]', 'a MIDI note 0..127', n);
      }
    }
    final velocity = p.optionalDouble('velocity', 0, 1, 0.8);
    final durationMs = p.optionalInt('durationMs', 10, 10000, 800);
    final cmds = _gb.session.commands;
    for (final n in notes.toSet()) {
      // Audition only: sent straight to the engine, not recorded.
      _noteTimers.remove((part, n))?.cancel();
      cmds.noteOn(part, n, velocity);
      _noteTimers[(part, n)] = Timer(Duration(milliseconds: durationMs), () {
        _noteTimers.remove((part, n));
        cmds.noteOff(part, n);
      });
    }
    report(
      'Agent played ${notes.map(noteName).join(' ')} on part '
      '${part + 1} (${_gb.session.pattern.parts[part].name})',
    );
    return <String, Object?>{'ok': true};
  }

  Map<String, Object?> _partSelect(PcpParams p) {
    final part = p.requireInt('part', 0, _lastPart);
    runAsAgent<void>(() => _gb.partEditor.selectPart(part));
    report(
      'Agent selected part ${part + 1} '
      '(${_gb.session.pattern.parts[part].name})',
    );
    return <String, Object?>{'ok': true, 'part': part};
  }

  void _checkWritable() {
    if (_gb.session.settings.writeProtect) {
      throw const PcpError(
        PcpErrorCode.appState,
        'Memory protect is on: the app refuses writes',
      );
    }
  }

  Map<String, Object?> _pause() {
    runAsAgent<void>(_gb.transport.pause);
    report('Agent paused playback');
    return <String, Object?>{'ok': true, 'paused': _gb.session.paused.value};
  }

  Map<String, Object?> _resume() {
    runAsAgent<void>(_gb.transport.resume);
    report('Agent resumed playback');
    return <String, Object?>{'ok': true, 'playing': _gb.session.isPlaying};
  }

  static const int _lastSong = Project.songCount - 1;

  Map<String, Object?> _songGet(PcpParams p) {
    final index = p.optionalInt(
      'index',
      0,
      _lastSong,
      _gb.session.project.currentSongIndex,
    );
    final song = _gb.session.project.songs[index];
    report('Agent read song ${Project.songLabel(index)}');
    return <String, Object?>{
      'index': index,
      'song': song.toJson(),
      'summary': _gb.songs.summary(index),
      'seconds': song.isEmpty ? 0 : _gb.songs.songSeconds(index: index),
    };
  }

  Map<String, Object?> _songPut(PcpParams p) {
    final index = p.requireInt('index', 0, _lastSong);
    final json = p.requireObject('song');
    final label = p.optionalString('undoLabel', maxLength: 80);
    _checkWritable();
    final positions = json['positions'];
    if (positions != null &&
        (positions is! List<Object?> || positions.length > Song.maxPositions)) {
      throw PcpError.invalid(
        'song.positions',
        'an array of at most ${Song.maxPositions} positions',
        positions,
      );
    }
    final events = json['events'];
    if (events != null &&
        (events is! List<Object?> || events.length > Song.maxEvents)) {
      throw PcpError.invalid(
        'song.events',
        'an array of at most ${Song.maxEvents} events',
        events,
      );
    }
    final Song song;
    try {
      song = Song.fromJson(json);
    } on Object catch (e) {
      throw PcpError(
        PcpErrorCode.invalidParams,
        'Invalid params: "song" could not be read ($e)',
        <String, Object?>{'field': 'song'},
      );
    }
    final undoLabel = (label == null || label.trim().isEmpty)
        ? 'Agent song edit'
        : label.trim();
    runAsAgent<void>(
      () => _gb.session.updateProject(
        (proj) => proj.withSong(index, song),
        undoLabel: undoLabel,
      ),
    );
    report('Agent replaced song ${Project.songLabel(index)}', announce: true);
    return <String, Object?>{
      'ok': true,
      'index': index,
      'positions': song.length,
      'events': song.events.length,
      'undoLabel': undoLabel,
    };
  }

  Map<String, Object?> _songSelect(PcpParams p) {
    final index = p.requireInt('index', 0, _lastSong);
    final play = p.optionalBool('play', false);
    final from = p.optionalInt('from', 0, Song.maxPositions - 1, 0);
    runAsAgent<void>(() {
      _gb.songs.select(index);
      if (play) _gb.songs.play(from: from, index: index);
    });
    report('Agent selected song ${Project.songLabel(index)}');
    return <String, Object?>{
      'ok': true,
      'index': index,
      'playing': _gb.songs.playing.value,
    };
  }

  // ---- validation ------------------------------------------------------------

  /// Structural validation of a pattern object (schema v2). Throws -32602
  /// with the offending field; [GroovePattern.fromJson] is lenient and would
  /// otherwise silently replace bad values with defaults.
  static void validatePatternJson(Map<String, Object?> json) {
    void number(String key, {num? min, num? max, bool integer = false}) {
      final v = json[key];
      if (v == null) return;
      final range = min != null && max != null ? ' $min..$max' : '';
      final what = integer ? 'an integer$range' : 'a number$range';
      if (v is! num || !v.isFinite) {
        throw PcpError.invalid('pattern.$key', what, v);
      }
      if (integer && v != v.roundToDouble()) {
        throw PcpError.invalid('pattern.$key', what, v);
      }
      if ((min != null && v < min) || (max != null && v > max)) {
        throw PcpError.invalid('pattern.$key', what, v);
      }
    }

    void choice(String key, List<String> names) {
      final v = json[key];
      if (v == null) return;
      if (v is! String || !names.contains(v)) {
        throw PcpError.invalid('pattern.$key', 'one of ${names.join(', ')}', v);
      }
    }

    void object(String key) {
      final v = json[key];
      if (v != null && v is! Map<Object?, Object?>) {
        throw PcpError.invalid('pattern.$key', 'an object', v);
      }
    }

    final name = json['name'];
    if (name != null && (name is! String || name.length > 200)) {
      throw PcpError.invalid('pattern.name', 'a string (max 200 chars)', name);
    }
    number('bpm', min: 20, max: 300);
    number('swing', min: -0.75, max: 0.75);
    number('lengthBars', min: 1, max: PeConst.maxBars, integer: true);
    number('level', min: 0, max: 1);
    number('key', min: 0, max: 11, integer: true);
    number('chordSet', min: 0, max: ChordSet.values.length - 1, integer: true);
    number('grooveType', min: 0, max: 1 << 16, integer: true);
    number('grooveDepth', min: 0, max: 1);
    number('mfxType', min: 0, max: 1 << 16, integer: true);
    number('lastStep', min: 1, max: 16, integer: true);
    number('rollType', min: 2, max: 4, integer: true);
    number('arpSpan', min: 1, max: 4, integer: true);
    choice('fxChain', <String>[for (final c in FxChain.values) c.name]);
    choice('arpScale', <String>[for (final a in ArpScale.values) a.name]);
    object('accent');
    final fx = json['fx'];
    // Dynamic FX slots: up to 8 with "fxRouting": "slots" (else v3: 3 used).
    if (fx != null && (fx is! List<Object?> || fx.length > PeConst.fxSlotsMax)) {
      throw PcpError.invalid(
        'pattern.fx',
        'an array of at most ${PeConst.fxSlotsMax} FX slot objects',
        fx,
      );
    }
    number('chainRepeat', min: 1, max: 64, integer: true);
    number('chainTo', min: 0, max: _lastPattern, integer: true);
    number('arpType', min: 0, max: 1 << 16, integer: true);
    choice('beat', <String>[for (final b in Beat.values) b.name]);
    choice('scale', <String>[for (final s in Scale.values) s.name]);
    final mfxHold = json['mfxHold'];
    if (mfxHold != null && mfxHold is! bool) {
      throw PcpError.invalid('pattern.mfxHold', 'a boolean', mfxHold);
    }
    object('tables');
    object('mfxMotion');
    final parts = json['parts'];
    if (parts != null) {
      if (parts is! List<Object?> || parts.length > PeConst.numParts) {
        throw PcpError.invalid(
          'pattern.parts',
          'an array of at most ${PeConst.numParts} part objects',
          parts,
        );
      }
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        if (part is! Map<Object?, Object?>) {
          throw PcpError.invalid('pattern.parts[$i]', 'an object', part);
        }
        for (final key in const <String>['p', 'steps', 'motion', 'tables']) {
          final v = part[key];
          if (v != null && v is! Map<Object?, Object?>) {
            throw PcpError.invalid('pattern.parts[$i].$key', 'an object', v);
          }
        }
      }
    }
  }

  // ---- helpers ---------------------------------------------------------------

  /// "3 (Deep House)" – 1-based like the pattern browser.
  static String _label(int index, GroovePattern p) {
    final name = p.name.trim();
    return name.isEmpty ? '${index + 1}' : '${index + 1} ($name)';
  }

  /// Cancels pending note-offs and releases those notes.
  void dispose() {
    final cmds = _gb.session.commands;
    for (final e in _noteTimers.entries) {
      e.value.cancel();
      cmds.noteOff(e.key.$1, e.key.$2);
    }
    _noteTimers.clear();
  }
}
