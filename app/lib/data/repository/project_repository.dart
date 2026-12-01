// Platform selection for ProjectRepository (same public API everywhere):
// * web (dart:js_interop): IndexedDB, one key per pattern/song (localStorage
//   migration/fallback),
// * everything else (dart:io): JSON file in the documents directory.
//
// js_interop is tested first: dart:io's conditional-import flag is false on
// the web compilers, and the Dart VM has no dart:js_interop.
export 'project_repository_io.dart'
    if (dart.library.js_interop) 'project_repository_web.dart';
