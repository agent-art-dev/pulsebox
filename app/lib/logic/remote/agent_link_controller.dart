import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../data/models/models.dart';
import '../groovebox.dart';
import 'agent_link_store.dart';
import 'pcp_methods.dart';
import 'pcp_protocol.dart';
import 'pcp_socket.dart';
import 'pcp_socket_connect.dart' as platform_socket;

/// Connection state of the Agent Link.
enum AgentLinkStatus {
  /// Disabled.
  off,

  /// Opening the WebSocket / waiting for the `hello` reply.
  connecting,

  /// Handshake done; the agent can control the app.
  connected,

  /// Last attempt failed ([AgentLinkController.lastError]); retrying with
  /// backoff while enabled.
  error,
}

/// "Agent Link": the app side of the Pulse Control Protocol (PCP).
///
/// The app is a WebSocket client of the local MCP server
/// (`ws://127.0.0.1:47800/pcp`, JSON-RPC 2.0, see docs/MCP.md). While
/// [enabled], it connects, sends `hello`, answers the server's requests
/// (pattern read/write, transport, note preview, …) and sends
/// `state.changed` / `project.changed` notifications. It reconnects with
/// exponential backoff (1 s → 30 s) and never throws into the UI.
///
/// Exposed as `groovebox.agentLink`.
class AgentLinkController extends ChangeNotifier {
  AgentLinkController(
    this._gb, {
    AgentLinkStore? store,
    PcpConnector? connector,
    this.initialBackoff = const Duration(seconds: 1),
    this.maxBackoff = const Duration(seconds: 30),
    this.connectTimeout = const Duration(seconds: 8),
    this.helloTimeout = const Duration(seconds: 5),
    this.stateInterval = const Duration(milliseconds: 100),
    this.projectInterval = const Duration(milliseconds: 250),
    this.maxMessageChars = pcpMaxMessageChars,
  }) : _store = store ?? MemoryAgentLinkStore(),
       _connector = connector ?? platform_socket.connectPcpSocket,
       _backoff = initialBackoff {
    _methods = PcpMethods(
      _gb,
      runAsAgent: _runAsAgent,
      report: _report,
    );
    final s = _gb.session;
    s.slices.revision.addListener(_onSessionChanged);
    s.readouts.playing.addListener(_onStateSource);
    s.readouts.playhead.addListener(_onStateSource);
    s.playingPatternIndex.addListener(_onStateSource);
    unawaited(_load());
  }

  final Groovebox _gb;
  final AgentLinkStore _store;
  final PcpConnector _connector;
  late final PcpMethods _methods;

  /// Reconnect delays (doubling from [initialBackoff] up to [maxBackoff]).
  final Duration initialBackoff;
  final Duration maxBackoff;
  final Duration connectTimeout;
  final Duration helloTimeout;

  /// Minimum spacing of `state.changed` (≤ 10 Hz by default).
  final Duration stateInterval;

  /// Minimum spacing of `project.changed` bursts.
  final Duration projectInterval;
  final int maxMessageChars;

  // ---- public state ---------------------------------------------------------

  bool _enabled = false;
  String _url = pcpDefaultUrl;
  String _token = '';
  AgentLinkStatus _status = AgentLinkStatus.off;
  String? _lastError;
  String? _serverName;
  final ValueNotifier<String?> _activity = ValueNotifier<String?>(null);

  bool get enabled => _enabled;
  String get url => _url;
  String get token => _token;
  AgentLinkStatus get status => _status;

  /// Human-readable reason of the last failure (null when connected/off).
  String? get lastError => _lastError;

  /// Server name (and version) from the `hello` reply while connected.
  String? get serverName => _serverName;

  /// Last agent action in words, e.g. "Agent replaced pattern 3 (Deep
  /// House)".
  ValueListenable<String?> get activity => _activity;

  // ---- connection internals --------------------------------------------------

