import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/gemini_client.dart';
import '../ai/model_catalog.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';

/// Models the saved Gemini key can call; null until a key is checked.
class AvailableModels extends Notifier<AsyncValue<List<RemoteModel>>?> {
  @override
  AsyncValue<List<RemoteModel>>? build() => null;

  Future<void> load(String key) async {
    if (key.isEmpty) {
      state = null;
      return;
    }
    state = const AsyncLoading();
    final client = GeminiClient(key);
    final result = await AsyncValue.guard(client.listModels);
    client.close();
    if (ref.mounted) state = result;
  }
}

final availableModelsProvider = NotifierProvider<AvailableModels, AsyncValue<List<RemoteModel>>?>(AvailableModels.new);

String _count(int? n) => switch (n) {
  null => tr('no limit'),
  >= 1000000 => '${n ~/ 1000000}M',
  >= 1000 => '${n ~/ 1000}K',
  _ => '$n',
};

String limitsText(FreeLimits? l) => l == null
    ? tr('Free-tier limits: see AI Studio')
    : tr('Free tier: RPM {0} · TPM {1} · RPD {2}{3}', [_count(l.rpm), _count(l.tpm), _count(l.rpd), l.approx ? tr(' (approx.)') : '']);

const _custom = '\u0000custom';

/// One pipeline step: what it does and the model's free quota on the left, the model menu on the right.
class ModelRow extends ConsumerWidget {
  const ModelRow({super.key, required this.slot, required this.label, required this.hint, required this.value, required this.onChanged});
  final ModelSlot slot;
  final String label;
  final String hint;
  final String value;
  final ValueChanged<String> onChanged;

  Future<void> _pick(BuildContext context, String v) async {
    if (v != _custom) return onChanged(v);
    final id = await promptText(context, title: tr('Custom model ID'), initial: value, hint: 'gemini-…');
    if (id != null && id.trim().isNotEmpty) onChanged(id.trim());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final options = modelOptions(slot, ref.watch(availableModelsProvider)?.value);
    final current = options.where((o) => o.id == value).firstOrNull ?? ModelOption(value, modelName(value), freeLimits(value));
    final info = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Flexible(child: Text(label, style: TStyle.bodyStrong(context))),
        if (current.recommended) ...[const SizedBox(width: 8), Tag(tr('Recommended'), tone: Tone.green)],
      ]),
      const SizedBox(height: 2),
      Text(hint, style: TStyle.caption(context)),
      const SizedBox(height: 4),
      Text(limitsText(current.limits), style: TStyle.mono(context, size: 11, color: c.text3)),
    ]);
    final menu = SelectionContainer.disabled(
      child: Material(
        color: c.glassStrong,
        shape: StadiumBorder(side: BorderSide(color: c.glassEdge)),
        clipBehavior: Clip.antiAlias,
        child: PopupMenuButton<String>(
          tooltip: '',
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 400),
          onSelected: (v) => _pick(context, v),
          itemBuilder: (_) => [
            for (final o in options) PopupMenuItem(value: o.id, child: _Option(o, selected: o.id == current.id)),
            const PopupMenuDivider(),
            PopupMenuItem(value: _custom, child: Text(tr('Custom model ID…'), style: TStyle.body(context))),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text(current.name, style: TextStyle(fontSize: 13, color: c.text1))),
              const SizedBox(width: 4),
              Icon(Icons.expand_more, size: 16, color: c.text3),
            ]),
          ),
        ),
    ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: LayoutBuilder(
        builder: (context, box) => context.isDesktop && box.maxWidth >= 560
            ? Row(children: [Expanded(child: info), const SizedBox(width: 16), Flexible(child: menu)])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [info, const SizedBox(height: 10), menu]),
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option(this.o, {required this.selected});
  final ModelOption o;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SizedBox(
        width: 340,
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(o.name, style: TStyle.bodyStrong(context))),
                if (o.recommended) ...[const SizedBox(width: 8), Tag(tr('Recommended'), tone: Tone.green)],
              ]),
              const SizedBox(height: 2),
              Text(o.id, style: TStyle.mono(context, size: 11, color: c.text2)),
              Text(limitsText(o.limits), style: TStyle.mono(context, size: 11, color: c.text3)),
            ]),
          ),
          if (selected) Icon(Icons.check, size: 16, color: c.brand),
        ]),
      ),
    );
  }
}
