import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../state/sync.dart';
import '../state/voice_authority.dart';
import '../sync/voice_transfer.dart';
import 'device_login_dialogs.dart';
import 'theme.dart';
import 'widgets.dart';

final voiceTransferProvider = Provider<VoiceTransfer>((ref) {
  final transfer = VoiceTransfer(ref.watch(sessionAuthProvider));
  ref.onDispose(transfer.close);
  return transfer;
});

Future<void> showVoiceAuthorization(BuildContext context, {required bool approve}) =>
    showAppDialog<void>(context, (_) => _VoiceAuthorization(approve: approve), dismissible: false);

class _VoiceAuthorization extends ConsumerStatefulWidget {
  const _VoiceAuthorization({required this.approve});
  final bool approve;

  @override
  ConsumerState<_VoiceAuthorization> createState() => _VoiceAuthorizationState();
}

class _VoiceAuthorizationState extends ConsumerState<_VoiceAuthorization> with DeviceCodeTicker {
  late final transfer = ref.read(voiceTransferProvider);
  VoiceTransferRequest? request;
  VoiceTransferCode? pending;
  String? awaitingInstall;
  bool busy = false;
  Widget? error;

  Widget _message(Object e) => DeviceErrorNote(e, fallback: tr('Unable to authorize this device. Try again.'));

  Future<void> _start() async {
    request?.cancel();
    setState(() {
      error = null;
      request = null;
      awaitingInstall = null;
      busy = true;
    });
    try {
      final next = await transfer.request();
      if (!mounted) return;
      request = next;
      startTicker();
    } catch (e) {
      error = _message(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Future<void> onPoll() async {
    final current = request;
    if (current == null || busy || error != null || !DateTime.now().isBefore(current.code.expires)) return;
    try {
      final grant = awaitingInstall ?? await transfer.receive(current);
      if (!mounted || current != request || grant == null) return;
      awaitingInstall = grant;
      setState(() => busy = true);
      await ref.read(voiceAuthorityProvider).acceptGrant(grant);
      if (!mounted) return;
      unawaited(ref.read(syncProvider.notifier).syncNow());
      toast(context, tr('Voiceprints unlocked on this device.'));
      Navigator.pop(context);
    } catch (e) {
      if (mounted && request == current) {
        setState(() {
          busy = false;
          error = _message(e);
        });
      }
    }
  }

  Future<void> _read(bool scan) async {
    final text = await readDeviceCode(
      context,
      scan: scan,
      prefix: voiceCodePrefix,
      title: tr('Paste authorization code'),
    );
    if (!mounted || text == null) return;
    try {
      pending = transfer.parse(text);
      error = null;
    } catch (e) {
      error = _message(e);
    }
    setState(() {});
  }

  Future<void> _approve() async {
    setState(() => busy = true);
    try {
      await transfer.approve(pending!, ref.read(voiceAuthorityProvider).exportGrant);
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
    awaitingInstall = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = request?.code;
    final approval = pending;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(tr('Authorize voiceprint sync'), style: TStyle.title(context)),
        scrollable: true,
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (approval != null) ...[
                Text(
                  tr('Check that both devices show these digits. Allow only a device you trust.'),
                  style: TStyle.body(context),
                ),
                const SizedBox(height: 12),
                DeviceConfirmDigits(approval.digits),
                const SizedBox(height: 12),
                Note(tr('{0} will be able to decrypt voiceprints and authorize other devices.', [approval.device])),
              ] else if (widget.approve) ...[
                Text(
                  tr(
                    'On the new device, sign in to this account and select People and voiceprints → Use another device.',
                  ),
                  style: TStyle.body(context),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (canScan) Btn(tr('Scan QR code'), icon: Icons.qr_code_scanner, onPressed: () => _read(true)),
                    Btn(tr('Paste authorization code'), icon: Icons.content_paste, onPressed: () => _read(false)),
                  ],
                ),
              ] else if (code == null)
                Text(voiceTransferConsent(), style: TStyle.body(context))
              else ...[
                Text(
                  tr(
                    'On a trusted device, open People and voiceprints → Authorize a device. Scan or paste this code and compare the digits.',
                  ),
                  style: TStyle.body(context),
                ),
                const SizedBox(height: 12),
                DeviceCodeTile(code: code.text, expires: code.expires, copyLabel: tr('Copy authorization code')),
                const SizedBox(height: 12),
                DeviceConfirmDigits(code.digits),
                const SizedBox(height: 8),
                if (!busy && error == null && DateTime.now().isBefore(code.expires))
                  Text(tr('Waiting for approval…'), textAlign: TextAlign.center, style: TStyle.caption(context)),
              ],
              if (busy) const LinearProgressIndicator(),
              if (error != null) ...[const SizedBox(height: 12), error!],
            ],
          ),
        ),
        actions: [
          Btn(tr('Close'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
          if (approval != null)
            Btn(tr('Allow'), kind: BtnKind.primary, busy: busy, onPressed: _approve)
          else if (!widget.approve) ...[
            if (error != null && code != null && DateTime.now().isBefore(code.expires))
              Btn(tr('Retry'), kind: BtnKind.primary, onPressed: () => setState(() => error = null)),
            if (code == null || error != null || !DateTime.now().isBefore(code.expires))
              Btn(
                code == null ? tr('Request voiceprint access') : tr('New code'),
                kind: BtnKind.primary,
                busy: busy,
                onPressed: _start,
              ),
          ],
        ],
      ),
    );
  }
}
