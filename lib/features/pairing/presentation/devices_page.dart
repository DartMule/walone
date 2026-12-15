import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../profile/data/profile_store.dart';
import '../data/pair_invite.dart';
import '../data/paired_devices.dart';
import '../data/pairing_session.dart';
import '../data/statistics_service.dart';
import 'scan_invitation.dart';
import 'statistics_panel.dart';

class DevicesPage extends StatefulWidget {
  const DevicesPage({
    super.key,
    required this.devices,
    required this.russian,
    required this.sync,
  });
  final PairedDevices devices;
  final StatisticsService sync;
  final bool russian;

  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  String t(String ru, String en) => widget.russian ? ru : en;
  bool loaded = false;
  PairingSession? session;
  PairInvite? invite;
  LocalProfile? candidate;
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
        await active.join(parsed, confirm);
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
        await active.host(address, (qr) {
          if (!mounted) return;
          setState(() => invite = qr);
          timer = Timer.periodic(const Duration(seconds: 1), (_) {
            if (mounted && candidate == null) setState(() {});
          });
        }, confirm);
      }
      status = t(
        'Устройства сопряжены. Данные профилей сохранены раздельно.',
        'Devices paired. Profile data remains separate.',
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
      if (mounted) {
        setState(() {
          session = null;
          invite = null;
          candidate = null;
          decision = null;
          code = null;
        });
        await _refresh();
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
    final peer = candidate;
    final qr = invite;
    final title = t('Мои устройства', 'My devices');
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (status != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(status!),
                  ),
                if (!busy && loaded) ...[
                  Text(
                    t(
                      'Откройте Walone на обоих устройствах в одной сети Wi-Fi. Сопряжение не переносит музыку и статистику.',
                      'Open Walone on both devices on the same Wi-Fi. Pairing does not transfer music or statistics.',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    "${t('Это устройство', 'This device')} · ${widget.devices.owner.deviceId.substring(0, 12)}…",
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: () => _start(),
                    icon: const Icon(Icons.qr_code),
                    label: Text(t('Показать QR-код', 'Show QR code')),
                  ),
                  if (Platform.isIOS || Platform.isAndroid || Platform.isMacOS)
                    OutlinedButton.icon(
                      onPressed: _scan,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: Text(t('Сканировать QR-код', 'Scan QR code')),
                    ),
                  TextButton(
                    onPressed: _paste,
                    child: Text(t('Вставить приглашение', 'Paste invitation')),
                  ),
                  const Divider(),
                  StatisticsPanel(
                    sync: widget.sync,
                    owner: widget.devices.owner,
                    russian: widget.russian,
                    remove: _remove,
                  ),
                ] else if (peer != null) ...[
                  Text(
                    '${widget.devices.owner.name} ↔ ${peer.name}',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    '${peer.deviceId.substring(0, 12)}…',
                    textAlign: TextAlign.center,
                  ),
                  if (peer.id != widget.devices.owner.id)
                    Text(
                      t(
                        'Разные профили. Их данные останутся раздельными.',
                        'Different profiles. Their data will stay separate.',
                      ),
                    ),
                  const SizedBox(height: 16),
                  Text(
                    code!,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.displayMedium,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    t(
                      'Подтвердите только если на обоих экранах совпадают все шесть цифр.',
                      'Confirm only if all six digits match on both screens.',
                    ),
                  ),
                  if (!decision!.isCompleted)
                    FilledButton(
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
                    child: RepaintBoundary(
                      child: QrImageView(
                        data: qr.text,
                        size: 280,
                        padding: const EdgeInsets.all(20),
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  Text(
                    '${t('Осталось секунд', 'Seconds left')} ${((qr.expires - DateTime.now().millisecondsSinceEpoch) / 1000).ceil().clamp(0, 120)}',
                    textAlign: TextAlign.center,
                  ),
                  Text(
                    t(
                      'Сканируйте код со своего устройства. Не передавайте приглашение другим людям.',
                      'Scan with your own device. Keep this invitation private.',
                    ),
                  ),
                  ExpansionTile(
                    title: Text(t('Без камеры', 'Without a camera')),
                    children: [SelectableText(qr.text)],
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
