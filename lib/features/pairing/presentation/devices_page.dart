import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../profile/data/profile_store.dart';
import '../data/pair_invite.dart';
import '../data/paired_devices.dart';
import '../data/pairing_session.dart';
import '../data/statistics_service.dart';
import 'first_sync.dart';
import 'scan_invitation.dart';
import 'statistics_panel.dart';
import 'setup_widgets.dart';

class DevicesPage extends StatefulWidget {
  const DevicesPage({
    super.key,
    required this.devices,
    required this.russian,
    required this.sync,
    this.setup = false,
  });
  final PairedDevices devices;
  final StatisticsService sync;
  final bool russian, setup;

  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  String t(String ru, String en) => widget.russian ? ru : en;
  bool loaded = false;
  bool adding = false;
  PairingSession? session;
  PairInvite? invite;
  LocalProfile? candidate, paired;
  String? code, status;
  Completer<bool>? decision;
  Timer? timer;
  bool get busy => session != null;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    await widget.sync.refresh();
    if (mounted) setState(() => loaded = true);
  }

  @override
  void dispose() {
    session?.close();
    timer?.cancel();
    super.dispose();
  }

  Future<void> _start({String? text}) async {
    if (busy) return;
    final active = PairingSession(widget.devices);
    setState(() {
      session = active;
      paired = null;
      status = null;
    });
    Future<bool> confirm(LocalProfile peer, String check) {
      if (!mounted || session != active) return Future.value(false);
      final result = Completer<bool>();
      setState(() {
        candidate = peer;
        code = check;
        decision = result;
      });
      return result.future;
    }

    try {
      if (text != null) {
        final parsed = PairInvite.parse(text);
        paired = await active.join(parsed, confirm);
      } else {
        final addresses = await lanAddresses();
        if (!mounted || session != active) return;
        if (addresses.isEmpty) throw const SocketException('No local network');
        final address = addresses.length == 1
            ? addresses.first
            : await showDialog<InternetAddress>(
                context: context,
                builder: (ctx) => SimpleDialog(
                  title: Text(
                    t('Адрес в общей сети', 'Address on the shared network'),
                  ),
                  children: [
                    for (final ip in addresses)
                      SimpleDialogOption(
                        onPressed: () => Navigator.pop(ctx, ip),
                        child: Text(ip.address),
                      ),
                  ],
                ),
              );
        if (address == null || !mounted || session != active) return;
        paired = await active.host(address, (qr) {
          if (!mounted) return;
          setState(() => invite = qr);
          timer = Timer.periodic(const Duration(seconds: 1), (_) {
            if (mounted && candidate == null) setState(() {});
          });
        }, confirm);
      }
      adding = false;
      status = t(
        'Устройство подключено. Выберите, чем обмениваться на обоих устройствах.',
        'Device paired. Choose what to share on both devices.',
      );
    } on DeviceRevoked {
      status = t(
        'Доступ этой установки отозван. Для сопряжения нужен новый ключ устройства.',
        'This installation was revoked. Pairing requires a new device key.',
      );
    } on PairingDeclined {
      status = t(
        'Сопряжение отменено или соединение прервано.',
        'Pairing cancelled or connection lost.',
      );
    } on TimeoutException {
      status = t(
        'Время истекло. Создайте новый QR-код.',
        'Timed out. Create a new QR code.',
      );
    } on FormatException {
      status = t(
        'Приглашение просрочено или проверка устройства не пройдена. Создайте новый код.',
        'Invitation expired or device verification failed. Create a new code.',
      );
    } catch (_) {
      status = t(
        'Не удалось подключиться. Проверьте общую сеть Wi-Fi и доступ к локальной сети. Попробуйте другую сеть или резервную копию.',
        'Connection failed. Check shared Wi-Fi and local network access. Try another network or a backup.',
      );
    } finally {
      timer?.cancel();
      active.close();
      if (mounted) await widget.sync.refresh();
      if (mounted) {
        setState(() {
          session = null;
          invite = null;
          candidate = null;
          decision = null;
          code = null;
        });
      }
    }
  }

  Future<void> _paste() async {
    var value = '';
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('Вставьте приглашение', 'Paste invitation')),
        content: TextField(
          autocorrect: false,
          enableSuggestions: false,
          maxLength: 256,
          maxLines: 4,
          decoration: const InputDecoration(hintText: 'walone:pair:1:…'),
          onChanged: (v) => value = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value),
            child: Text(t('Подключиться', 'Connect')),
          ),
        ],
      ),
    );
    if (mounted && text != null) await _start(text: text);
  }

  Future<void> _scan() async {
    final text = await scanInvitation(context, t);
    if (mounted && text != null) await _start(text: text);
  }

  Future<void> _remove(LocalProfile peer, bool revoke) async {
    final label = revoke
        ? t('Отозвать доступ', 'Revoke access')
        : t('Забыть', 'Forget');
    final id = peer.deviceId.substring(0, 12);
    final message = revoke
        ? t(
            'Эта установка больше не сможет подключиться даже по новому QR-коду. Другие устройства вашего профиля получат запрет при синхронизации музыки или статистики. Уже полученные данные останутся на устройстве.',
            'This installation will be blocked even with a new QR code. Other devices on your profile will receive the block when syncing music or statistics. Existing data stays on the device.',
          )
        : t(
            'Привязка будет удалена только на этом устройстве.',
            'Only the local pairing will be removed.',
          );
    final remove = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(
          revoke
              ? t('Отозвать доступ?', 'Revoke access?')
              : t('Забыть устройство?', 'Forget device?'),
        ),
        content: Text('${peer.name} · $id…\n\n$message'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(label),
          ),
        ],
      ),
    );
    if (remove != true || !mounted) return;
    try {
      paired = null;
      if (widget.sync.busy) throw StateError('Sync busy');
      if (revoke) {
        await widget.devices.revoke(peer.deviceId);
        status = t(
          'Доступ отозван. Синхронизируйте остальные устройства этого профиля.',
          'Access revoked. Sync your other devices on this profile.',
        );
      } else {
        await widget.devices.forget(peer.deviceId);
        status = null;
      }
      await _refresh();
    } catch (_) {
      if (mounted) {
        setState(
          () => status = t(
            'Удалить привязку не удалось.',
            'Failed to remove pairing.',
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final peer = candidate;
    final qr = invite;
    final canScan = Platform.isIOS || Platform.isAndroid || Platform.isMacOS;
    final scanFirst = canScan && (widget.setup || !Platform.isMacOS);
    final hasDevices = !widget.setup && widget.sync.links.isNotEmpty;
    final scanLabel = t('Сканировать QR-код', 'Scan QR code');
    final showLabel = t('Показать QR-код', 'Show QR code');
    if (paired case final device? when widget.setup && !busy) {
      return FirstSync(
        sync: widget.sync,
        peer: device,
        russian: widget.russian,
      );
    }
    final title = widget.setup
        ? t('Подключение', 'Device setup')
        : t('Мои устройства', 'My devices');
    return Scaffold(
      appBar: AppBar(titleSpacing: widget.setup ? 8 : null, title: Text(title)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              key: ValueKey((peer != null, qr != null, busy)),
              padding: const EdgeInsets.all(20),
              children: [
                if (widget.setup || peer != null || qr != null)
                  SetupHeader(
                    step: peer == null ? 1 : 2,
                    icon: peer != null
                        ? Icons.verified_user_outlined
                        : qr == null
                        ? Icons.devices_rounded
                        : Icons.qr_code,
                    title: peer != null
                        ? t('2 из 3 · Сверьте код', '2 of 3 · Verify code')
                        : qr == null
                        ? t('1 из 3 · QR-код', '1 of 3 · QR code')
                        : t('1 из 3 · Ваш QR-код', '1 of 3 · Your QR code'),
                  ),
                if (!widget.setup && paired != null && status != null && !busy)
                  SetupHeader(
                    step: 3,
                    title: t('3 из 3 · Синхронизация', '3 of 3 · Sync'),
                    icon: Icons.sync_rounded,
                  ),
                if (status != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: widget.setup
                        ? SetupNote(
                            status!,
                            icon: Icons.error_outline,
                            error: true,
                          )
                        : Text(status!),
                  ),
                if (!busy && loaded && hasDevices)
                  ListenableBuilder(
                    listenable: widget.sync,
                    builder: (_, _) => OutlinedButton.icon(
                      icon: Icon(adding ? Icons.arrow_back : Icons.add),
                      label: Text(
                        adding
                            ? t('К моим устройствам', 'Back to my devices')
                            : t('Добавить устройство', 'Add device'),
                      ),
                      onPressed: !adding && widget.sync.busy
                          ? null
                          : () => setState(() {
                              adding = !adding;
                              status = null;
                            }),
                    ),
                  ),
                if (!busy && loaded && !widget.setup && !adding)
                  StatisticsPanel(
                    sync: widget.sync,
                    owner: widget.devices.owner,
                    russian: widget.russian,
                    remove: _remove,
                  ),
                if (!busy && loaded && (!hasDevices || adding)) ...[
                  if (widget.setup)
                    SetupPanel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t('Одна сеть Wi-Fi', 'Use the same Wi-Fi'),
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          SetupNote(
                            t(
                              'Подключите оба устройства к одной сети и откройте Walone.',
                              'Connect both devices to the same network and open Walone.',
                            ),
                            icon: Icons.wifi_rounded,
                          ),
                          const Divider(height: 32),
                          Text(
                            t('На компьютере', 'On your computer'),
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          SetupNote(
                            t(
                              'Откройте «Настройки» → «Мои устройства». При необходимости создайте профиль или нажмите «Добавить устройство».',
                              'Open Settings → My devices. Create a profile or select Add device if needed.',
                            ),
                            icon: Icons.devices_rounded,
                          ),
                          const SizedBox(height: 12),
                          SetupNote(
                            t(
                              'Нажмите «Показать QR-код» и отсканируйте его здесь.',
                              'Select Show QR code and scan it here.',
                            ),
                            icon: Icons.qr_code_rounded,
                          ),
                        ],
                      ),
                    )
                  else ...[
                    const SizedBox(height: 16),
                    SetupHeader(
                      title: t('Подключить устройство', 'Connect a device'),
                      icon: Icons.devices_rounded,
                    ),
                    SetupNote(
                      t(
                        'Откройте Walone на обоих устройствах в одной сети Wi-Fi.',
                        'Open Walone on both devices on the same Wi-Fi.',
                      ),
                      icon: Icons.wifi_rounded,
                    ),
                    const SizedBox(height: 12),
                    SetupNote(
                      scanFirst
                          ? t(
                              'На втором устройстве нажмите «Показать QR-код». Отсканируйте его здесь и сверьте шесть цифр.',
                              'Select Show QR code on the other device. Scan it here and compare all six digits.',
                            )
                          : t(
                              'Покажите QR-код здесь. На втором устройстве выберите «Сканировать QR-код» и сверьте шесть цифр.',
                              'Show a QR code here. Select Scan QR code on your other device and compare all six digits.',
                            ),
                      icon: Icons.qr_code_scanner,
                    ),
                    const SizedBox(height: 12),
                    SetupNote(
                      t(
                        'После подключения отдельно разрешите обмен музыкой или статистикой на обоих устройствах.',
                        'After pairing, enable music or statistics sharing on both devices.',
                      ),
                      icon: Icons.sync,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      "${t('Это устройство', 'This device')} · ${widget.devices.owner.deviceId.substring(0, 12)}…",
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    style: widget.setup ? setupButtonStyle(context) : null,
                    onPressed: scanFirst ? _scan : () => _start(),
                    icon: Icon(
                      scanFirst ? Icons.qr_code_scanner : Icons.qr_code,
                    ),
                    label: Text(scanFirst ? scanLabel : showLabel),
                  ),
                  if (canScan && widget.setup) const SizedBox(height: 10),
                  if (canScan)
                    OutlinedButton.icon(
                      style: widget.setup
                          ? setupButtonStyle(context).copyWith(
                              backgroundColor: WidgetStatePropertyAll(
                                colors.surface,
                              ),
                              foregroundColor: WidgetStatePropertyAll(
                                colors.primary,
                              ),
                            )
                          : null,
                      onPressed: scanFirst ? () => _start() : _scan,
                      icon: Icon(
                        scanFirst ? Icons.qr_code : Icons.qr_code_scanner,
                      ),
                      label: Text(scanFirst ? showLabel : scanLabel),
                    ),
                  TextButton(
                    style: widget.setup
                        ? TextButton.styleFrom(minimumSize: const Size(0, 48))
                        : null,
                    onPressed: _paste,
                    child: Text(t('Вставить приглашение', 'Paste invitation')),
                  ),
                  if (!widget.setup) const Divider(),
                  if (widget.setup && widget.sync.links.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      t('Мои устройства', 'My devices'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (widget.setup)
                    for (final link in widget.sync.links)
                      Card(
                        elevation: 0,
                        color: colors.surface,
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: Icon(Icons.sync, color: colors.primary),
                          trailing: const Icon(Icons.chevron_right),
                          title: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 10,
                            children: [
                              Text(
                                link.peer.name,
                                style: theme.textTheme.titleMedium,
                              ),
                              Text(
                                '${link.peer.deviceId.substring(0, 12)}…',
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                          subtitle: Text(
                            t('Продолжить синхронизацию', 'Continue sync'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                          onTap: () => setState(() => paired = link.peer),
                        ),
                      ),
                ] else if (peer != null) ...[
                  Text(
                    '${widget.devices.owner.name} ↔ ${peer.name}',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    '${peer.deviceId.substring(0, 12)}…',
                    textAlign: TextAlign.center,
                  ),
                  if (peer.id != widget.devices.owner.id)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: SetupNote(
                        t(
                          'Профили разные. Обмен музыкой и статистикой можно разрешить после сопряжения.',
                          'Different profiles. You can allow music and statistics sharing after pairing.',
                        ),
                        icon: Icons.info_outline,
                      ),
                    ),
                  const SizedBox(height: 16),
                  SetupPanel(
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          code!,
                          style: theme.textTheme.displayMedium?.copyWith(
                            letterSpacing: 6,
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    t(
                      'Подтвердите только если на обоих экранах совпадают все шесть цифр.',
                      'Confirm only if all six digits match on both screens.',
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (!decision!.isCompleted)
                    FilledButton(
                      style: setupButtonStyle(context),
                      onPressed: () => setState(() => decision!.complete(true)),
                      child: Text(t('Коды совпадают', 'Codes match')),
                    )
                  else
                    Text(
                      t(
                        'Ожидаем подтверждения на втором устройстве…',
                        'Waiting for confirmation on the other device…',
                      ),
                    ),
                ] else if (qr != null) ...[
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: RepaintBoundary(
                        child: QrImageView(
                          data: qr.text,
                          size: (MediaQuery.sizeOf(context).width - 48).clamp(
                            120,
                            280,
                          ),
                          padding: const EdgeInsets.all(20),
                          backgroundColor: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '${t('Осталось секунд', 'Seconds left')} ${((qr.expires - DateTime.now().millisecondsSinceEpoch) / 1000).ceil().clamp(0, 120)}',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SetupNote(
                    t(
                      'Сканируйте код со своего устройства. Не передавайте приглашение другим людям.',
                      'Scan with your own device. Keep this invitation private.',
                    ),
                    icon: Icons.lock_outline,
                  ),
                  ExpansionTile(
                    title: Text(t('Без камеры', 'Without a camera')),
                    children: [
                      Text(
                        t(
                          'Скопируйте текст и выберите «Вставить приглашение» на втором устройстве.',
                          'Copy the text and select Paste invitation on the other device.',
                        ),
                      ),
                      SelectableText(qr.text),
                    ],
                  ),
                ] else if (busy || !loaded && status == null)
                  const LinearProgressIndicator(),
                if (busy)
                  TextButton(
                    onPressed: () => session?.close(),
                    child: Text(t('Отмена', 'Cancel')),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
