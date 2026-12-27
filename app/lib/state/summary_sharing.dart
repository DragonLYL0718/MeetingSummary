import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../ai/gemini_retry.dart';
import '../core/lang.dart';
import '../core/summary_markdown.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../data/summary_shares.dart';
import '../l10n/l10n.dart';
import '../sync/firebase_auth.dart' show AuthException;
import '../sync/share_api.dart';
import 'services.dart';
import 'share_authority.dart';
import 'summary_languages.dart';
import 'sync.dart';

final summarySharesProvider = StreamProvider.autoDispose.family<List<SummaryShare>, String>(
  (ref, id) => ref.watch(repoProvider).watchShares(id),
);

final shareRevisionProvider = StreamProvider.autoDispose.family<int, String>(
  (ref, id) => ref.watch(repoProvider).watchShareRevision(id),
);

final shareApiProvider = Provider<ShareApi>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return ShareApi(client);
});

final sharingProvider = Provider<Sharing>((ref) {
  ref.watch(shareAuthorityProvider);
  final sharing = Sharing(ref, ref.watch(repoProvider), ref.watch(shareApiProvider));
  ref.onDispose(sharing.close);
  return sharing;
});

final shareIssuesProvider = StreamProvider<Map<String, String>>((ref) => ref.watch(sharingProvider).issues);

/// The only data allowed onto the reader page. Never serialize a database
/// row or the model prompt, even inside the encrypted envelope.
String shareDocument(SummaryVersion version) => jsonEncode({
  'lang': version.language?.code ?? 'und',
  if (version.content.markdown.isNotEmpty) ...{
    'title': version.content.title,
    'blocks': [
      for (final line in markdownLines(version.content.markdown))
        if (line.kind != MarkdownKind.fence) {
          'kind': line.kind.name,
          'text': line.text,
          if (line.level > 0) 'level': line.level,
          if (line.marker.isNotEmpty) 'marker': line.marker,
          if (line.task case final task?) ...{'owner': task.owner, 'due': task.due, 'done': task.done},
        },
    ],
  } else ...{
    ...version.content.toJson(),
    'actions': [
      for (final a in version.todos)
        {'text': a.body, 'owner': a.owner, 'due': a.due, 'done': a.done},
    ],
  },
  'labels': version.labels,
});

String shareInvitation(SummaryVersion version, String url, String password, int expiresAt) {
  final labels = version.labels;
  final expiry = expiresAt == 0
      ? labels['never']
      : "${DateTime.fromMillisecondsSinceEpoch(expiresAt, isUtc: true).toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC";
  return [
    version.content.title.replaceAll(RegExp(r'[\r\n]+'), ' '),
    '${labels['link']}: $url',
    if (password.isNotEmpty) '${labels['password']}: $password',
    '${labels['expires']}: $expiry',
  ].join('\n');
}

class StaleSharePreview extends StateError {
  StaleSharePreview() : super(tr('The summary changed. Preview it again.'));
}

String shareError(Object error) {
  if (error is GeminiRateLimit) return error.message;
  if (error is AuthException) return error.toString();
  if (error is StateError) return error.message;
  if (error is ShareFailure) return error.toString();
  return tr('Could not update the share. Check your connection and try again.');
}

String get authorizationHint => tr('Use Settings → Account and sync → Authorize link management on this device.');

bool expiredShare(SummaryShare row) => row.expiresAt != 0 && row.expiresAt <= nowMs();

class Sharing {
  Sharing(this.ref, this.repo, this.api) {
    final db = repo.db;
    final tables = {db.summaries.actualTableName, db.actionItems.actualTableName,
      db.summaryTranslations.actualTableName, db.summaryShares.actualTableName};
    _changes = db.tableUpdates().listen((updates) {
      if (updates.any((u) => tables.contains(u.table))) _schedule();
    });
    ref.listen(syncProvider.select((s) => s.syncing), (previous, syncing) {
      if (!syncing) _schedule();
    });
    _retry = Timer.periodic(const Duration(minutes: 2), (_) => _schedule());
    _schedule();
  }

  final Ref ref;
  final Repo repo;
  final ShareApi api;
  final _issues = StreamController<Map<String, String>>.broadcast();
  final _pending = <String, String>{};
  final _creating = <String>{};
  late final StreamSubscription _changes;
  late final Timer _retry;
  Timer? _timer;
  bool _closed = false;
  bool _running = false;

  Stream<Map<String, String>> get issues async* {
    yield Map.unmodifiable(_pending);
    yield* _issues.stream;
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _retry.cancel();
    _changes.cancel();
    _issues.close();
  }

