import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'pcp_socket.dart';

/// Platform name reported in `hello`.
String get pcpPlatformName => Platform.operatingSystem;

/// Native (dart:io) [PcpConnector]. Connects directly (never through an
/// HTTP proxy) and sends no Origin header.
Future<PcpSocket> connectPcpSocket(Uri url) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = ((_) => 'DIRECT');
  try {
    final ws = await WebSocket.connect(url.toString(), customClient: client);
    return _IoPcpSocket(ws, client);
  } on Object {
    client.close(force: true);
    rethrow;
  }
}

final class _IoPcpSocket implements PcpSocket {
  _IoPcpSocket(this._ws, this._client) {
    _sub = _ws.listen(
      (Object? data) {
        if (data is String) {
          _messages.add(data);
        } else if (data is List<int>) {
          // Binary frames are not part of PCP; accept UTF-8 JSON anyway.
          _messages.add(utf8.decode(data, allowMalformed: true));
        }
      },
      onError: (Object e) => _finish(),
      onDone: _finish,
      cancelOnError: true,
    );
  }

  final WebSocket _ws;
  final HttpClient _client;
  final StreamController<String> _messages = StreamController<String>();
  StreamSubscription<Object?>? _sub;
  bool _finished = false;

  void _finish() {
    if (_finished) return;
    _finished = true;
    unawaited(_sub?.cancel());
    _sub = null;
    _client.close(force: true);
    unawaited(_messages.close());
  }

  @override
  Stream<String> get messages => _messages.stream;

  @override
  int? get closeCode => _ws.closeCode;

  @override
  String? get closeReason => _ws.closeReason;

  @override
  void send(String text) {
    if (_finished || _ws.readyState != WebSocket.open) return;
    try {
      _ws.add(text);
    } on Object {
      // Socket is closing; the done handler reports it.
    }
  }

  @override
  void close([int code = 1000, String reason = '']) {
    if (_finished) return;
    try {
      unawaited(
        _ws.close(code, reason).then<void>((_) {}, onError: (Object _) {}),
      );
    } on Object {
      _finish();
      return;
    }
    // Do not wait for the close handshake of an unresponsive peer.
    Timer(const Duration(seconds: 2), _finish);
  }
}