  bool _disposed = false;
  bool _configTouched = false;
  int _gen = 0;
  PcpSocket? _socket;
  StreamSubscription<String>? _sub;
  bool _handshaken = false;
  bool _wasConnected = false;
  Object? _helloId;
  int _nextId = 1;
  Timer? _helloTimer;
  Timer? _retryTimer;
  Duration _backoff;

  // Echo suppression / user-edit detection.
  int _agentDepth = 0;
  List<GroovePattern>? _baselinePatterns;
  final Set<int> _dirtyPatterns = <int>{};
  Timer? _projectTimer;
  final Stopwatch _clock = Stopwatch()..start();
  Duration? _lastProjectSent;

  // state.changed throttle.
  ({bool playing, int patternIndex, int step})? _lastState;
  Duration? _lastStateSent;
  Timer? _stateTimer;

  Duration? _lastAnnounce;

  // ---- settings API ----------------------------------------------------------

  void setEnabled(bool value) {
    if (_disposed || value == _enabled) return;
    _configTouched = true;
    _enabled = value;
    _save();
    if (value) {
      _backoff = initialBackoff;
      _lastError = null;
      _connectNow();
    } else {
      _teardown(code: 1000, reason: 'disabled');
      _lastError = null;
      _setStatus(AgentLinkStatus.off);
    }
    notifyListeners();
  }

  void setUrl(String value) {
    final v = value.trim().isEmpty ? pcpDefaultUrl : value.trim();
    if (_disposed || v == _url) return;
    _configTouched = true;
    _url = v;
    _save();
    _restartIfEnabled();
    notifyListeners();
  }

  void setToken(String value) {
    final v = value.trim();
    if (_disposed || v == _token) return;
    _configTouched = true;
    _token = v;
    _save();
    _restartIfEnabled();
    notifyListeners();
  }

  Future<void> _load() async {
    AgentLinkConfig? c;
    try {
      c = await _store.load();
    } on Object catch (e) {
      debugPrint('AgentLink: could not load settings: $e');
    }
    // A user change made while loading wins over the stored values.
    if (_disposed || c == null || _configTouched) return;
    _url = c.url;
    _token = c.token;
    _enabled = c.enabled;
    if (_enabled) _connectNow();
    notifyListeners();
  }

  void _save() {
    final c = AgentLinkConfig(enabled: _enabled, url: _url, token: _token);
    unawaited(
      _store.save(c).then<void>(
        (_) {},
        onError: (Object e) => debugPrint('AgentLink: save failed: $e'),
      ),
    );
  }

  void _restartIfEnabled() {
    if (!_enabled) return;
    _teardown(code: 1000, reason: 'settings changed');
    _backoff = initialBackoff;
    _lastError = null;
    _connectNow();
  }

  // ---- connection ------------------------------------------------------------

  /// Parses [_url]; only ws:// and wss:// URLs with a host are accepted.
  Uri? get _uri {
    final u = Uri.tryParse(_url);
    if (u == null || (u.scheme != 'ws' && u.scheme != 'wss') || u.host.isEmpty) {
      return null;
    }
    return u;
  }

