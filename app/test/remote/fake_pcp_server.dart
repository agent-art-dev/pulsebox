import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// In-process fake of the MCP server's PCP endpoint (dart:io HttpServer on
/// an ephemeral loopback port), mirroring packages/pulse_mcp/src/backends/
/// live.ts: hello handshake (+ optional token), server → app requests,
/// recorded notifications.
class FakePcpServer {
  FakePcpServer({this.token, this.serverVersion = '9.9.9'});

  final String? token;
  final String serverVersion;

  HttpServer? _http;
  int port = 0;

  /// The active (handshaken) app connection.
  WebSocket? socket;

  /// Every WebSocket accepted (also failed handshakes).
  int connections = 0;

  /// Params of every successful hello, in order.
  final List<Map<String, Object?>> hellos = <Map<String, Object?>>[];

  /// Params of every hello attempt.
  final List<Map<String, Object?>> helloAttempts = <Map<String, Object?>>[];

  /// Notifications from the app with their receive time.
  final List<({Map<String, Object?> msg, Duration at})> notifications =
      <({Map<String, Object?> msg, Duration at})>[];

  /// Responses without a matching request (e.g. parse errors, id null).
  final List<Map<String, Object?>> orphanResponses = <Map<String, Object?>>[];

  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  int _nextId = 1;
  final Stopwatch clock = Stopwatch()..start();
  final Set<WebSocket> _all = <WebSocket>{};

  String get url => 'ws://127.0.0.1:$port/pcp';

  Future<void> start({int port = 0}) async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _http = http;
    this.port = http.port;
    http.listen((req) async {
      if (req.uri.path != '/pcp' || !WebSocketTransformer.isUpgradeRequest(req)) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(req);
      connections++;
      _all.add(ws);
      ws.listen(
        (Object? data) => _onData(ws, data! as String),
        onDone: () {
          _all.remove(ws);
          if (identical(socket, ws)) socket = null;
        },
        onError: (Object _) {},
      );
    });
  }

  void _onData(WebSocket ws, String text) {
    final msg = (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
    final method = msg['method'];
    if (method == 'hello') {
      final p = (msg['params']! as Map<Object?, Object?>).cast<String, Object?>();
      helloAttempts.add(p);
      if (token != null && p['token'] != token) {
        ws.add(jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': msg['id'],
          'error': <String, Object?>{
            'code': -32001,
            'message': 'invalid or missing pairing token (PULSEBOX_LINK_TOKEN)',
          },
        }));
        unawaited(ws.close(4003, 'invalid token'));
        return;
      }
      hellos.add(p);
      socket = ws;
      ws.add(jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': msg['id'],
        'result': <String, Object?>{
          'server': 'fake-mcp',
          'version': serverVersion,
          'ok': true,
        },
      }));
      return;
    }
    if (method is String) {
      notifications.add((msg: msg, at: clock.elapsed));
      return;
    }
    final id = msg['id'];
    final c = id is int ? _pending.remove(id) : null;
    if (c != null) {
      c.complete(msg);
    } else {
      orphanResponses.add(msg);
    }
  }

  /// Sends a request to the app; completes with the whole response message.
  Future<Map<String, Object?>> request(String method, [Object? params]) {
    final ws = socket;
    if (ws == null) throw StateError('no app connected');
    final id = _nextId++;
    final c = Completer<Map<String, Object?>>();
    _pending[id] = c;
    ws.add(jsonEncode(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': ?params,
    }));
    return c.future.timeout(const Duration(seconds: 5));
  }

  Future<Map<String, Object?>> result(String method, [Object? params]) async {
    final r = await request(method, params);
    if (r['error'] != null) throw StateError('$method failed: ${r['error']}');
    return (r['result']! as Map<Object?, Object?>).cast<String, Object?>();
  }

  void sendRaw(String text) => socket!.add(text);

  List<Map<String, Object?>> notificationsNamed(String method) => <Map<String, Object?>>[
    for (final n in notifications)
      if (n.msg['method'] == method) n.msg,
  ];

  Future<void> stop() async {
    for (final ws in List<WebSocket>.of(_all)) {
      await ws.close(1001, 'server stopping');
    }
    _all.clear();
    socket = null;
    await _http?.close(force: true);
    _http = null;
  }
}

/// Polls [condition] every 5 ms until true; fails after [timeout].
Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'condition',
}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('waitFor($reason) timed out after $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// JSON round trip (normalizes types the way the wire does).
Object? normalize(Object? json) => jsonDecode(jsonEncode(json));
