import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/sync.dart';
import '../sync/device_login.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';

bool get canScan =>
    kIsWeb || {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.macOS}.contains(defaultTargetPlatform);

/// Signed in: let another device sign in to this account.
Future<void> showAddDevice(BuildContext context) =>
    showAppDialog(context, (_) => const _AddDeviceDialog(), dismissible: false);

/// Successful sign-in replaces the whole navigation stack.
Future<void> showDeviceSignIn(BuildContext context) =>
    showAppDialog<void>(context, (_) => const _DeviceSignInDialog(), dismissible: false);

/// Scans with the camera where there is one, otherwise asks for the pasted code.
Future<String?> readDeviceCode(BuildContext context, {required bool scan, String prefix = 'MSLOGIN1.', String? title}) async {
  if (!scan) return promptText(context, title: title ?? tr('Paste the sign-in code'), hint: '$prefix…', lines: 3);
  var done = false;
  return showAppDialog<String>(
    context,
    (ctx) => AlertDialog(
      title: Text(tr('Scan the QR code'), style: TStyle.title(ctx)),
      content: SizedBox(
        width: 300,
        height: 300,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: MobileScanner(
            onDetect: (cap) {
              final v = cap.barcodes.map((b) => b.rawValue).whereType<String>().where((v) => v.contains(prefix));
              if (done || v.isEmpty) return;
              done = true;
              Navigator.pop(ctx, v.first);
            },
            errorBuilder: (c, e) => Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(tr('The camera is not available: {0}', [e.errorDetails?.message ?? e.errorCode.name]), textAlign: TextAlign.center, style: TStyle.caption(c)),
              ),
            ),
          ),
        ),
      ),
      actions: [Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx))],
    ),
  );
}

/// QR code on a white tile, with its countdown and a copy button.
class DeviceCodeTile extends StatelessWidget {
  const DeviceCodeTile({super.key, required this.code, required this.expires, this.copyLabel});
  final String code;
  final DateTime expires;
  final String? copyLabel;

  @override
  Widget build(BuildContext context) {
    final left = expires.difference(DateTime.now());
    final expired = left.isNegative;
    return Column(children: [
      Opacity(
        opacity: expired ? 0.2 : 1,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18), border: Border.all(color: context.c.border)),
          child: QrImageView(data: code, size: 196, padding: EdgeInsets.zero, backgroundColor: Colors.white),
        ),
      ),
      const SizedBox(height: 10),
      Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, children: [
        Text(
          expired ? tr('Expired') : tr('Expires in {0}', ['${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}']),
          style: TStyle.mono(context, color: expired ? context.c.record : context.c.text2),
        ),
        Btn(copyLabel ?? tr('Copy code'), icon: Icons.copy_rounded, dense: true, kind: BtnKind.ghost, onPressed: expired
            ? null
            : () async {
                await Clipboard.setData(ClipboardData(text: code));
                if (context.mounted) toast(context, tr('Copied'));
              }),
      ]),
    ]);
  }
}

class _OrDivider extends StatelessWidget {
  const _OrDivider();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Row(children: [
      Expanded(child: Divider(color: context.c.border)),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text(tr('or'), style: TStyle.caption(context))),
      Expanded(child: Divider(color: context.c.border)),
    ]),
  );
}

/// Big confirmation digits shown on both devices.
class DeviceConfirmDigits extends StatelessWidget {
  const DeviceConfirmDigits(this.code, {super.key});
  final String code;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 14),
    decoration: BoxDecoration(color: context.c.subtle, borderRadius: BorderRadius.circular(14)),
    alignment: Alignment.center,
    child: Text(code, style: TStyle.mono(context, size: 30, color: context.c.text1).copyWith(fontWeight: FontWeight.w600, letterSpacing: 4)),
  );
}

/// Ticks every second so countdowns move; polls on every other tick.
mixin DeviceCodeTicker<T extends StatefulWidget> on State<T> {
  Timer? _tick;
  bool _polling = false;
  int _n = 0;

  Future<void> onPoll();

  void startTicker() => _tick ??= Timer.periodic(const Duration(seconds: 1), (_) async {
    if (!mounted) return;
    setState(() {});
    if (++_n % 2 != 0 || _polling) return;
    _polling = true;
    try {
      await onPoll();
    } finally {
      _polling = false;
    }
  });

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }
}

class _AddDeviceDialog extends ConsumerStatefulWidget {
  const _AddDeviceDialog();

  @override
  ConsumerState<_AddDeviceDialog> createState() => _AddDeviceDialogState();
}

