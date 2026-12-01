// Platform selection for createAgentLinkStore() (js_interop first, see
// project_repository.dart).
export 'agent_link_store_io.dart'
    if (dart.library.js_interop) 'agent_link_store_web.dart';
