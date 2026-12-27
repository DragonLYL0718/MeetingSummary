import 'dart:convert';

import '../core/lang.dart';
import 'assets.dart';

/// A file is pinned by its digest, not by a mutable upstream version label.
class PackFile {
  PackFile(Map<String, dynamic> row)
    : name = row['name'] as String,
      url = Uri.parse(row['url'] as String),
      bytes = row['bytes'] as int,
      hash = row['sha256'] as String {
    if (!url.isScheme('https') ||
        bytes <= 0 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('Invalid model file');
    }
  }

  final String name, hash;
  final Uri url;
  final int bytes;
}

class ModelPack {
  ModelPack(Map<String, dynamic> row, this.assets)
    : id = row['id'] as String,
      source = row['source'] as String,
      target = row['target'] as String?,
      name = row['name'] as String,
      sourceName = (row['sourceName'] ?? row['name']) as String,
      targetName = row['targetName'] as String?,
      license = row['license'] as String,
      version = row['version'].toString(),
      files = (row['files'] as List)
          .cast<Map<String, dynamic>>()
          .map(PackFile.new)
          .toList() {
    if (files.isEmpty || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
      throw const FormatException('Invalid model');
    }
  }

  final String id, source, name, sourceName, license, version;
  final String? target, targetName;
  final List<String> assets;
  final List<PackFile> files;

  bool get isSpeech => target == null;
  String get publisher => isSpeech ? 'Vosk' : 'Mozilla';
  String get folder => isSpeech ? 'speech' : 'translation';
  int get bytes => files.fold(0, (sum, file) => sum + file.bytes);
  String key(PackFile file) => '${id}_${file.hash}';
}

Future<List<ModelPack>> bundledCatalog() async {
  final packs = <ModelPack>[];
  for (final kind in ['speech', 'translation']) {
    final data = jsonDecode(
      utf8.decode(await loadLocalAsset('$kind/catalog.json')),
    ) as Map;
    final assets = (data['assets'] as List).cast<String>();
    for (final row in data['packs'] as List) {
      packs.add(ModelPack(row as Map<String, dynamic>, assets));
    }
  }
  if (packs.map((p) => p.id).toSet().length != packs.length) {
    throw const FormatException('Duplicate model');
  }
  return packs;
}

String modelLanguage(String code) {
  final lang = speechLanguage(code);
  if (lang == 'zh' &&
      RegExp(r'[-_](hant|tw|hk|mo)\b', caseSensitive: false).hasMatch(code)) {
    return 'zh-Hant';
  }
  return lang;
}

class PackStatus {
  const PackStatus({
    this.installed = false,
    this.downloading = false,
    this.inUse = false,
    this.progress = 0,
    this.error,
  });

  final bool installed, downloading, inUse;
  final double progress;
  final String? error;
}

class PackRoute {
  PackRoute(
    this.packs,
    this.speechSupported,
    this.translationSupported,
    PackState state,
  ) : missing = packs.where((p) => !state.status(p.id).installed).toList();
  final List<ModelPack> packs, missing;
  final bool speechSupported, translationSupported;
  bool get pivot => packs.where((p) => !p.isSpeech).length == 2;
  int get downloadBytes => missing.fold(0, (n, p) => n + p.bytes);
}

class PackState {
  const PackState({
    this.packs = const [],
    this.loading = false,
    this.error,
    this.statuses = const {},
  });
  final List<ModelPack> packs;
  final bool loading;
  final String? error;
  final Map<String, PackStatus> statuses;
  PackStatus status(String id) => statuses[id] ?? const PackStatus();

  List<Lang> get sources => [
    for (final p in packs.where((p) => p.isSpeech))
      Lang(p.source, p.sourceName),
  ];

  List<Lang> targets(String code) {
    final source = modelLanguage(code);
    final all = <String, Lang>{};
    final via =
        source != 'en' &&
        packs.any((p) => p.source == source && p.target == 'en');
    for (final p in packs) {
      final to = p.target;
      if (to != null &&
          to != source &&
          (p.source == source || (via && p.source == 'en'))) {
        all[to] = Lang(to, p.targetName ?? to);
      }
    }
    return all.values.toList();
  }

  PackRoute route(
    String sourceCode,
    String targetCode, {
    required bool speech,
    required bool translation,
  }) {
    final src = modelLanguage(sourceCode), dst = modelLanguage(targetCode);
    ModelPack? find(String from, String? to) =>
        packs.where((p) => p.source == from && p.target == to).firstOrNull;
    final recognition = speech ? find(speechLanguage(sourceCode), null) : null;
    final selected = <ModelPack>[?recognition];
    var supported = !translation || (src.isNotEmpty && src == dst);
    if (!supported) {
      final direct = find(src, dst);
      if (direct != null) {
        selected.add(direct);
        supported = true;
      } else {
        final first = find(src, 'en'), second = find('en', dst);
        if (first != null && second != null) {
          selected.addAll([first, second]);
          supported = true;
        }
      }
    }
    return PackRoute(selected, !speech || recognition != null, supported, this);
  }
}
