import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../state/share_authority.dart';
import '../sync/firebase_auth.dart';
import 'device_login_dialogs.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> showShareAuthorization(BuildContext context) =>
    showAppDialog<void>(context, (_) => const _ShareAuthorization(), dismissible: false);

class _ShareAuthorization extends ConsumerStatefulWidget {
  const _ShareAuthorization();

  @override
  ConsumerState<_ShareAuthorization> createState() => _ShareAuthorizationState();
}

class _ShareAuthorizationState extends ConsumerState<_ShareAuthorization> with DeviceCodeTicker {
  late final authority = ref.read(shareAuthorityProvider);
  ShareDeviceRequest? request;
  ShareDeviceCode? pending;
  bool authorized = false;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  String _message(Object e) => e is AuthException ? e.message : tr('Unable to authorize this device. Try again.');

  Future<void> _start() async {
    request?.cancel();
    setState(() {
      error = null;
      request = null;
      busy = true;
    });
    try {
      authorized = await authority.key() != null;
      if (!mounted || authorized) return;
      request = await authority.request();
      if (mounted && request != null) startTicker();
    } catch (e) {
      error = _message(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Future<void> onPoll() async {
    final current = request;
    if (current == null || busy || error != null || DateTime.now().isAfter(current.code.expires)) return;
    try {
      if (!await authority.receive(current) || !mounted) return;
      ref.invalidate(shareAuthorityProvider);
      toast(context, tr('This device can now manage shared links.'));
      Navigator.pop(context);
    } catch (e) {
      if (mounted && request == current) setState(() => error = _message(e));
    }
  }

  Future<void> _read(bool scan) async {
    final text = await readDeviceCode(context, scan: scan, prefix: shareCodePrefix, title: tr('Paste authorization code'));
    if (!mounted || text == null) return;
    try {
      pending = authority.parse(text);
      error = null;
    } catch (e) {
      error = _message(e);
    }
    setState(() {});
  }

  Future<void> _approve() async {
    setState(() => busy = true);
    try {
      await authority.approve(pending!);
      if (!mounted) return;
      toast(context, tr('Approval sent. Keep the other device open until it confirms.'));
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          pending = null;
          error = _message(e);
          busy = false;
        });
      }
    }
  }

  @override
  void dispose() {
    request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = request?.code;
    final approval = pending;
    return AlertDialog(
      title: Text(tr('Authorize link management'), style: TStyle.title(context)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (approval != null) ...[
              Text(tr('Check that both devices show these digits. Allow only a device you trust.'), style: TStyle.body(context)),
              const SizedBox(height: 12),
              DeviceConfirmDigits(approval.digits),
              const SizedBox(height: 12),
              Note(tr('This device will be able to update and revoke all current and future links for this account.')),
            ] else if (authorized) ...[
              Text(tr('This device can manage shared links. On the other device, sign in to this account and open Settings → Account and sync → Authorize link management.'),
                  style: TStyle.body(context)),
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (canScan) Btn(tr('Scan QR code'), icon: Icons.qr_code_scanner, onPressed: () => _read(true)),
                Btn(tr('Paste authorization code'), icon: Icons.content_paste, onPressed: () => _read(false)),
              ]),
            ] else if (busy)
              const Center(child: CircularProgressIndicator())
            else if (code != null) ...[
              Text(tr('On an authorized device, open Settings → Account and sync → Authorize link management. Scan or paste this code and compare the digits.'),
                  style: TStyle.body(context)),
              const SizedBox(height: 12),
              DeviceCodeTile(code: code.text, expires: code.expires, copyLabel: tr('Copy authorization code')),
              const SizedBox(height: 12),
              DeviceConfirmDigits(code.digits),
              const SizedBox(height: 8),
              if (DateTime.now().isAfter(code.expires))
                Center(child: Btn(tr('New code'), icon: Icons.refresh, onPressed: _start))
              else if (error == null)
                Text(tr('Waiting for approval…'), textAlign: TextAlign.center, style: TStyle.caption(context)),
            ] else if (error == null)
              Text(tr('Create the first share link to authorize that device. Then return here to approve another device.'),
                  style: TStyle.body(context)),
            if (error != null) ...[
              const SizedBox(height: 12),
              Note(error!, tone: Tone.red),
            ],
          ]),
        ),
      ),
      actions: [
        Btn(tr('Close'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
        if (approval != null)
          Btn(tr('Allow'), kind: BtnKind.primary, busy: busy, onPressed: _approve)
        else if (!authorized && error != null)
          Btn(tr('Retry'), kind: BtnKind.primary, onPressed: code == null ? _start : () => setState(() => error = null)),
      ],
    );
  }
}
