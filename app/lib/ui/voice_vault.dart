part of 'voice_settings.dart';

String _unlockDuration() => kIsWeb
    ? tr('Voiceprints stay unlocked in this browser until you lock them or clear site data.')
    : tr('Voiceprints stay unlocked on this device until you lock them or reinstall the app.');

String _accessError(Object e) {
  if (e is AuthException) return e.message;
  if (e is StateError && L10n.sources.any((source) => tr(source) == e.message)) return e.message;
  return tr('Could not update voiceprint access. Check your connection and try again.');
}

class _VoiceSync extends ConsumerStatefulWidget {
  const _VoiceSync(this.library);
  final VoiceLibrary library;

  @override
  ConsumerState<_VoiceSync> createState() => _VoiceSyncState();
}

class _VoiceSyncState extends ConsumerState<_VoiceSync> {
  bool busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted && e is FirestoreRulesException) {
        await showFirestoreRules(context);
      } else if (mounted) {
        toast(context, _accessError(e));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _lock() async {
    if (widget.library.managed &&
        !await confirm(
          context,
          tr('Lock voiceprints on this device?'),
          tr(
            'Automatic unlock will stop here. Make sure you have another authorized device or a recovery method before locking.',
          ),
          ok: tr('Lock on this device'),
        )) {
      return;
    }
    if (!mounted) return;
    try {
      await ref.read(repoProvider).lockVoices();
    } catch (_) {
      if (mounted) toast(context, tr('Could not clear the saved unlock. Voiceprints may unlock again next time.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(syncProvider);
    final library = widget.library;
    final authorized = sync.signedIn && ref.watch(voiceAuthorityProvider).authorized;
    final canSetUp = !authorized && !library.managed && !library.hasLockedVault;
    final legacy = library.hasLockedLegacy || (!library.managed && library.hasLockedVault);

    Btn action(String label, IconData icon, Future<void> Function() fn, {BtnKind kind = BtnKind.secondary}) =>
        Btn(label, icon: icon, kind: kind, onPressed: busy ? null : () => _run(fn));

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Encrypted voiceprint sync'), style: TStyle.title(context)),
          const SizedBox(height: 8),
          Text(
            tr(
              'Names and project memberships sync with your account. Voiceprints stay on this device unless you enable encrypted sync. Audio is never synced.',
            ),
            style: TStyle.caption(context),
          ),
          const SizedBox(height: 12),
          if (!sync.signedIn)
            Text(
              tr('Sign in under Account and sync to share encrypted voiceprints across your devices.'),
              style: TStyle.body(context),
            )
          else ...[
            FirestoreRulesStatusRow(denied: sync.rulesDenied, warningsOnly: true),
            if (library.hasVault) ...[
              Text(
                library.unlocked
                    ? [
                        if (legacy) tr('Some voiceprints need another passphrase.'),
                        if (library.managed && !authorized)
                          tr('Authorize this device to access the remaining voiceprints.'),
                        library.remembered
                            ? _unlockDuration()
                            : tr(
                                'Unlocked for now. This device could not save the unlock. You may need to unlock again next time.',
                              ),
                        if (!library.managed || authorized) tr('New voiceprints sync with this account.'),
                      ].join(' ')
                    : tr('Locked. Only local samples are available until you unlock voiceprints.'),
                style: TStyle.bodyStrong(context),
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canSetUp)
                  action(
                    library.hasVault ? tr('Enable device authorization') : tr('Set up encrypted sync'),
                    Icons.lock_outline,
                    () => _showCode(context, _CodeAction.setup),
                    kind: BtnKind.primary,
                  ),
                if (legacy)
                  action(
                    library.unlocked ? tr('Unlock with another passphrase') : tr('Unlock voiceprints'),
                    Icons.lock_open_outlined,
                    () => _showCode(context, _CodeAction.legacy),
                  ),
                if (authorized) ...[
                  action(tr('Authorize a device'), Icons.qr_code, () => showVoiceAuthorization(context, approve: true)),
                  action(
                    tr('Devices and recovery'),
                    Icons.devices,
                    () => showAppDialog<void>(context, (_) => const _VoiceDevices(), dismissible: false),
                  ),
                  if (ref.read(voiceAuthorityProvider).needsLegacyImport)
                    action(tr('Sync access to older voiceprints'), Icons.sync, () async {
                      await ref.read(voiceAuthorityProvider).includeLegacy();
                      if (context.mounted) toast(context, tr('Authorized devices can now unlock older voiceprints.'));
                    }),
                ] else ...[
                  // Recovery must remain reachable even before the first pull or
                  // after an interrupted setup without a local vault header.
                  action(
                    tr('Use another device'),
                    Icons.qr_code,
                    () => showVoiceAuthorization(context, approve: false),
                    kind: canSetUp ? BtnKind.ghost : BtnKind.secondary,
                  ),
                  action(
                    tr('Recover voiceprints'),
                    Icons.key_outlined,
                    () => _showCode(context, _CodeAction.recover),
                    kind: canSetUp ? BtnKind.ghost : BtnKind.secondary,
                  ),
                ],
                if (library.unlocked) action(tr('Lock on this device'), Icons.lock_outline, _lock),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// On macOS, delete committed text without waiting for the input method's
// deleteBackward: callback. Let the IME edit its own marked text.
class _PassphraseBackspace extends SingleActivator {
  const _PassphraseBackspace(this.controller) : super(LogicalKeyboardKey.backspace);
  final TextEditingController controller;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      super.accepts(event, state) && controller.value.composing.isCollapsed;
}

enum _CodeAction { setup, legacy, recover, replace, rotate, biometrics }

Future<bool> _showCode(BuildContext context, _CodeAction action, {VoiceDevice? revoke}) async =>
    await showAppDialog<bool>(context, (_) => _VoiceCode(action, revoke), dismissible: false) ?? false;

class _VoiceCode extends ConsumerStatefulWidget {
  const _VoiceCode(this.action, this.revoke);
  final _CodeAction action;
  final VoiceDevice? revoke;

  @override
  ConsumerState<_VoiceCode> createState() => _VoiceCodeState();
}

class _VoiceCodeState extends ConsumerState<_VoiceCode> {
  final input = TextEditingController();
  late final authority = ref.read(voiceAuthorityProvider);
  late final String code = authority.newRecoveryCode();
  bool saved = false, copied = false, protect = false, busy = false;
  bool passkey = false;
  bool rulesDenied = false;
  String? biometrics;
  String? error;
  _CodeAction get action => widget.action;
  bool get generates => action == _CodeAction.setup || action == _CodeAction.rotate || action == _CodeAction.replace;
  bool get legacy => action == _CodeAction.legacy;

  @override
  void initState() {
    super.initState();
    if (!legacy) _options();
  }

  Future<void> _options() async {
    if (action == _CodeAction.recover) {
      final available = await voicePasskeyAvailable().catchError((_) => false);
      if (!mounted) return;
      setState(() => passkey = available);
      if (!await authority.biometricsSaved.catchError((_) => false)) return;
    }
    final name = await voiceBiometricName().catchError((_) => null);
    if (mounted) setState(() => biometrics = name);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: code));
      if (mounted) setState(() => copied = true);
    } catch (_) {
      if (mounted) setState(() => error = tr('Select the recovery code and copy it manually.'));
    }
  }

  Future<void> _submit({Future<void> Function()? alternate}) async {
    if (busy || (generates && !saved)) return;
    if (legacy && input.text.trim().length < 12) {
      setState(() => error = tr('Use at least 12 characters.'));
      return;
    }
    if (!generates && !legacy && alternate == null && input.text.trim().isEmpty) {
      setState(() => error = tr('Enter your recovery code.'));
      return;
    }
    setState(() {
      busy = true;
      error = null;
      rulesDenied = false;
    });
    String? warning;
    try {
      if (alternate != null) {
        await alternate();
      } else {
        switch (action) {
          case _CodeAction.setup:
            await ref.read(syncProvider.notifier).syncNow();
            if (!mounted) return;
            final sync = ref.read(syncProvider);
            if (sync.rulesDenied) throw FirestoreRulesException();
            if (sync.syncing || sync.error != null || sync.lastSync == null) {
              setState(() => error = tr('Finish account sync before setting up encrypted voiceprints.'));
              return;
            }
            await authority.setup(code);
          case _CodeAction.legacy:
            await ref.read(repoProvider).unlockVoices(input.text);
            if (mounted && authority.authorized && authority.needsLegacyImport) {
              try {
                await authority.includeLegacy();
              } catch (_) {
                warning = tr('Older voiceprints are unlocked here. Retry syncing access from People and voiceprints.');
              }
            }
          case _CodeAction.recover:
            await authority.recover(input.text.trim());
          case _CodeAction.replace:
            await authority.setRecoveryCode(code);
          case _CodeAction.rotate:
            await authority.rotate(code, revokeId: widget.revoke?.id);
          case _CodeAction.biometrics:
            await authority.saveBiometrics(input.text.trim());
        }
        if (mounted && generates && protect) {
          try {
            await authority.saveBiometrics(code);
          } catch (_) {
            // The main operation already committed. Never rotate twice on retry.
            warning = tr('Your recovery code is active. Biometric recovery could not be saved. Keep your code.');
          }
        }
      }
      if (!mounted) return;
      if (legacy || action == _CodeAction.setup || action == _CodeAction.recover) {
        unawaited(ref.read(syncProvider.notifier).syncNow());
      }
      if (warning != null) toast(context, warning);
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = _accessError(e);
          rulesDenied = e is FirestoreRulesException;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _field() {
    final field = TextField(
      controller: input,
      autofocus: legacy,
      obscureText: true,
      enabled: !busy,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: legacy ? tr('Voiceprint passphrase') : tr('Voiceprint recovery code'),
        helperText: legacy ? tr('Use at least 12 characters.') : null,
        helperMaxLines: 3,
      ),
    );
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return field;
    return Shortcuts(
      shortcuts: {_PassphraseBackspace(input): const DeleteCharacterIntent(forward: false)},
      child: field,
    );
  }

  String get _title => switch (action) {
    _CodeAction.setup => tr('Save your recovery code'),
    _CodeAction.legacy => tr('Unlock voiceprints'),
    _CodeAction.recover => tr('Recover voiceprints'),
    _CodeAction.replace => tr('Replace recovery code'),
    _CodeAction.rotate =>
      widget.revoke == null
          ? tr('Rotate voiceprint key')
          : tr('Revoke access for {0}?', [_deviceLabel(widget.revoke!)]),
    _CodeAction.biometrics => tr('Enable biometric recovery'),
  };

  String get _submitLabel => switch (action) {
    _CodeAction.setup => tr('Enable encrypted sync'),
    _CodeAction.legacy => tr('Unlock voiceprints'),
    _CodeAction.recover => tr('Use recovery code'),
    _CodeAction.replace => tr('Replace code'),
    _CodeAction.rotate => widget.revoke == null ? tr('Rotate key') : tr('Revoke and rotate'),
    _CodeAction.biometrics => tr('Enable recovery'),
  };

  @override
  Widget build(BuildContext context) {
    final unlock = action == _CodeAction.setup || action == _CodeAction.recover || legacy;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(_title, style: TStyle.title(context)),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (unlock) ...[
                Text(
                  tr('This will encrypt and sync all voiceprints on this device with {0}.', [
                    ref.watch(syncProvider).email ?? '',
                  ]),
                  style: TStyle.body(context),
                ),
                const SizedBox(height: 6),
                Text(_unlockDuration(), style: TStyle.caption(context)),
                if (action == _CodeAction.setup && ref.watch(voiceLibraryProvider).value?.hasLegacy == true)
                  Text(tr('Existing passphrases still unlock older voiceprints.'), style: TStyle.caption(context)),
              ],
              if (action == _CodeAction.biometrics)
                Text(
                  tr('Enter the current recovery code to protect a copy on this device with {0}.', [
                    biometrics ?? tr('biometrics'),
                  ]),
                  style: TStyle.body(context),
                ),
              if (generates) ...[
                if (action == _CodeAction.replace)
                  Note(tr('The previous recovery code and biometric copies of it will stop working.')),
                if (action == _CodeAction.rotate) ...[
                  if (widget.revoke != null) ...[
                    Text(
                      tr(
                        'This device will lose access to new voiceprints. Copies it already has cannot be erased remotely.',
                      ),
                      style: TStyle.body(context),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Note(
                    tr(
                      'Rotation re-encrypts available voiceprints. Your previous recovery code, biometric backups and voiceprint passkey will stop working.',
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  tr(
                    'Save this code in a password manager. Anyone with the code and access to your account can unlock your voiceprints.',
                  ),
                  style: TStyle.body(context),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: context.c.subtle, borderRadius: BorderRadius.circular(12)),
                  child: SelectableText(code, style: TStyle.mono(context, size: 16, color: context.c.text1)),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Btn(
                    copied ? tr('Copied') : tr('Copy recovery code'),
                    icon: Icons.copy,
                    dense: true,
                    onPressed: busy ? null : _copy,
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(tr('I saved this recovery code somewhere safe.'), style: TStyle.bodyStrong(context)),
                  value: saved,
                  onChanged: busy ? null : (v) => setState(() => saved = v == true),
                ),
                if (biometrics != null)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      tr('Keep a copy on this device protected by {0}', [biometrics!]),
                      style: TStyle.body(context),
                    ),
                    value: protect,
                    onChanged: busy ? null : (v) => setState(() => protect = v == true),
                  ),
              ] else ...[
                const SizedBox(height: 16),
                _field(),
                if (action == _CodeAction.recover && (passkey || biometrics != null)) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (passkey)
                        Btn(
                          tr('Use a passkey'),
                          onPressed: busy ? null : () => _submit(alternate: authority.recoverWithPasskey),
                        ),
                      if (biometrics != null)
                        Btn(
                          tr('Use {0}', [biometrics!]),
                          onPressed: busy ? null : () => _submit(alternate: authority.recoverWithBiometrics),
                        ),
                    ],
                  ),
                ],
              ],
              if (rulesDenied)
                const FirestoreRulesStatusRow(denied: true)
              else if (error != null) ...[
                const SizedBox(height: 8),
                Note(error!, tone: Tone.red),
              ],
            ],
          ),
        ),
        actions: [
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
          Btn(
            _submitLabel,
            kind: widget.revoke == null ? BtnKind.primary : BtnKind.record,
            busy: busy,
            onPressed: generates && !saved ? null : () => _submit(),
          ),
        ],
      ),
    );
  }
}

