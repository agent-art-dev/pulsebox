// Platform selection for createUiPrefsStore() (js_interop first, like the
// project repository and the Agent Link store).
export 'ui_prefs_store_io.dart'
    if (dart.library.js_interop) 'ui_prefs_store_web.dart';