class _AddDeviceDialogState extends ConsumerState<_AddDeviceDialog> with DeviceCodeTicker {
  LoginOffer? offer;
  String? error;
  bool sendKey = true;
  bool busy = false;

  /// The device waiting for approval: its name, its confirmation digits (scanned codes have none) and how to approve it.
  ({String device, String? confirm, Future<void> Function(LoginGrant) approve})? pending;

  @override
  void initState() {
    super.initState();
    _newOffer();
    startTicker();
  }

  Future<void> _newOffer() async {
    setState(() => error = null);
    final auth = ref.read(syncProvider.notifier).auth;
    if (auth == null) return;
    try {
      offer = await LoginOffer.start(auth, ref.read(settingsProvider).firebaseProjectId.trim());
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() {});
  }

  @override
  Future<void> onPoll() async {
    final o = offer;
    if (o == null || pending != null || DateTime.now().isAfter(o.expires)) return;
    final c = await o.claim().catchError((_) => null);
    if (c == null || !mounted) return;
    setState(() => pending = (device: c.device, confirm: c.confirm, approve: (g) => o.approve(c.pub, g)));
  }

  Future<void> _scan(bool camera) async {
    final text = await readDeviceCode(context, scan: camera);
    if (text == null || text.trim().isEmpty || !mounted) return;
    try {
      final code = LoginCode.parse(text);
      if (code.offer) throw Exception(tr('This code is from a signed-in device. Scan it on the device that wants to sign in.'));
      if (code.projectId != ref.read(settingsProvider).firebaseProjectId.trim()) {
        throw Exception(tr('That device uses a different Firebase project.'));
      }
      final auth = ref.read(syncProvider.notifier).auth!;
      setState(() => pending = (device: code.device ?? '', confirm: null, approve: (g) => approveRequest(auth, code, g)));
    } catch (e) {
      setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _approve() async {
    final p = pending!;
    final auth = ref.read(syncProvider.notifier).auth;
    if (auth == null) return;
    setState(() => busy = true);
    try {
      await auth.idToken(); // refreshes the session before handing it over
      final key = ref.read(settingsProvider).geminiKey.trim();
      await p.approve(LoginGrant(user: auth.user!, geminiKey: sendKey ? key : null));
      if (!mounted) return;
      toast(context, tr('{0} can now sign in', [p.device]));
      Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() { busy = false; error = '$e'; });
    }
  }

  Future<void> _close() async {
    unawaited(offer?.decline());
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = pending;
    final o = offer;
    final hasKey = ref.watch(settingsProvider).hasGemini;
    return AlertDialog(
      title: Text(p == null ? tr('Add a device') : tr('Let {0} sign in?', [p.device]), style: TStyle.title(context)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (p == null) ...[
              Text(tr('On the new device open Settings → Account and sync → Sign in with QR code, and scan this code.'), style: TStyle.body(context)),
              const SizedBox(height: 16),
              if (o == null && error == null) const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator())),
              if (o != null) DeviceCodeTile(code: o.code.encode(), expires: o.expires),
              if (o != null && DateTime.now().isAfter(o.expires))
                Center(child: Padding(padding: const EdgeInsets.only(top: 8), child: Btn(tr('New code'), icon: Icons.refresh, onPressed: _newOffer))),
              const _OrDivider(),
              Text(tr('Or scan the code shown on the new device:'), style: TStyle.caption(context)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (canScan) Btn(tr('Scan QR code'), icon: Icons.qr_code_scanner, onPressed: () => _scan(true)),
                Btn(tr('Paste code'), icon: Icons.content_paste, onPressed: () => _scan(false)),
              ]),
            ] else ...[
              Text(
                p.confirm == null
                    ? tr('It will be signed in to this account and start syncing.')
                    : tr('Check that the new device shows the same digits, then allow it.'),
                style: TStyle.body(context),
              ),
              if (p.confirm != null) ...[const SizedBox(height: 14), DeviceConfirmDigits(p.confirm!)],
              if (hasKey) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: sendKey,
                  onChanged: (v) => setState(() => sendKey = v ?? false),
                  title: Text(tr('Also send the Gemini API key'), style: TStyle.body(context)),
                ),
              ],
            ],
            if (error != null) ...[const SizedBox(height: 12), Note(error!, tone: Tone.red)],
          ]),
        ),
      ),
      actions: p == null
          ? [Btn(tr('Close'), kind: BtnKind.ghost, onPressed: _close)]
          : [
              Btn(tr('Decline'), kind: BtnKind.ghost, onPressed: busy ? null : _close),
              Btn(tr('Allow'), kind: BtnKind.primary, busy: busy, onPressed: _approve),
            ],
    );
  }
}

