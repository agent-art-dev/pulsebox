import 'package:path_provider/path_provider.dart';

/// Path of the app documents directory (native only; never called on the
/// web, where platform services do not use the file system).
Future<String> documentsDirectoryPath() async =>
    (await getApplicationDocumentsDirectory()).path;
