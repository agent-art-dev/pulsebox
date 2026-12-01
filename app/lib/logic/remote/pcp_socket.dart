import 'dart:async';

/// A connected text WebSocket used by the Agent Link (platform-neutral).
///
/// Implementations: `pcp_socket_io.dart` (dart:io) and
/// `pcp_socket_web.dart` (browser `WebSocket` via dart:js_interop); tests may
/// provide their own.
abstract interface class PcpSocket {
  /// Incoming text frames. The stream closes (done) when the socket closes;
  /// [closeCode] / [closeReason] are set by then.
  Stream<String> get messages;

  /// Sends one text frame. Ignored when the socket is no longer open.
  void send(String text);

  /// Closes the socket (idempotent).
  void close([int code = 1000, String reason = '']);

  int? get closeCode;
  String? get closeReason;
}

/// Opens a WebSocket to [url]; completes when the connection is open, fails
/// when it cannot be established.
typedef PcpConnector = Future<PcpSocket> Function(Uri url);
