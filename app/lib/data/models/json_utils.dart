/// Lenient JSON readers: wrong types or missing keys fall back to defaults
/// instead of throwing, so slightly malformed or older files still load.
library;

double readDouble(
  Map<String, Object?> json,
  String key,
  double fallback, {
  double? min,
  double? max,
}) {
  final raw = json[key];
  var v = raw is num && raw.isFinite ? raw.toDouble() : fallback;
  if (min != null && v < min) v = min;
  if (max != null && v > max) v = max;
  return v;
}

int readInt(
  Map<String, Object?> json,
  String key,
  int fallback, {
  int? min,
  int? max,
}) {
  final raw = json[key];
  var v = raw is num && raw.isFinite ? raw.round() : fallback;
  if (min != null && v < min) v = min;
  if (max != null && v > max) v = max;
  return v;
}

bool readBool(Map<String, Object?> json, String key, bool fallback) {
  final raw = json[key];
  return raw is bool ? raw : fallback;
}

String readString(Map<String, Object?> json, String key, String fallback) {
  final raw = json[key];
  return raw is String ? raw : fallback;
}

/// Looks up an enum value by `name`, falling back when unknown.
T readEnum<T extends Enum>(
  Map<String, Object?> json,
  String key,
  List<T> values,
  T fallback,
) {
  final raw = json[key];
  if (raw is String) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
  }
  return fallback;
}

Map<String, Object?> asJsonMap(Object? raw) {
  if (raw is Map<Object?, Object?>) {
    return <String, Object?>{
      for (final e in raw.entries) e.key.toString(): e.value,
    };
  }
  return const <String, Object?>{};
}

List<Object?> asJsonList(Object? raw) =>
    raw is List<Object?> ? List<Object?>.from(raw) : const <Object?>[];

/// Nullable int (null when missing or not a number).
int? readNullableInt(
  Map<String, Object?> json,
  String key, {
  int? min,
  int? max,
}) {
  final raw = json[key];
  if (raw is! num || !raw.isFinite) return null;
  var v = raw.round();
  if (min != null && v < min) v = min;
  if (max != null && v > max) v = max;
  return v;
}

/// Finite double or null.
double? asFiniteDouble(Object? raw) =>
    raw is num && raw.isFinite ? raw.toDouble() : null;

/// Int or null.
int? asInt(Object? raw) => raw is num && raw.isFinite ? raw.round() : null;

/// Rounds to 4 decimals so JSON stays compact and stable.
double round4(double v) => (v * 10000).roundToDouble() / 10000;
