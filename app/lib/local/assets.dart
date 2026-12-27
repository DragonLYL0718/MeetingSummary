import 'package:flutter/services.dart';

import 'assets_native.dart'
    if (dart.library.js_interop) 'assets_web.dart'
    as platform;

Future<Uint8List> loadLocalAsset(String path) => platform.loadAsset(path);