// Multiple phones may report the same model name. Keep a short identifier
// visible through the final revocation confirmation.
String _deviceLabel(VoiceDevice device) => '${device.name} · ${device.id.substring(0, device.id.length.clamp(0, 6))}';

class _VoiceDevices extends ConsumerStatefulWidget {
  const _VoiceDevices();

  @override
  ConsumerState<_VoiceDevices> createState() => _VoiceDevicesState();
}

class _VoiceDevicesState extends ConsumerState<_VoiceDevices> {
  late final authority = ref.read(voiceAuthorityProvider);
  List<VoiceDevice>? devices;
  bool busy = false, passkeyAvailable = false, biometricSaved = false, rulesDenied = false;
  String? biometrics, error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh([Future<void> Function()? action]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      rulesDenied = false;
    });
    try {
      if (action != null) await action();
      if (!mounted) return;
      final list = await authority.devices();
      if (!mounted) return;
      devices = list;
      passkeyAvailable = await voicePasskeyAvailable().catchError((_) => false);
      biometrics = await voiceBiometricName().catchError((_) => null);
      if (mounted) biometricSaved = await authority.biometricsSaved.catchError((_) => false);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = _accessError(e);
          rulesDenied = e is FirestoreRulesException;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _remove({required bool passkey}) async {
    final label = passkey ? tr('Remove passkey recovery') : tr('Remove biometric recovery');
    if (!await confirm(
          context,
          label,
          passkey
              ? tr('This passkey will stop unlocking voiceprints on all devices. Keep your recovery code.')
              : tr('This deletes the protected copy of your recovery code on this device.'),
          ok: tr('Remove'),
        ) ||
        !mounted) {
      return;
    }
    await _refresh(passkey ? authority.removePasskey : authority.removeBiometrics);
  }

  Future<void> _code(_CodeAction action, {VoiceDevice? revoke}) async {
    if (!await _showCode(context, action, revoke: revoke) || !mounted) return;
    await _refresh();
    if (mounted && action == _CodeAction.rotate) unawaited(ref.read(syncProvider.notifier).syncNow());
  }

  @override
  Widget build(BuildContext context) {
    final list = devices;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(tr('Devices and recovery'), style: TStyle.title(context)),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (busy) const LinearProgressIndicator(),
              if (error != null) ...[
                if (rulesDenied) const FirestoreRulesStatusRow(denied: true) else Note(error!, tone: Tone.red),
                const SizedBox(height: 8),
                Btn(tr('Retry'), onPressed: busy ? null : () => _refresh()),
              ],
              if (list != null) ...[
                Text(tr('Authorized devices'), style: TStyle.bodyStrong(context)),
                for (final device in list)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_deviceLabel(device), style: TStyle.body(context)),
                              Text(dateAndTime(fromMs(device.createdAt)), style: TStyle.caption(context)),
                              if (device.current) Tag(tr('This device'), tone: Tone.green),
                            ],
                          ),
                        ),
                        if (!device.current)
                          IconButton(
                            tooltip: tr('Revoke access for {0}', [_deviceLabel(device)]),
                            icon: Icon(Icons.remove_circle_outline, color: context.c.record),
                            onPressed: busy ? null : () => _code(_CodeAction.rotate, revoke: device),
                          ),
                      ],
                    ),
                  ),
                const Divider(height: 24),
                Text(tr('Recovery methods'), style: TStyle.bodyStrong(context)),
                const SizedBox(height: 6),
                Text(
                  tr('If you lose your code, save a new one before locking your last authorized device.'),
                  style: TStyle.caption(context),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Btn(tr('Replace recovery code'), onPressed: busy ? null : () => _code(_CodeAction.replace)),
                    if (authority.hasPasskey)
                      Btn(tr('Remove passkey recovery'), onPressed: busy ? null : () => _remove(passkey: true))
                    else if (passkeyAvailable)
                      Btn(tr('Add a passkey'), onPressed: busy ? null : () => _refresh(authority.addPasskey)),
                    if (biometricSaved)
                      Btn(tr('Remove biometric recovery'), onPressed: busy ? null : () => _remove(passkey: false))
                    else if (biometrics != null)
                      Btn(
                        tr('Enable {0} recovery', [biometrics!]),
                        onPressed: busy ? null : () => _code(_CodeAction.biometrics),
                      ),
                  ],
                ),
                const Divider(height: 24),
                Text(
                  tr('Re-encrypt voiceprints with a new key and keep all authorized devices.'),
                  style: TStyle.caption(context),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Btn(tr('Rotate voiceprint key'), onPressed: busy ? null : () => _code(_CodeAction.rotate)),
                ),
              ],
            ],
          ),
        ),
        actions: [Btn(tr('Close'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context))],
      ),
    );
  }
}
