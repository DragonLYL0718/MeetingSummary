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

/// A pipeline step with a primary model and an optional fallback.
class ModelRow extends ConsumerWidget {
  const ModelRow({
    super.key,
    required this.slot,
    required this.label,
    required this.hint,
    required this.value,
    required this.fallback,
    required this.onChanged,
    required this.onFallbackChanged,
  });
  final ModelSlot slot;
  final String label;
  final String hint;
  final String value;
  final String fallback;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onFallbackChanged;

  Future<void> _pick(BuildContext context, String id, {required bool isFallback}) async {
    if (id == _custom) {
      final input = await promptText(context, title: tr('Custom model ID'), initial: isFallback ? fallback : value, hint: 'gemini-…');
      if (!context.mounted || input == null || input.trim().isEmpty) return;
      id = input.trim();
      if (isFallback && id == value) {
        toast(context, tr('Choose a different model for the fallback.'));
        return;
      }
    }
    (isFallback ? onFallbackChanged : onChanged)(id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final options = modelOptions(slot, ref.watch(availableModelsProvider)?.value);
    ModelOption option(String id) => options.where((o) => o.id == id).firstOrNull ?? ModelOption(id, modelName(id), freeLimits(id));
    final current = option(value);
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
    Widget menu({required bool isFallback}) {
      final id = isFallback ? fallback : value;
      final role = isFallback ? tr('Fallback') : tr('Primary');
      return SelectionContainer.disabled(
        child: Material(
          color: c.glassStrong,
          shape: StadiumBorder(side: BorderSide(color: c.glassEdge)),
          clipBehavior: Clip.antiAlias,
          child: PopupMenuButton<String>(
            tooltip: '$label · $role',
            constraints: const BoxConstraints(minWidth: 280, maxWidth: 400),
            onSelected: (v) => _pick(context, v, isFallback: isFallback),
            itemBuilder: (_) => [
              if (isFallback)
                PopupMenuItem(value: '', child: Row(children: [
                  Expanded(child: Text(tr('No fallback'), style: TStyle.body(context))),
                  if (id.isEmpty) Icon(Icons.check, size: 16, color: c.brand),
                ])),
              for (final o in options)
                if (!isFallback || o.id != value)
                  PopupMenuItem(value: o.id, child: _Option(o, selected: o.id == id)),
              const PopupMenuDivider(),
              PopupMenuItem(value: _custom, child: Text(tr('Custom model ID…'), style: TStyle.body(context))),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Row(children: [
                ConstrainedBox(constraints: const BoxConstraints(maxWidth: 88), child: Text(role, style: TStyle.caption(context))),
                const SizedBox(width: 8),
                Expanded(child: Text(
                  id.isEmpty ? tr('Disabled') : option(id).name,
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 13, color: id.isEmpty ? c.text3 : c.text1),
                )),
                const SizedBox(width: 4),
                Icon(Icons.expand_more, size: 16, color: c.text3),
              ]),
            ),
          ),
        ),
      );
    }
    final menus = Column(children: [menu(isFallback: false), const SizedBox(height: 6), menu(isFallback: true)]);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: LayoutBuilder(
        builder: (context, box) => context.isDesktop && box.maxWidth >= 560
            ? Row(children: [Expanded(child: info), const SizedBox(width: 16), Expanded(child: menus)])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [info, const SizedBox(height: 10), menus]),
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
