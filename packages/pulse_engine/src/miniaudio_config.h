// miniaudio_config.h — feature selection for the vendored miniaudio.
// Must be included before every inclusion of miniaudio.h so the
// implementation TU and users agree on the configuration.
#pragma once

// Only device I/O is used: strip decoders/encoders, resource manager, node
// graph, high-level engine and generators (smaller binary, faster build).
#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
#define MA_NO_GENERATION

#if defined(__APPLE__)
// Link CoreAudio/AudioToolbox/CoreFoundation explicitly instead of dlopen()ing
// them at runtime (required for notarization / App Store). The build hook
// links these frameworks.
#define MA_NO_RUNTIME_LINKING
#endif
