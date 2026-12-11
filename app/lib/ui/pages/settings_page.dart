import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/gemini_client.dart';
import '../../ai/translator.dart';
import '../../core/format.dart';
import '../../settings/settings.dart';
import '../../state/sync.dart';
import '../common.dart';
import '../theme.dart';
import '../widgets.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final s0 = ref.read(settingsProvider);
  late final key = TextEditingController(text: s0.geminiKey);
  late final live = TextEditingController(text: s0.liveModel);
  late final refine = TextEditingController(text: s0.refineModel);
  late final translate = TextEditingController(text: s0.translateModel);
  late final summary = TextEditingController(text: s0.summaryModel);
  late final fbKey = TextEditingController(text: s0.firebaseApiKey);
  late final fbProject = TextEditingController(text: s0.firebaseProjectId);
  final email = TextEditingController();
  final password = TextEditingController();
  bool showKey = false;
  bool checking = false;
  bool signingIn = false;
  String? keyStatus;

  SettingsNotifier get _n => ref.read(settingsProvider.notifier);

  Future<void> _saveModels() async {
    await _n.update((a) => a.copyWith(
      geminiKey: key.text.trim(),
      liveModel: live.text.trim().isEmpty ? Models.live : live.text.trim(),
      refineModel: refine.text.trim().isEmpty ? Models.refine : refine.text.trim(),
      translateModel: translate.text.trim().isEmpty ? Models.translate : translate.text.trim(),
      summaryModel: summary.text.trim().isEmpty ? Models.summary : summary.text.trim(),
    ));
  }

  Future<void> _checkKey() async {
    setState(() {
      checking = true;
      keyStatus = null;
    });
    await _saveModels();
    try {
      await GeminiClient(key.text.trim()).ping();
      keyStatus = 'ok';
    } catch (e) {
      keyStatus = '$e';
    }
    if (mounted) setState(() => checking = false);
  }

  Future<void> _signIn({required bool create}) async {
    setState(() => signingIn = true);
    try {
      await _n.update((a) => a.copyWith(firebaseApiKey: fbKey.text.trim(), firebaseProjectId: fbProject.text.trim()));
      await ref.read(syncProvider.notifier).signIn(email.text, password.text, create: create);
      password.clear();
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
    if (mounted) setState(() => signingIn = false);
  }

  Widget _section(String title, List<Widget> children, {String? kicker}) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: AppCard(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (kicker != null) ...[Kicker(kicker), const SizedBox(height: 6)],
        Text(title, style: TStyle.title(context)),
        const SizedBox(height: 16),
        ...children,
      ]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final sync = ref.watch(syncProvider);
    final c = context.c;

    Widget modelRow(String label, String hint, TextEditingController ctl) => FieldRow(
      label: label,
      hint: hint,
      child: TextField(controller: ctl, style: TStyle.mono(context, size: 13, color: c.text1), onSubmitted: (_) => _saveModels()),
    );

    return PageFrame(
      child: PageBody(maxWidth: 820, bottom: 120, children: [
        const PageHeader(kicker: 'SETTINGS', title: '设置'),
        _section('模型与 API Key', kicker: 'GEMINI', [
          FieldRow(
            label: 'Gemini API Key',
            hint: '只保存在这台设备的钥匙串里，不会同步。到 aistudio.google.com 的「Get API key」免费申请。',
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: key,
                  obscureText: !showKey,
                  decoration: InputDecoration(
                    hintText: 'AIza…',
                    suffixIcon: IconButton(
                      icon: Icon(showKey ? Icons.visibility_off : Icons.visibility, size: 18),
                      onPressed: () => setState(() => showKey = !showKey),
                    ),
                  ),
                  onSubmitted: (_) => _checkKey(),
                ),
              ),
              const SizedBox(width: 8),
              Btn('保存并验证', kind: BtnKind.primary, busy: checking, onPressed: _checkKey),
            ]),
          ),
          if (keyStatus == 'ok') const Tag('已验证', tone: Tone.green, icon: Icons.check),
          if (keyStatus != null && keyStatus != 'ok') Note('验证失败：$keyStatus', tone: Tone.red),
          const SizedBox(height: 12),
          const Note(
            'Gemini API 免费层不收费，但 Google 会用免费层的数据改进产品。敏感会议请在 Google AI Studio 开通付费层（付费层的数据不会被用于训练）。',
          ),
          const SizedBox(height: 20),
          Text('各环节使用的模型', style: TStyle.heading(context)),
          const SizedBox(height: 12),
          modelRow('实时转录', '自动识别语言，单次连接 10 分钟，App 会自动续接', live),
          modelRow('精修转录', '停止后处理整段音频：说话人和时间戳', refine),
          modelRow('实时翻译', '逐句翻译，带前几句做上下文', translate),
          modelRow('总结', '多段录音 + 项目记忆 + 模板', summary),
          Align(alignment: Alignment.centerRight, child: Btn('保存模型设置', onPressed: () async {
            await _saveModels();
            if (context.mounted) toast(context, '已保存');
          })),
        ]),
        _section('转录与音频', kicker: 'RECORDING', [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: s.autoRefine,
            onChanged: (v) => _n.update((a) => a.copyWith(autoRefine: v)),
            title: Text('保存后自动精修', style: TStyle.body(context)),
            subtitle: Text('用 Gemini Transcribe 补上说话人和时间戳', style: TStyle.caption(context)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: s.liveTranslate,
            onChanged: (v) => _n.update((a) => a.copyWith(liveTranslate: v)),
            title: Text('默认开启实时翻译', style: TStyle.body(context)),
          ),
          FieldRow(
            label: '翻译成',
            child: DropdownButtonFormField<String>(
              initialValue: languageNames.containsKey(s.translateTo) ? s.translateTo : 'en',
              items: [for (final e in languageNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => _n.update((a) => a.copyWith(translateTo: v)),
            ),
          ),
          FieldRow(
            label: '默认音频保留',
            hint: '每个项目可以单独设置。',
            child: DropdownButtonFormField<AudioPolicy>(
              initialValue: s.audioPolicy,
              items: [for (final e in audioPolicyLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => _n.update((a) => a.copyWith(audioPolicy: v)),
            ),
          ),
        ]),
        _section('账号与同步', kicker: 'FIREBASE', [
          Text(
            '多台设备之间同步项目、转录、总结和记忆。需要你自己的 Firebase 项目（免费的 Spark 方案即可）：'
            '在 Firebase 控制台新建项目，启用 Authentication 的「电子邮件/密码」，创建 Firestore 数据库，'
            '再把仓库里 firebase/firestore.rules 的规则粘贴进去。Web API Key 和项目 ID 在「项目设置 → 常规」里。',
            style: TStyle.caption(context),
          ),
          const SizedBox(height: 14),
          FieldRow(label: 'Web API Key', child: TextField(controller: fbKey, enabled: !sync.signedIn)),
          FieldRow(label: '项目 ID', child: TextField(controller: fbProject, enabled: !sync.signedIn, decoration: const InputDecoration(hintText: 'my-meetings-1234'))),
          if (sync.signedIn) ...[
            Row(children: [
              Icon(Icons.cloud_done_outlined, color: c.green, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '已登录 ${sync.email}${sync.lastSync == null ? '' : ' · 上次同步 ${ago(sync.lastSync!.millisecondsSinceEpoch)}'}',
                  style: TStyle.body(context),
                ),
              ),
              Btn('立即同步', busy: sync.syncing, onPressed: () => ref.read(syncProvider.notifier).syncNow()),
              const SizedBox(width: 8),
              Btn('退出', kind: BtnKind.ghost, onPressed: () => ref.read(syncProvider.notifier).signOut()),
            ]),
            if (sync.error != null) ...[const SizedBox(height: 10), Note(sync.error!, tone: Tone.red)],
          ] else ...[
            FieldRow(label: '邮箱', child: TextField(controller: email, keyboardType: TextInputType.emailAddress)),
            FieldRow(label: '密码', child: TextField(controller: password, obscureText: true)),
            Row(children: [
              Btn('登录', kind: BtnKind.primary, busy: signingIn, onPressed: () => _signIn(create: false)),
              const SizedBox(width: 8),
              Btn('注册新账号', onPressed: signingIn ? null : () => _signIn(create: true)),
            ]),
          ],
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: false,
            onChanged: null,
            title: Text('同步音频文件', style: TStyle.body(context)),
            subtitle: Text('需要 Firebase Blaze 按量付费方案，之后的版本支持', style: TStyle.caption(context)),
          ),
        ]),
        _section('外观', kicker: 'APPEARANCE', [
          Segmented<ThemeMode>(
            options: const [(ThemeMode.system, '跟随系统'), (ThemeMode.light, '浅色'), (ThemeMode.dark, '深色')],
            value: s.themeMode,
            onChanged: (v) => _n.update((a) => a.copyWith(themeMode: v)),
          ),
        ]),
        Text('MeetingSummary · MIT · github.com/DragonLYL0718/MeetingSummary', style: TStyle.caption(context), textAlign: TextAlign.center),
      ]),
    );
  }
}
