import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'release.dart';

bool get supportsAppUpdates => Platform.isAndroid || Platform.isWindows;

/// Keep large APKs out of memory and never hand a partial file to the OS.
Future<String> downloadUpdate(
  http.Client client,
  UpdateRelease release,
  UpdateTarget target,
  bool Function(int) progress, {
  Directory? temp,
}) async {
  final directory = Directory(p.join((temp ?? await getTemporaryDirectory()).path, 'meeting-summary-updates'));
  await directory.create(recursive: true);
  final destination = p.join(directory.path, target.filename);
  final partial = File('$destination.${DateTime.now().microsecondsSinceEpoch}.part');
  try {
    final request = http.Request('GET', release.downloadUrl(target));
    final response = await client.send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) throw http.ClientException('Download failed');
    if (response.contentLength != null && response.contentLength != release.bytes) throw const FormatException();
    var received = 0;
    final sink = await partial.open(mode: FileMode.write);
    try {
      await for (final chunk in response.stream.timeout(const Duration(seconds: 30))) {
        received += chunk.length;
        if (received > release.bytes) throw const FormatException();
        if (!progress(received)) throw http.ClientException('Cancelled');
        await sink.writeFrom(chunk);
      }
    } finally {
      await sink.close();
    }
    if (received != release.bytes || (await sha256.bind(partial.openRead()).single).toString() != release.sha256) {
      throw const FormatException();
    }
    if (!progress(received)) throw http.ClientException('Cancelled');
    return (await partial.rename(destination)).path;
  } finally {
    if (await partial.exists()) await partial.delete();
  }
}
