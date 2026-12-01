/// Minimal JSON Schema (draft 2020-12 subset) validator for the tests: the
/// keywords used by docs/schema/pulse_project.v3.schema.json – `type`,
/// `properties`, `required`, `additionalProperties` (bool or schema),
/// `patternProperties`, `items`, `prefixItems`, `minItems`, `maxItems`,
/// `enum`, `const`, `minimum`, `maximum`, `maxLength`, `oneOf`, `$ref`
/// (`#/$defs/...`). Annotations (`description`, `default`, `title`, ...)
/// are ignored. Unknown keywords throw so the schema cannot silently grow
/// beyond what is checked.
final class JsonSchemaLite {
  JsonSchemaLite(this.root);

  final Map<String, Object?> root;

  static const Set<String> _annotations = <String>{
    r'$schema',
    r'$id',
    r'$defs',
    'title',
    'description',
    'default',
    'examples',
  };

  /// Validates [value] against the root schema or `$defs/[ref]`. Returns a
  /// list of error messages (`path: problem`), empty when valid.
  List<String> validate(Object? value, {String? ref}) {
    final errors = <String>[];
    final schema = ref == null ? root : _resolve('#/\$defs/$ref');
    _check(schema, value, r'$', errors);
    return errors;
  }

  Map<String, Object?> _resolve(String ref) {
    if (!ref.startsWith('#/')) throw ArgumentError('unsupported \$ref $ref');
    Object? node = root;
    for (final seg in ref.substring(2).split('/')) {
      node = (node! as Map<String, Object?>)[seg];
      if (node == null) throw ArgumentError('dangling \$ref $ref');
    }
    return (node! as Map<Object?, Object?>).cast<String, Object?>();
  }

  static bool _isType(String type, Object? v) => switch (type) {
    'null' => v == null,
    'boolean' => v is bool,
    'string' => v is String,
    'number' => v is num,
    'integer' => v is int || (v is double && v == v.roundToDouble()),
    'array' => v is List,
    'object' => v is Map,
    _ => throw ArgumentError('unknown type $type'),
  };

  static bool _jsonEquals(Object? a, Object? b) {
    if (a is num && b is num) return a == b;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_jsonEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  void _check(
    Map<String, Object?> schema,
    Object? v,
    String path,
    List<String> errors,
  ) {
    for (final key in schema.keys) {
      if (_annotations.contains(key)) continue;
      final s = schema[key];
      switch (key) {
        case r'$ref':
          _check(_resolve(s! as String), v, path, errors);
        case 'type':
          final types = s is List ? s.cast<String>() : <String>[s! as String];
          if (!types.any((t) => _isType(t, v))) {
            errors.add('$path: expected ${types.join('|')}, got ${v.runtimeType}');
          }
        case 'enum':
          if (!(s! as List).any((e) => _jsonEquals(e, v))) {
            errors.add('$path: $v not in enum');
          }
        case 'const':
          if (!_jsonEquals(s, v)) errors.add('$path: expected const $s');
        case 'minimum':
          if (v is num && v < (s! as num)) errors.add('$path: $v < minimum $s');
        case 'maximum':
          if (v is num && v > (s! as num)) errors.add('$path: $v > maximum $s');
        case 'maxLength':
          if (v is String && v.length > (s! as num)) {
            errors.add('$path: longer than $s');
          }
        case 'minItems':
          if (v is List && v.length < (s! as num)) {
            errors.add('$path: fewer than $s items');
          }
        case 'maxItems':
          if (v is List && v.length > (s! as num)) {
            errors.add('$path: more than $s items');
          }
        case 'required':
          if (v is Map) {
            for (final r in (s! as List).cast<String>()) {
              if (!v.containsKey(r)) errors.add('$path: missing required "$r"');
            }
          }
        case 'oneOf':
          final matches = <int>[];
          final branches = (s! as List).cast<Map<String, Object?>>();
          for (var i = 0; i < branches.length; i++) {
            final e = <String>[];
            _check(branches[i], v, path, e);
            if (e.isEmpty) matches.add(i);
          }
          if (matches.length != 1) {
            errors.add('$path: matches ${matches.length} oneOf branches');
            if (matches.isEmpty) {
              // Report the errors of the closest branch (the first object one).
              for (final b in branches) {
                final e = <String>[];
                _check(b, v, path, e);
                if (b[r'$ref'] != null) {
                  errors.addAll(e);
                  break;
                }
              }
            }
          }
        case 'items':
          if (v is List) {
            final prefix = (schema['prefixItems'] as List?)?.length ?? 0;
            for (var i = prefix; i < v.length; i++) {
              _check((s! as Map<Object?, Object?>).cast<String, Object?>(), v[i], '$path[$i]', errors);
            }
          }
        case 'prefixItems':
          if (v is List) {
            final items = (s! as List).cast<Map<String, Object?>>();
            for (var i = 0; i < items.length && i < v.length; i++) {
              _check(items[i], v[i], '$path[$i]', errors);
            }
          }
        case 'properties':
        case 'patternProperties':
        case 'additionalProperties':
          if (key == 'properties' ||
              (key == 'patternProperties' && !schema.containsKey('properties')) ||
              (key == 'additionalProperties' &&
                  !schema.containsKey('properties') &&
                  !schema.containsKey('patternProperties'))) {
            _checkObject(schema, v, path, errors);
          }
        default:
          throw ArgumentError('JsonSchemaLite: unsupported keyword "$key" at $path');
      }
    }
  }

  void _checkObject(
    Map<String, Object?> schema,
    Object? v,
    String path,
    List<String> errors,
  ) {
    if (v is! Map) return;
    final props = (schema['properties'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    final patterns = (schema['patternProperties'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    final additional = schema['additionalProperties'];
    for (final e in v.entries) {
      final k = e.key.toString();
      var matched = false;
      final p = props[k];
      if (p != null) {
        matched = true;
        _check((p as Map<Object?, Object?>).cast<String, Object?>(), e.value, '$path.$k', errors);
      }
      for (final pe in patterns.entries) {
        if (RegExp(pe.key).hasMatch(k)) {
          matched = true;
          _check(
            (pe.value! as Map<Object?, Object?>).cast<String, Object?>(),
            e.value,
            '$path.$k',
            errors,
          );
        }
      }
      if (!matched) {
        if (additional == false) {
          errors.add('$path: unexpected property "$k"');
        } else if (additional is Map) {
          _check(additional.cast<String, Object?>(), e.value, '$path.$k', errors);
        }
      }
    }
  }
}
