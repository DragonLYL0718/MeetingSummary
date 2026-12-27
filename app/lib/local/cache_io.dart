import 'dart:io';

import 'package:flutter/services.dart';

import 'package:path_provider/path_provider.dart';

import 'packs.dart';

class DeviceCache implements ModelCache, CapacityCheck {
  static const _channel = MethodChannel('meeting_summary/model_storage');

  @override
  Future<int?> freeBytes() async =>
      _channel.invokeMethod<int>('freeBytes', (await _root()).path);

  Future<Directory> _root() async {
    final base = Platform.isIOS || Platform.isAndroid
        ? await getApplicationCacheDirectory()
        : await getApplicationSupportDirectory();
    return Directory('${base.path}/local-models').create(recursive: true);
  }

  @override
  Future<Map<String, int>> inventory() async {
    final root = await _root();
    final files = <String, int>{};
    await for (final file in root.list(followLinks: false)) {
      if (file is File) files[file.uri.pathSegments.last] = await file.length();
    }
    return files;
  }

  @override
  Future<Uint8List> read(String key) async =>
      File('${(await _root()).path}/$key').readAsBytes();

  @override
  Future<void> put(String key, Uint8List bytes) async {
    final dst = '${(await _root()).path}/$key';
    final temp = File('$dst.${DateTime.now().microsecondsSinceEpoch}.part');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(dst);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  @override
  Future<void> remove(String key) async {
    final file = File('${(await _root()).path}/$key');
    if (await file.exists()) await file.delete();
  }
}
