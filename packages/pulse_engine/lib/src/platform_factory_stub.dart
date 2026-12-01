// Fallback: no files, no MIDI. Same top-level API as the other factories.

import 'platform_services.dart';

/// Creates the platform services. [documentsDirectory] is used on native
/// platforms only (base folder for `Pulsebox/files`).
PlatformServices createPlatformServices({
  Future<String> Function()? documentsDirectory,
}) => MemoryPlatformServices();
