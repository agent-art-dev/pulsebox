// Platform selection for the Agent Link WebSocket (same rule as
// project_repository.dart: js_interop is tested first because dart:io's
// conditional-import flag is false on the web compilers).
export 'pcp_socket_io.dart' if (dart.library.js_interop) 'pcp_socket_web.dart';
