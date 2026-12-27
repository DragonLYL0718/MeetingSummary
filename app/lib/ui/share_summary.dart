import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../core/lang.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import '../state/summary_languages.dart';
import '../state/summary_sharing.dart';
import '../sync/share_api.dart';
import 'common.dart';
import 'lang_picker.dart';
import 'summary_editor.dart';
import 'theme.dart';
import 'translation_sync.dart';
import 'widgets.dart';

Future<void> showSummarySharing(BuildContext context, String summaryId, {Lang? language}) =>
    showAppDialog<void>(context, (_) => _ShareDialog(id: summaryId, language: language), dismissible: false);

String _lang(String language) => Lang.decode(language)?.name ?? tr('Original');

String _linkLabel(SummaryShare row) =>
    '${_lang(row.language)} · ${row.id.length > 6 ? row.id.substring(0, 6) : row.id}';

class SummaryPublicationStatus extends ConsumerWidget {
  const SummaryPublicationStatus({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(summarySharesProvider(id)).value ?? const [];
    if (rows.isEmpty) return const SizedBox.shrink();
    final latest = ref.watch(shareRevisionProvider(id)).value ?? 0;
    final issues = ref.watch(shareIssuesProvider).value ?? const {};
    final waiting = <String>{};
    final failed = <String>{};
    for (final row in rows) {
      if (expiredShare(row) || row.revoking || row.revision == 0) continue;
      if (issues[row.id] == TranslationPending().message) continue;
      if (issues.containsKey(row.id)) {
        failed.add(_lang(row.language));
      } else if (latest > row.revision) {
        waiting.add(_lang(row.language));
      }
    }
    if (failed.isEmpty && waiting.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: failed.isNotEmpty
          ? Note(tr('Links in {0} still show the last published version. Retrying automatically.', [failed.join(', ')]))
          : Text(tr('Updating shared links in {0}…', [waiting.join(', ')]), style: TStyle.caption(context)),
    );
  }
}

class SummaryShareNotice extends ConsumerWidget {
  const SummaryShareNotice({super.key, required this.summaryId, this.deleting = false});
  final String summaryId;
  final bool deleting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shares = ref.watch(summarySharesProvider(summaryId)).value ?? const [];
    final languages = shares.where((s) => !expiredShare(s) && !s.revoking && s.revision > 0)
        .map((s) => deleting ? _linkLabel(s) : _lang(s.language)).toSet();
    if (languages.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Note(deleting
          ? tr('Deleting will revoke links in {0}. Offline links may still work until revocation is confirmed.', [languages.join(', ')])
          : tr('Shared links in {0} follow the original or their last synced translation.', [languages.join(', ')])),
    );
  }
}

List<(String, String)> get _expiryOptions => [
  ('1', tr('1 day')), ('7', tr('7 days')), ('30', tr('30 days')), ('0', tr('No expiration')),
];
int _expiry(String days) => days == '0' ? 0 : nowMs() + Duration(days: int.parse(days)).inMilliseconds;

class _ShareDialog extends ConsumerStatefulWidget {
  const _ShareDialog({required this.id, this.language});
  final String id;
  final Lang? language;

