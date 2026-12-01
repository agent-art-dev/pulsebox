/// Pulse Control Protocol (PCP) – shared constants and JSON-RPC helpers.
/// See docs/MCP.md, section "Pulse Control Protocol (PCP)".
library;

/// Default PCP endpoint of the local MCP server.
const String pcpDefaultUrl = 'ws://127.0.0.1:47800/pcp';

/// App version reported in `hello`.
const String pulseboxAppVersion = '0.1.0';

/// Project schema version spoken over PCP.
const int pcpSchemaVersion = 3;

/// Maximum accepted size of one incoming message (8 MB, in UTF-16 code
/// units, i.e. characters of the decoded text frame).
const int pcpMaxMessageChars = 8 * 1024 * 1024;

/// JSON-RPC 2.0 error codes used by PCP.
abstract final class PcpErrorCode {
  static const int parseError = -32700;
  static const int invalidRequest = -32600;
  static const int methodNotFound = -32601;
  static const int invalidParams = -32602;
  static const int internalError = -32603;

  /// App state does not allow the request (or an app-side failure).
  static const int appState = -32000;

  /// Server-side: invalid or missing pairing token (reply to `hello`).
  static const int badToken = -32001;
}

/// A JSON-RPC error raised by a PCP method handler.
final class PcpError implements Exception {
  const PcpError(this.code, this.message, [this.data]);

  /// -32602 with validation detail (`data: {field, expected, got}`).
  factory PcpError.invalid(String field, String expected, Object? got) =>
      PcpError(
        PcpErrorCode.invalidParams,
        'Invalid params: "$field" must be $expected',
        <String, Object?>{
          'field': field,
          'expected': expected,
          'got': _describe(got),
        },
      );

  final int code;
  final String message;
  final Object? data;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'message': message,
    'data': ?data,
  };

  @override
  String toString() => 'PcpError($code, $message)';

  static String _describe(Object? v) {
    if (v == null) return 'missing/null';
    if (v is String) {
      return v.length > 40 ? 'string "${v.substring(0, 40)}…"' : 'string "$v"';
    }
    if (v is num || v is bool) return '$v';
    if (v is List<Object?>) return 'array(${v.length})';
    if (v is Map<Object?, Object?>) return 'object';
    return v.runtimeType.toString();
  }
}

/// Typed, validating access to a request's `params` object.
final class PcpParams {
  PcpParams(Object? raw) : _map = _asMap(raw);

  static Map<String, Object?> _asMap(Object? raw) {
    if (raw == null) return const <String, Object?>{};
    if (raw is Map<Object?, Object?>) {
      return <String, Object?>{
        for (final e in raw.entries) e.key.toString(): e.value,
      };
    }
    throw PcpError.invalid('params', 'an object', raw);
  }

  final Map<String, Object?> _map;

  bool has(String key) => _map[key] != null;

  Object? operator [](String key) => _map[key];

  /// An integer (integral numbers like `3.0` are accepted) in [min]..[max].
  int requireInt(String key, int min, int max) {
    final v = _map[key];
    if (v is num && v.isFinite && v == v.roundToDouble()) {
      final i = v.toInt();
      if (i >= min && i <= max) return i;
    }
    throw PcpError.invalid(key, 'an integer $min..$max', v);
  }

  int optionalInt(String key, int min, int max, int fallback) =>
      has(key) ? requireInt(key, min, max) : fallback;

  double optionalDouble(String key, double min, double max, double fallback) {
    if (!has(key)) return fallback;
    final v = _map[key];
    if (v is num && v.isFinite && v >= min && v <= max) return v.toDouble();
    throw PcpError.invalid(key, 'a number $min..$max', v);
  }

  bool optionalBool(String key, bool fallback) {
    if (!has(key)) return fallback;
    final v = _map[key];
    if (v is bool) return v;
    throw PcpError.invalid(key, 'a boolean', v);
  }

  String? optionalString(String key, {int maxLength = 200}) {
    if (!has(key)) return null;
    final v = _map[key];
    if (v is String && v.length <= maxLength) return v;
    throw PcpError.invalid(key, 'a string of at most $maxLength chars', v);
  }

  /// One of [allowed] (or [fallback] when absent).
  String optionalChoice(String key, List<String> allowed, String fallback) {
    if (!has(key)) return fallback;
    final v = _map[key];
    if (v is String && allowed.contains(v)) return v;
    throw PcpError.invalid(key, 'one of ${allowed.join(', ')}', v);
  }

  Map<String, Object?> requireObject(String key) {
    final v = _map[key];
    if (v is Map<Object?, Object?>) {
      return <String, Object?>{
        for (final e in v.entries) e.key.toString(): e.value,
      };
    }
    throw PcpError.invalid(key, 'an object', v);
  }

  List<Object?> requireList(String key, {int minLength = 0, int? maxLength}) {
    final v = _map[key];
    if (v is List<Object?> &&
        v.length >= minLength &&
        (maxLength == null || v.length <= maxLength)) {
      return List<Object?>.of(v);
    }
    final range = maxLength == null
        ? 'at least $minLength'
        : '$minLength..$maxLength';
    throw PcpError.invalid(key, 'an array with $range entries', v);
  }
}

/// Builds JSON-RPC 2.0 messages.
abstract final class JsonRpc {
  static Map<String, Object?> request(
    Object id,
    String method, [
    Object? params,
  ]) => <String, Object?>{
    'jsonrpc': '2.0',
    'id': id,
    'method': method,
    'params': ?params,
  };

  static Map<String, Object?> notification(String method, [Object? params]) =>
      <String, Object?>{'jsonrpc': '2.0', 'method': method, 'params': ?params};

  static Map<String, Object?> result(Object? id, Object? result) =>
      <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};

  static Map<String, Object?> error(Object? id, PcpError error) =>
      <String, Object?>{'jsonrpc': '2.0', 'id': id, 'error': error.toJson()};
}
