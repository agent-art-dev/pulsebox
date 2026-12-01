// Platform selection for createRecordingStore() (js_interop first, see
// project_repository.dart).
export 'recording_store_base.dart';
export 'recording_store_io.dart'
    if (dart.library.js_interop) 'recording_store_web.dart';