  @override
  ConsumerState<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends ConsumerState<_ShareDialog> {
  late Lang? language = widget.language;
  final password = TextEditingController();
  final previewHeading = GlobalKey();
  String days = '7';
  bool usePassword = false;
  bool includePassword = true;
  bool busy = false;
  String? error;
  String? message;
  SummaryVersion? preview;
  String? createdId;

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      message = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) error = shareError(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _copy(String value, String notice) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      message = notice;
    } catch (_) {
      error = tr('Could not copy. Select the text below to copy it manually.');
      if (mounted) {
        await showAppDialog<void>(context, (ctx) => AlertDialog(
          title: Text(tr('Copy manually')),
          content: SingleChildScrollView(child: SelectableText(value)),
          actions: [Btn(tr('Close'), onPressed: () => Navigator.pop(ctx))],
        ));
      }
    }
  }

  Future<void> _select(String choice) async {
    final selected = choice == otherLang
        ? (await askLanguages(context, ref, speech: false))?.firstOrNull
        : Lang.decode(choice);
    if (!mounted || (choice == otherLang && selected == null)) return;
    setState(() {
      language = selected;
      preview = null;
      message = error = null;
      createdId = null;
    });
  }

  void _preview() => _run(() async {
    preview = await ref.read(summaryLanguagesProvider).load(widget.id, language, refresh: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final heading = previewHeading.currentContext;
      if (heading != null) Scrollable.ensureVisible(heading, duration: const Duration(milliseconds: 200));
    });
  });

  void _create() => _run(() async {
    final value = preview!;
    final pass = usePassword ? password.text.trim() : '';
    if (usePassword && (pass.length < 8 || pass.contains(RegExp(r'[\r\n]')))) {
      throw StateError(tr('Use at least 8 characters for the password.'));
    }
    final sharing = ref.read(sharingProvider);
    final expiresAt = _expiry(days);
    final ShareKeys secret;
    try {
      secret = await sharing.create(value, password: pass, expiresAt: expiresAt);
    } on StaleSharePreview {
      preview = null;
      rethrow;
    }
    if (!mounted) return;
    final url = secret.url(sharing.api.origin);
    final full = !usePassword || includePassword;
    final text = full ? shareInvitation(value, url, pass, expiresAt) : url;
    createdId = secret.id;
    preview = null;
    password.clear();
    usePassword = false;
    includePassword = true;
    await _copy(text, full ? tr('Invitation copied') : tr('Link copied'));
  });

  Future<void> _manage(SummaryShare row, String command) => _run(() async {
    final sharing = ref.read(sharingProvider);
    if (command == 'revoke') {
      if (await confirm(context, tr('Revoke this link?'), tr('Anyone using this link will lose access.'), ok: tr('Revoke link'))) {
        await sharing.revoke(row);
        message = tr('Link revoked');
      }
    } else if (command.startsWith('expiry:')) {
      await sharing.changeExpiry(row, _expiry(command.substring(7)));
      message = tr('Expiration updated');
    } else if (command == 'retry') {
      await sharing.refresh();
    } else {
      final secret = await sharing.keys(row);
      if (!mounted) return;
      final url = secret.url(sharing.api.origin);
      if (command == 'password') {
        await _copy(secret.password, tr('Password copied'));
      } else if (command == 'invitation') {
        final value = await ref.read(summaryLanguagesProvider).load(widget.id, Lang.decode(row.language),
            refresh: false, create: false, allowSnapshot: true);
        if (mounted) await _copy(shareInvitation(value, url, secret.password, row.expiresAt), tr('Invitation copied'));
      } else {
        await _copy(url, tr('Link copied'));
      }
    }
  });

  Widget _existing(SummaryShare row, String? issue) {
    final expired = expiredShare(row);
    final end = fromMs(row.expiresAt);
    final pending = row.revoking || row.revision == 0;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(row.protected ? Icons.lock_outline : Icons.link, color: context.c.brand, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_linkLabel(row), style: TStyle.bodyStrong(context)),
              Text(row.revoking ? tr('Revocation pending. The link may still work.')
                  : row.revision == 0 ? tr('Awaiting confirmation from the sharing service.')
                  : expired ? tr('Expired')
                  : row.expiresAt == 0 ? tr('No expiration')
                  : tr('Expires {0}', ['${dayDate(end)} ${hm(end)}']), style: TStyle.caption(context)),
            ])),
            if (!expired && !pending)
              IconButton(onPressed: busy ? null : () => _manage(row, 'link'),
                tooltip: tr('Copy link'), icon: const Icon(Icons.copy_rounded, size: 18)),
            PopupMenuButton<String>(
              enabled: !busy,
              onSelected: (command) => _manage(row, command),
              itemBuilder: (_) => [
                if (!pending && !expired) ...[
                  PopupMenuItem(value: 'invitation', child: Text(row.protected
                      ? tr('Copy invitation with password') : tr('Copy invitation'))),
                  if (row.protected) PopupMenuItem(value: 'password', child: Text(tr('Copy password'))),
                  const PopupMenuDivider(),
                  for (final (days, label) in _expiryOptions)
                    PopupMenuItem(value: 'expiry:$days', child: Text(tr('Set expiration · {0}', [label]))),
                  const PopupMenuDivider(),
                ],
                if (issue != null && issue != TranslationPending().message)
                  PopupMenuItem(value: 'retry', child: Text(tr('Retry'))),
                PopupMenuItem(value: 'revoke', child: Text(tr('Revoke link'), style: TextStyle(color: context.c.record))),
              ],
            ),
          ]),
          if (issue != null) Text(issue, style: TStyle.caption(context).copyWith(color: context.c.record)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = ref.watch(summaryProvider(widget.id)).value;
    final translations = ref.watch(summaryTranslationsProvider(widget.id)).value ?? const [];
    final links = ref.watch(summarySharesProvider(widget.id)).value ?? const [];
    final issues = ref.watch(shareIssuesProvider).value ?? const {};
    final sourceLang = Lang.decode(source?.language);
    final current = language == sourceLang ? null : language;
    final tasks = ref.watch(summaryTodosProvider(widget.id)).value;
    final row = translations.where((t) => Lang.decode(t.language) == current).firstOrNull;
    final stale = current != null && source != null && row != null &&
        (tasks == null || SummaryVersion.saved(source, tasks, row) == null);
    final options = <Lang>{
      for (final row in translations) ?Lang.decode(row.language),
      ?current,
      ...commonLangs,
    }..remove(sourceLang);
    final creating = createdId == null;
    return PopScope(
      canPop: !busy,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
        child: SizedBox(width: 540, child: DialogPanel(child: Material(type: MaterialType.transparency, child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(tr('Share summary'), style: TStyle.title(context))),
              IconButton(onPressed: busy ? null : () => Navigator.pop(context),
                  tooltip: tr('Close'), icon: const Icon(Icons.close)),
            ]),
            Flexible(child: SingleChildScrollView(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (creating) ...[
                  Text(current == null ? tr('Only this language is shared. This link follows updates to this summary.')
                      : tr('Only this translation is shared. Sync it manually after editing the original.'),
                      style: TStyle.body(context)),
                  const SizedBox(height: 16),
                  AbsorbPointer(absorbing: busy, child: Wrap(spacing: 10, runSpacing: 10, children: [
                    PickerChip(icon: Icons.translate, label: current?.name ?? sourceLang?.name ?? tr('Original'),
                      highlight: true,
                      items: [
                        ('', sourceLang?.name ?? tr('Original')),
                        for (final lang in options) (lang.encode(), lang.name),
                        (otherLang, tr('Other language…')),
                      ],
                      onSelected: _select),
                    PickerChip(icon: Icons.schedule, label: _expiryOptions.firstWhere((e) => e.$1 == days).$2,
                      items: _expiryOptions, onSelected: (v) => setState(() => days = v)),
                  ])),
                  if (stale) ...[
                    const SizedBox(height: 10),
                    Note(TranslationPending().message),
                    Btn(tr('Sync translations'), dense: true, kind: BtnKind.primary, onPressed: busy ? null : () async {
                      setState(() {preview = null; error = null;});
                      await promptTranslationSync(context, ref, widget.id);
                    }),
                  ] else if (current != null && row == null) Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(tr('Adding or refreshing a language sends the summary and its to-dos to Gemini and uses your API quota.'),
                        style: TStyle.caption(context)),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Password protection'), style: TStyle.bodyStrong(context)),
                    value: usePassword,
                    onChanged: busy ? null : (v) => setState(() {
                      usePassword = v;
                      includePassword = true;
                      password.text = v ? newSharePassword() : '';
                    }),
                  ),
                  if (usePassword) ...[
                    TextField(
                      controller: password, enabled: !busy, maxLength: 128,
                      autocorrect: false, enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: tr('Password'), counterText: '',
                        suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(tooltip: tr('Generate a new password'), icon: const Icon(Icons.refresh),
                            onPressed: busy ? null : () => password.text = newSharePassword()),
                          IconButton(tooltip: tr('Copy password'), icon: const Icon(Icons.copy, size: 18),
                            onPressed: busy ? null : () => _run(() => _copy(password.text.trim(), tr('Password copied')))),
                        ]),
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(tr('Include password when copying'), style: TStyle.body(context)),
                      subtitle: Text(includePassword ? tr('Forwarding the invitation also shares the password.')
                          : tr('Copy the password separately.'), style: TStyle.caption(context)),
                      value: includePassword,
                      onChanged: busy ? null : (v) => setState(() => includePassword = v == true),
                    ),
                  ],
                  if (preview case final value? when !stale) ...[
                    const SizedBox(height: 8),
                    Text(tr('Shared preview'), key: previewHeading, style: TStyle.bodyStrong(context)),
                    const SizedBox(height: 6),
                    _Preview(version: value),
                  ],
                ],
                if (links.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(tr('Shared links'), style: TStyle.heading(context)),
                  for (final row in links) _existing(row, issues[row.id]),
                ],
              ],
            ))),
            const SizedBox(height: 10),
            if (error != null || message != null) Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Note(error ?? message!, tone: error != null ? Tone.red : Tone.green),
            ),
            Wrap(spacing: 8, runSpacing: 6, alignment: WrapAlignment.end, children: [
              if (!creating) Btn(tr('Create another link'), dense: true,
                onPressed: busy ? null : () => setState(() {createdId = null; message = error = null;})),
              if (!creating) Btn(tr('Done'), kind: BtnKind.primary, dense: true,
                onPressed: busy ? null : () => Navigator.pop(context)),
              if (creating && !stale) Btn(preview == null ? tr('Preview share')
                  : usePassword && !includePassword ? tr('Create and copy link') : tr('Create and copy invitation'),
                kind: BtnKind.primary, dense: true, busy: busy,
                onPressed: busy || source?.deleted != false ? null : preview == null ? _preview : _create),
            ]),
          ]),
        )))),
      ),
    );
  }
}

