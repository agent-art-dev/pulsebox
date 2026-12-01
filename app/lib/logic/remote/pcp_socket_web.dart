import 'dart:async';
import 'dart:js_interop';

import 'pcp_socket.dart';

/// Platform name reported in `hello`.
String get pcpPlatformName => 'web';

/// The subset of the DOM `WebSocket` interface used here.
@JS('WebSocket')
extension type _JSWebSocket._(JSObject _obj) implements JSObject {
  external _JSWebSocket(String url);

  /// 0 CONNECTING, 1 OPEN, 2 CLOSING, 3 CLOSED.
  external int get readyState;
  external void send(String data);
  external void close(int code, String reason);
  external set onopen(JSFunction? handler);
  external set onmessage(JSFunction? handler);
  external set onclose(JSFunction? handler);
  external set onerror(JSFunction? handler);
}

extension type _JSMessageEvent._(JSObject _obj) implements JSObject {
  external JSAny? get data;
}

extension type _JSCloseEvent._(JSObject _obj) implements JSObject {
  external int get code;
  external String get reason;
}

/// Browser [PcpConnector] (`new WebSocket(url)`). The browser adds the page
/// Origin; the server accepts only localhost origins.
Future<PcpSocket> connectPcpSocket(Uri url) {
  final ws = _open(url.toString());
  if (ws == null) {
    // SyntaxError (bad URL) or SecurityError (mixed content / blocked port).
    return Future<PcpSocket>.error(StateError('WebSocket rejected by browser'));
  }
  final completer = Completer<PcpSocket>();
  final socket = _WebPcpSocket(ws);

  void onOpen(JSObject _) {
    if (!completer.isCompleted) completer.complete(socket);
  }

  void onError(JSObject _) {
    // The browser hides the reason; after open, onclose follows.
    if (!completer.isCompleted) {
      completer.completeError(StateError('connection failed'));
      socket._finish(null, null);
    }
  }

  void onClose(_JSCloseEvent e) {
    if (!completer.isCompleted) {
      completer.completeError(StateError('connection closed (code ${e.code})'));
    }
    socket._finish(e.code, e.reason);
  }

  void onMessage(_JSMessageEvent e) {
    final data = e.data;
    if (data != null && data.typeofEquals('string')) {
      socket._add((data as JSString).toDart);
    }
    // Binary frames (Blob) are not part of PCP and are ignored.
  }

  ws
    ..onopen = onOpen.toJS
    ..onerror = onError.toJS
    ..onclose = onClose.toJS
    ..onmessage = onMessage.toJS;
  return completer.future;
}

_JSWebSocket? _open(String url) {
  try {
    return _JSWebSocket(url);
  } on Object {
    return null;
  }
}

final class _WebPcpSocket implements PcpSocket {
  _WebPcpSocket(this._ws);

  final _JSWebSocket _ws;
  final StreamController<String> _messages = StreamController<String>();
  bool _finished = false;
  int? _closeCode;
  String? _closeReason;

  void _add(String text) {
    if (!_finished) _messages.add(text);
  }

  void _finish(int? code, String? reason) {
    if (_finished) return;
    _finished = true;
    _closeCode = code;
    _closeReason = reason;
    _ws
      ..onopen = null
      ..onmessage = null
      ..onclose = null
      ..onerror = null;
    unawaited(_messages.close());
  }

  @override
  Stream<String> get messages => _messages.stream;

  @override
  int? get closeCode => _closeCode;

  @override
  String? get closeReason => _closeReason;

  @override
  void send(String text) {
    if (_finished || _ws.readyState != 1) return;
    try {
      _ws.send(text);
    } on Object {
      // Closing; onclose reports it.
    }
  }

  @override
  void close([int code = 1000, String reason = '']) {
    if (_finished) return;
    try {
      // Browsers accept only 1000 and 3000..4999.
      final c = code == 1000 || (code >= 3000 && code <= 4999) ? code : 1000;
      _ws.close(c, reason);
    } on Object {
      // Already closed.
    }
    _finish(code, reason);
  }
}
