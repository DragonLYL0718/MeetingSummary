/// A person can belong to multiple projects in one account's library.
/// Neither a display name nor a diarization number is an identity.
class VoicePerson {
  const VoicePerson({
    required this.id,
    required this.name,
    this.projects = const {},
    this.global = false,
    this.provisional = false,
  });

  final String id, name;
  final Set<String> projects;
  final bool global, provisional;

  VoicePerson copyWith({String? name, Set<String>? projects, bool? global}) => VoicePerson(
    id: id,
    name: name ?? this.name,
    projects: projects ?? this.projects,
    global: global ?? this.global,
    provisional: provisional && (name == null || name.trim() == this.name),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'projects': projects.toList(),
    'global': global,
    if (provisional) 'provisional': true,
  };

  factory VoicePerson.fromJson(Map<String, dynamic> json) => VoicePerson(
    id: json['id'] as String,
    name: json['name'] as String,
    projects: Set<String>.from(json['projects'] as List),
    global: json['global'] == true,
    provisional: json['provisional'] == true,
  );
}

/// A reference to original audio is optional. Never keep an extra copy of it.
class VoiceSample {
  const VoiceSample({
    required this.id,
    required this.personId,
    required this.model,
    required this.vector,
    required this.createdAt,
    this.recordingId,
    this.startMs = 0,
    this.endMs = 0,
    this.learned = false,
  });

  final String id, personId, model;
  final List<double> vector;
  final int createdAt, startMs, endMs;
  final String? recordingId;
  final bool learned;

  VoiceSample forPerson(String id) => VoiceSample(
    id: this.id,
    personId: id,
    model: model,
    vector: vector,
    createdAt: createdAt,
    recordingId: recordingId,
    startMs: startMs,
    endMs: endMs,
    learned: learned,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'personId': personId,
    'model': model,
    'vector': vector,
    'createdAt': createdAt,
    'recordingId': ?recordingId,
    'startMs': startMs,
    'endMs': endMs,
    if (learned) 'learned': true,
  };

  factory VoiceSample.fromJson(Map<String, dynamic> json) {
    final v = (json['vector'] as List).cast<num>().map((n) => n.toDouble()).toList();
    if (v.isEmpty || v.length > 4096 || v.any((n) => !n.isFinite)) throw const FormatException('Invalid voiceprint');
    return VoiceSample(
      id: json['id'] as String,
      personId: json['personId'] as String,
      model: json['model'] as String,
      vector: v,
      createdAt: json['createdAt'] as int,
      recordingId: json['recordingId'] as String?,
      startMs: json['startMs'] as int? ?? 0,
      endMs: json['endMs'] as int? ?? 0,
      learned: json['learned'] == true,
    );
  }
}

class VoiceLibrary {
  const VoiceLibrary({
    this.people = const [],
    this.samples = const [],
    this.unlocked = false,
    this.remembered = false,
    this.managed = false,
    this.hasLegacy = false,
    this.hasLockedLegacy = false,
    this.hasVault = false,
    this.hasLockedVault = false,
    this.aliases = const {},
  });

  final List<VoicePerson> people;
  final List<VoiceSample> samples;
  final bool unlocked, remembered, hasVault, hasLockedVault;
  final bool managed, hasLegacy, hasLockedLegacy;
  final Map<String, String> aliases;

  VoicePerson? person(String? id) => people.where((p) => p.id == (aliases[id] ?? id)).firstOrNull;
  Map<String, String> get names {
    final names = {for (final p in people) p.id: p.name};
    for (final entry in aliases.entries) {
      final name = names[entry.value];
      if (name != null) names[entry.key] = name;
    }
    return names;
  }
}