/// Use the reader's sections, including task status and timestamps.
class _Preview extends StatelessWidget {
  const _Preview({required this.version});
  final SummaryVersion version;

  @override
  Widget build(BuildContext context) {
    final content = version.content;
    if (content.markdown.isNotEmpty) {
      return AppCard(padding: const EdgeInsets.all(14), child: MarkdownBody(
        markdown: content.markdown, taskIds: version.taskIds, todos: version.todos,
      ));
    }
    final body = TStyle.body(context);
    final strong = TStyle.bodyStrong(context);
    final muted = TStyle.caption(context);
    final lines = <Widget>[
      Text(content.title, style: TStyle.heading(context)),
      if (content.tldr.isNotEmpty) Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(content.tldr, style: strong.copyWith(color: context.c.brand)),
      ),
    ];
    void section(String key, Iterable<Widget> children) {
      if (children.isEmpty) return;
      lines.add(Padding(padding: const EdgeInsets.only(top: 14), child: Text(version.labels[key]!, style: strong)));
      for (final child in children) {
        lines.add(Padding(padding: const EdgeInsets.only(top: 5), child: child));
      }
    }
    for (final (key, items) in [('points', content.points), ('decisions', content.decisions)]) {
      section(key, items.map((item) => Text.rich(TextSpan(text: '• ${item.text}', children: [
        if (item.ref.isNotEmpty) TextSpan(text: '   ${item.ref}', style: muted),
      ]), style: body)));
    }
    section('actions', version.todos.map((t) {
      final details = [t.owner, t.due].where((s) => s.isNotEmpty).join(' · ');
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(t.done ? Icons.check_box : Icons.check_box_outline_blank, size: 17, color: context.c.brand),
        const SizedBox(width: 6),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t.body, style: t.done ? body.copyWith(decoration: TextDecoration.lineThrough) : body),
          if (details.isNotEmpty) Text(details, style: muted),
        ])),
      ]);
    }));
    section('openQuestions', content.openQuestions.map((q) => Text('• $q', style: body)));
    return AppCard(padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: lines));
  }
}
