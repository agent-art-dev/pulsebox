// Platform selection for createSampleStore() (js_interop first, see
// project_repository.dart).
export 'sample_store_base.dart';
export 'sample_store_io.dart'
    if (dart.library.js_interop) 'sample_store_web.dart';
