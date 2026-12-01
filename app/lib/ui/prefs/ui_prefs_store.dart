/// Small key/value store for UI preferences (tile layout). Values must be
/// JSON-encodable. Implementations never throw.
abstract interface class UiPrefsStore {
  Future<Map<String, Object?>?> load();
  Future<void> save(Map<String, Object?> data);
}

/// In-memory store (tests, fallback).
final class MemoryUiPrefsStore implements UiPrefsStore {
  MemoryUiPrefsStore([this.data]);

  Map<String, Object?>? data;
  int saves = 0;

  @override
  Future<Map<String, Object?>?> load() async =>
      data == null ? null : Map<String, Object?>.of(data!);

  @override
  Future<void> save(Map<String, Object?> data) async {
    saves++;
    this.data = Map<String, Object?>.of(data);
  }
}