  void _schedule() {
    if (_closed) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 800), refresh);
  }

  void _report(String id, [String? message]) {
    if (_closed || _pending[id] == message) return;
    if (message == null) {
      _pending.remove(id);
    } else {
      _pending[id] = message;
    }
    _issues.add(Map.unmodifiable(_pending));
  }

  Future<ShareKeys> keys(SummaryShare row) async {
    final key = await ref.read(shareAuthorityProvider).key();
    if (key == null) throw StateError(authorizationHint);
    return ShareKeys.unwrap(key, row.id, row.summaryId, row.language, row.payload);
  }

  Future<ShareKeys> create(SummaryVersion preview, {required String password, required int expiresAt}) async {
    final authority = await ref.read(shareAuthorityProvider).key(create: true);
    if (authority == null) throw StateError(authorizationHint);
    final keys = await ShareKeys.generate(password);
    final box = await keys.sealContent(shareDocument(preview));
    final id = preview.summary.id;
    final language = preview.language?.encode() ?? '';
    final payload = await keys.wrap(authority, id, language);
    if (_closed) throw StateError(tr('The library changed.'));
    final revision = await repo.shareRevision(id, preview: preview);
    if (revision == null || revision < 1) throw StaleSharePreview();
    // Record a recovery handle before sending. If the response is lost,
    // authorized devices can retire the unconfirmed link after a grace period.
    final row = SummaryShare(
      id: keys.id, summaryId: id, language: language, payload: payload, revision: 0,
      expiresAt: expiresAt, protected: password.isNotEmpty, revoking: false, updatedAt: nowMs(),
      deleted: false, dirty: true,
    );
    _creating.add(row.id);
    try {
      await repo.saveShare(row);
      try {
        await api.create(keys, box, expiresAt, revision);
      } on ShareFailure catch (e) {
        if (!_closed && e.status >= 400 && e.status < 500) await repo.retireShare(row.id);
        rethrow;
      }
      if (_closed) throw StateError(tr('The library changed.'));
      await repo.changeShare(row.id, SummarySharesCompanion(revision: Value(revision)));
      return keys;
    } finally {
      _creating.remove(row.id);
    }
  }

  Future<void> changeExpiry(SummaryShare row, int expiresAt) async {
    await api.setExpiry(await keys(row), expiresAt);
    if (!_closed) await repo.changeShare(row.id, SummarySharesCompanion(expiresAt: Value(expiresAt)));
  }

  Future<void> revoke(SummaryShare row) async {
    final secret = await keys(row);
    if (!row.revoking) {
      await repo.changeShare(row.id, const SummarySharesCompanion(revoking: Value(true)));
    }
    try {
      await api.revoke(secret);
      if (!_closed) await repo.retireShare(row.id);
      _report(row.id);
    } catch (_) {
      _report(row.id, tr('Revocation pending. The link may still work.'));
      rethrow;
    }
  }

  Future<void> refresh() async {
    if (_closed) return;
    if (_running) {
      _schedule();
      return;
    }
    if (ref.read(syncProvider).syncing) return;
    _running = true;
    try {
      final rows = await repo.activeShares();
      _report('');
      for (final id in _pending.keys.toList()) {
        if (!rows.any((r) => r.id == id)) _report(id);
      }
      for (final row in rows) {
        if (_closed) return;
        try {
          await _refreshLink(row);
          _report(row.id);
        } catch (e) {
          if (_closed) return;
          if (e is ShareFailure && e.status == 410) {
            await repo.retireShare(row.id);
            _report(row.id);
          } else {
            final revoking = row.revoking || await repo.shareRevision(row.summaryId) == -1;
            _report(row.id, revoking ? tr('Revocation pending. The link may still work.') : shareError(e));
          }
        }
      }
    } catch (_) {
      if (!_closed) _report('', tr('Unable to check shared links. Retrying automatically.'));
    } finally {
      _running = false;
    }
  }

  Future<void> _refreshLink(SummaryShare row) async {
    if (_creating.contains(row.id)) return;
    final revision = await repo.shareRevision(row.summaryId);
    if (row.revision == 0 && nowMs() - row.updatedAt < 120000) return;
    if (row.revoking || revision == -1 || row.revision == 0) {
      await revoke(row);
      return;
    }
    if (revision == null || revision <= row.revision || expiredShare(row)) return;
    final secret = await keys(row);
    if (_closed) return;
    final version = await ref.read(summaryLanguagesProvider).load(
      row.summaryId, Lang.decode(row.language), refresh: false, create: false,
    );
    final box = await secret.sealContent(shareDocument(version));
    if (_closed) return;
    final current = await repo.shareById(row.id);
    if (current == null || current.revoking || current.revision >= revision ||
        await repo.shareRevision(row.summaryId, preview: version) != revision) {
      return;
    }
    try {
      await api.publish(secret, box, revision);
    } on ShareFailure catch (e) {
      // The same edit can arrive from two authorized devices.
      if (e.status != 409 || e.revision != revision) rethrow;
    }
    if (!_closed) await repo.changeShare(row.id, SummarySharesCompanion(revision: Value(revision)));
  }
}