  void _connectNow() {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_disposed || !_enabled) return;
    final uri = _uri;
    if (uri == null) {
      _lastError = 'Invalid URL "$_url" (expected ws://host:port/path)';
      _setStatus(AgentLinkStatus.error);
      return; // no retry until the URL changes
    }
    final gen = ++_gen;
    _setStatus(AgentLinkStatus.connecting);
    unawaited(_open(uri, gen));
  }

  Future<void> _open(Uri uri, int gen) async {
    PcpSocket socket;
    final attempt = _connector(uri);
    try {
      socket = await attempt.timeout(connectTimeout);
    } on Object catch (e) {
      // Close a socket that opens after the timeout.
      unawaited(
        attempt.then<void>((s) => s.close(), onError: (Object _) {}),
      );
      if (gen != _gen || _disposed) return;
      _fail('Cannot reach $_url (${_describeError(e)})');
      return;
    }
    if (gen != _gen || _disposed || !_enabled) {
      socket.close(1000, 'cancelled');
      return;
    }
    _socket = socket;
    _sub = socket.messages.listen(
      (text) => _onMessage(gen, text),
      onDone: () => _onSocketDone(gen, socket),
      onError: (Object e) => debugPrint('AgentLink: socket error: $e'),
    );
    _sendHello(gen);
  }

  void _sendHello(int gen) {
    final id = _nextId++;
    _helloId = id;
    _sendJson(
      JsonRpc.request(id, 'hello', <String, Object?>{
        'app': 'pulsebox',
        'version': pulseboxAppVersion,
        'schemaVersion': pcpSchemaVersion,
        'platform': platform_socket.pcpPlatformName,
        if (_token.isNotEmpty) 'token': _token,
      }),
    );
    _helloTimer?.cancel();
    _helloTimer = Timer(helloTimeout, () {
      if (gen != _gen || _handshaken) return;
      _fail('No reply from the server (is it a Pulsebox MCP server?)');
    });
  }

  void _onHelloReply(Map<String, Object?> msg) {
    _helloTimer?.cancel();
    _helloTimer = null;
    _helloId = null;
    final error = msg['error'];
    if (error != null) {
      final e = error is Map<Object?, Object?> ? error : const <Object?, Object?>{};
      final code = e['code'];
      final message = e['message'] is String ? e['message']! as String : '$error';
      _fail(
        code == PcpErrorCode.badToken
            ? 'Pairing token rejected – check the token ($message)'
            : 'Server refused the connection: $message',
      );
      return;
    }
    final result = msg['result'];
    final r = result is Map<Object?, Object?> ? result : const <Object?, Object?>{};
    if (r['ok'] == false) {
      _fail('Server refused the connection');
      return;
    }
    final server = r['server'] is String ? r['server']! as String : 'MCP server';
    final version = r['version'] is String ? r['version']! as String : null;
    _serverName = version == null || version.isEmpty ? server : '$server $version';
    _handshaken = true;
    _wasConnected = true;
    _backoff = initialBackoff;
    _lastError = null;
    _baselinePatterns = _gb.session.project.patterns;
    _dirtyPatterns.clear();
    _lastState = null;
    _lastStateSent = null;
    _lastProjectSent = null;
    _setStatus(AgentLinkStatus.connected);
    _report('Agent Link connected ($_serverName)', announce: true, force: true);
    _onStateSource(); // initial state.changed
  }

  void _onSocketDone(int gen, PcpSocket socket) {
    if (gen != _gen || _disposed) return;
    final code = socket.closeCode;
    final reason = socket.closeReason;
    final wasConnected = _handshaken;
    _teardown();
    if (!_enabled) return;
    String msg;
    if (code == 4000) {
      // Another app window/tab connected and replaced this one; do not
      // fight over the link.
      msg = 'Another Pulsebox app took over the Agent Link';
      _backoff = maxBackoff;
    } else if (reason != null && reason.isNotEmpty) {
      msg = 'Connection closed by server: $reason';
    } else {
      msg = wasConnected ? 'Connection to the server lost' : 'Connection closed';
    }
    if (wasConnected) {
      _report('Agent Link disconnected', announce: true, force: true);
    }
    _fail(msg, alreadyTornDown: true);
  }

  /// Records [message], tears the socket down and schedules a reconnect.
  void _fail(String message, {bool alreadyTornDown = false}) {
    if (_disposed) return;
    if (!alreadyTornDown) _teardown(code: 1000, reason: 'error');
    if (!_enabled) return;
    final delay = _backoff;
    _backoff = Duration(
      milliseconds: math.min(
        _backoff.inMilliseconds * 2,
        maxBackoff.inMilliseconds,
      ),
    );
    _lastError = '$message – retrying in ${_formatDelay(delay)}';
    _setStatus(AgentLinkStatus.error);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, _connectNow);
  }

  /// Closes the current socket (if any) and resets per-connection state.
  /// Events of the old socket are ignored afterwards.
  void _teardown({int? code, String? reason}) {
    _gen++;
    _retryTimer?.cancel();
    _retryTimer = null;
    _helloTimer?.cancel();
    _helloTimer = null;
    _stateTimer?.cancel();
    _stateTimer = null;
    _projectTimer?.cancel();
    _projectTimer = null;
    _dirtyPatterns.clear();
    _helloId = null;
    _handshaken = false;
    _serverName = null;
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
    final s = _socket;
    _socket = null;
    if (s != null) s.close(code ?? 1000, reason ?? '');
  }

  void _setStatus(AgentLinkStatus s) {
    if (_status == s) {
      // lastError/serverName may have changed.
      if (!_disposed) notifyListeners();
      return;
    }
    _status = s;
    if (!_disposed) notifyListeners();
  }

  // ---- messages --------------------------------------------------------------

  void _sendJson(Map<String, Object?> msg) {
    final s = _socket;
    if (s == null) return;
    String text;
    try {
      text = jsonEncode(msg);
    } on Object catch (e) {
      debugPrint('AgentLink: cannot encode reply: $e');
      final id = msg['id'];
      text = jsonEncode(
        JsonRpc.error(
          id,
          PcpError(PcpErrorCode.internalError, 'Result not encodable: $e'),
        ),
      );
    }
    s.send(text);
  }

  void _onMessage(int gen, String text) {
    if (gen != _gen || _disposed) return;
    if (text.length > maxMessageChars) {
      _fail('Received a message larger than ${maxMessageChars ~/ (1024 * 1024)} MB');
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      _sendJson(
        JsonRpc.error(
          null,
          const PcpError(PcpErrorCode.parseError, 'Parse error'),
        ),
      );
      return;
    }
    if (decoded is! Map<Object?, Object?>) {
      _sendJson(
        JsonRpc.error(
          null,
          const PcpError(PcpErrorCode.invalidRequest, 'Invalid request'),
        ),
      );
      return;
    }
    final msg = <String, Object?>{
      for (final e in decoded.entries) e.key.toString(): e.value,
    };
    final method = msg['method'];
    final id = msg['id'];
    if (method is String) {
      if (!msg.containsKey('id')) return; // notification from the server
      _onRequest(id, method, msg['params']);
      return;
    }
    if (msg.containsKey('result') || msg.containsKey('error')) {
      if (_helloId != null && id == _helloId) _onHelloReply(msg);
      return; // no other outgoing requests
    }
    _sendJson(
      JsonRpc.error(
        id,
        const PcpError(PcpErrorCode.invalidRequest, 'Invalid request'),
      ),
    );
  }

  void _onRequest(Object? id, String method, Object? params) {
    if (!_handshaken) {
      _sendJson(
        JsonRpc.error(
          id,
          const PcpError(PcpErrorCode.appState, 'hello not completed'),
        ),
      );
      return;
    }
    Map<String, Object?> reply;
    try {
      reply = JsonRpc.result(id, _methods.handle(method, params));
    } on PcpError catch (e) {
      reply = JsonRpc.error(id, e);
    } on Object catch (e, st) {
      debugPrint('AgentLink: $method failed: $e\n$st');
      reply = JsonRpc.error(
        id,
        PcpError(PcpErrorCode.appState, 'App error in $method: $e'),
      );
    }
    _sendJson(reply);
  }

  // ---- agent actions ---------------------------------------------------------

  /// Runs an agent mutation; model changes made inside are not reported as
  /// user edits (echo suppression).
  T _runAsAgent<T>(T Function() action) {
    _agentDepth++;
    try {
      return action();
    } finally {
      _agentDepth--;
      if (_agentDepth == 0) {
        _baselinePatterns = _gb.session.project.patterns;
      }
    }
  }

  /// Sets [activity]; important actions also go to `session.message`
  /// (rate-limited to one per 3 s unless [force]).
  void _report(String text, {bool announce = false, bool force = false}) {
    if (_disposed) return;
    _activity.value = text;
    if (!announce) return;
    final now = _clock.elapsed;
    final last = _lastAnnounce;
    if (!force && last != null && now - last < const Duration(seconds: 3)) {
      return;
    }
    // Connection notices (force) do not count against the agent-action rate
    // limit.
    if (!force) _lastAnnounce = now;
    _gb.session.message.value = text;
  }

  // ---- notifications ---------------------------------------------------------

  void _onSessionChanged() {
    if (_disposed || !_handshaken) return;
    _onStateSource();
    final now = _gb.session.project.patterns;
    final base = _baselinePatterns;
    if (identical(now, base)) return;
    if (_agentDepth > 0) return; // baseline is reset when the action ends
    if (base != null && base.length == now.length) {
      for (var i = 0; i < now.length; i++) {
        if (!identical(now[i], base[i])) _dirtyPatterns.add(i);
      }
    }
    _baselinePatterns = now;
    if (_dirtyPatterns.isNotEmpty) _scheduleProjectFlush();
  }

  void _scheduleProjectFlush() {
    if (_projectTimer != null) return;
    final last = _lastProjectSent;
    final since = last == null ? projectInterval : _clock.elapsed - last;
    if (since >= projectInterval) {
      _flushProject();
    } else {
      _projectTimer = Timer(projectInterval - since, () {
        _projectTimer = null;
        _flushProject();
      });
    }
  }

  void _flushProject() {
    if (!_handshaken || _dirtyPatterns.isEmpty) return;
    final dirty = _dirtyPatterns.toList()..sort();
    _dirtyPatterns.clear();
    _lastProjectSent = _clock.elapsed;
    if (dirty.length > 16) {
      // Project import / factory reset: one "everything changed" event.
      _sendJson(
        JsonRpc.notification('project.changed', <String, Object?>{
          'patternIndex': -1,
          'all': true,
        }),
      );
      return;
    }
    for (final i in dirty) {
      _sendJson(
        JsonRpc.notification('project.changed', <String, Object?>{
          'patternIndex': i,
        }),
      );
    }
  }

  ({bool playing, int patternIndex, int step}) get _currentState {
    final s = _gb.session;
    return (
      playing: s.isPlaying,
      patternIndex: s.currentPatternIndex,
      step: s.readouts.playhead.value,
    );
  }

  void _onStateSource() {
    if (_disposed || !_handshaken) return;
    final state = _currentState;
    if (state == _lastState) return;
    if (_stateTimer != null) return; // trailing send pending
    final last = _lastStateSent;
    final since = last == null ? stateInterval : _clock.elapsed - last;
    if (since >= stateInterval) {
      _sendState(state);
    } else {
      _stateTimer = Timer(stateInterval - since, () {
        _stateTimer = null;
        if (!_handshaken) return;
        final latest = _currentState;
        if (latest != _lastState) _sendState(latest);
      });
    }
  }

  void _sendState(({bool playing, int patternIndex, int step}) state) {
    _lastState = state;
    _lastStateSent = _clock.elapsed;
    _sendJson(
      JsonRpc.notification('state.changed', <String, Object?>{
        'playing': state.playing,
        'patternIndex': state.patternIndex,
        'step': state.step,
        'playingPatternIndex': _gb.session.playingPatternIndex.value,
      }),
    );
  }

  // ---- helpers ---------------------------------------------------------------

  static String _describeError(Object e) {
    if (e is TimeoutException) return 'timed out';
    final s = e.toString();
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  static String _formatDelay(Duration d) => d.inMilliseconds >= 1000
      ? '${(d.inMilliseconds / 1000).round()} s'
      : '${d.inMilliseconds} ms';

  /// True once a connection has been established at least once.
  @visibleForTesting
  bool get debugWasConnected => _wasConnected;

  @override
  void dispose() {
    if (_disposed) return;
    final s = _gb.session;
    s.slices.revision.removeListener(_onSessionChanged);
    s.readouts.playing.removeListener(_onStateSource);
    s.readouts.playhead.removeListener(_onStateSource);
    s.playingPatternIndex.removeListener(_onStateSource);
    _teardown(code: 1000, reason: 'app closing');
    _disposed = true;
    _methods.dispose();
    _activity.dispose();
    super.dispose();
  }
}