class _DeviceSignInDialog extends ConsumerStatefulWidget {
  const _DeviceSignInDialog();

  @override
  ConsumerState<_DeviceSignInDialog> createState() => _DeviceSignInDialogState();
}

class _DeviceSignInDialogState extends ConsumerState<_DeviceSignInDialog> with DeviceCodeTicker {
  /// This device's own code, shown when its Firebase settings are filled in.
  LoginRequest? own;

  /// A claim on another device's code, waiting for approval there.
  LoginRequest? claimed;
  String? error;
  bool finishing = false;

  @override
  void initState() {
    super.initState();
    _newRequest();
    startTicker();
  }

  Future<void> _newRequest() async {
    final s = ref.read(settingsProvider);
    if (!s.hasFirebase) return;
    setState(() => error = null);
    try {
      own = await LoginRequest.start(s.firebaseApiKey.trim(), s.firebaseProjectId.trim());
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() {});
  }

  @override
  Future<void> onPoll() async {
    final r = claimed ?? own;
    if (r == null || finishing || DateTime.now().isAfter(r.expires)) return;
    try {
      final g = await r.poll();
      if (g != null && mounted && !finishing) await _finish(r, g);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = '$e';
        if (claimed != null) claimed = null;
      });
    }
  }

  Future<void> _finish(LoginRequest r, LoginGrant g) async {
    setState(() => finishing = true);
    try {
      await ref.read(settingsProvider.notifier).update((a) => a.copyWith(
        firebaseApiKey: r.apiKey,
        firebaseProjectId: r.projectId,
      ));
      if (!mounted) return;
      final auth = await ref.read(syncProvider.notifier).adopt(g.user, receivedKey: g.geminiKey);
      if (auth == null) {
        if (mounted) setState(() => finishing = false);
        return;
      }
      await r.finish(auth);
    } catch (e) {
      if (mounted) setState(() { finishing = false; error = '$e'; });
    }
  }

  Future<void> _scan(bool camera) async {
    final text = await readDeviceCode(context, scan: camera);
    if (text == null || text.trim().isEmpty || !mounted) return;
    setState(() => error = null);
    try {
      final code = LoginCode.parse(text);
      if (!code.offer) throw Exception(tr('This code is from a device that is not signed in. Scan it on a signed-in device.'));
      final r = await LoginRequest.claim(code);
      if (mounted) setState(() => claimed = r);
    } catch (e) {
      if (mounted) setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = claimed;
    final o = own;
    return AlertDialog(
      title: Text(tr('Sign in with QR code'), style: TStyle.title(context)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (c != null) ...[
              Text(tr('On the signed-in device, check that it shows these digits and tap Allow.'), style: TStyle.body(context)),
              const SizedBox(height: 14),
              DeviceConfirmDigits(c.confirm),
              const SizedBox(height: 14),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Text(finishing ? tr('Signing in…') : tr('Waiting for approval…'), style: TStyle.caption(context)),
              ]),
            ] else ...[
              Text(
                tr('On a signed-in device open Settings → Account and sync → Add a device, then scan the code it shows.'),
                style: TStyle.body(context),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (canScan) Btn(tr('Scan QR code'), icon: Icons.qr_code_scanner, kind: BtnKind.primary, onPressed: () => _scan(true)),
                Btn(tr('Paste code'), icon: Icons.content_paste, onPressed: () => _scan(false)),
              ]),
              if (o != null) ...[
                const _OrDivider(),
                Text(tr('Or let the signed-in device scan this code (Add a device → Scan QR code):'), style: TStyle.caption(context)),
                const SizedBox(height: 12),
                DeviceCodeTile(code: o.code!.encode(), expires: o.expires),
                if (DateTime.now().isAfter(o.expires))
                  Center(child: Padding(padding: const EdgeInsets.only(top: 8), child: Btn(tr('New code'), icon: Icons.refresh, onPressed: _newRequest))),
                if (finishing) ...[const SizedBox(height: 10), Text(tr('Signing in…'), style: TStyle.caption(context), textAlign: TextAlign.center)],
              ],
            ],
            if (error != null) ...[const SizedBox(height: 12), Note(error!, tone: Tone.red)],
          ]),
        ),
      ),
      actions: [Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: finishing ? null : () => Navigator.pop(context))],
    );
  }
}
