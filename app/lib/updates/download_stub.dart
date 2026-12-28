import 'package:http/http.dart' as http;

import 'release.dart';

const supportsAppUpdates = false;

Future<String> downloadUpdate(
  http.Client client,
  UpdateRelease release,
  UpdateTarget target,
  bool Function(int) progress,
) => throw UnsupportedError('Updates are available on Android and Windows.');
