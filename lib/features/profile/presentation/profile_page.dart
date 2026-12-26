import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path/path.dart' as p;

import '../../music/presentation/music_trash.dart';
import '../../pairing/data/paired_devices.dart';
import '../../pairing/presentation/devices_page.dart';
import '../../pairing/presentation/setup_widgets.dart';
import '../data/backup_file.dart';
import '../data/profile_backups.dart';
import '../data/profile_store.dart';

typedef ProfileAccess = ({
  ProfileBackups backups,
  Future<void> Function() reload,
});

class ProfileButton extends StatelessWidget {
  const ProfileButton({super.key, required this.russian});
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final access = context.read<ProfileAccess?>();
    if (access == null) return const SizedBox.shrink();
    return IconButton(
      tooltip: russian ? 'Профиль и копии' : 'Profile and backups',
      icon: const Icon(Icons.account_circle_outlined),
      onPressed: () => openProfile(context, access, russian),
    );
  }
}

Future<void> openProfile(
  BuildContext context,
  ProfileAccess access,
  bool russian,
) async {
  final changed = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => _ProfilePage(backups: access.backups, russian: russian),
    ),
  );
  if (changed == true) await access.reload();
}

void openDeviceSetup(
  BuildContext context,
  ProfileBackups backups,
  bool russian, {
  bool manage = false,
}) {
  Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _ProfilePage(
        backups: backups,
        russian: russian,
        mode: manage ? _ProfileMode.devices : _ProfileMode.pairing,
      ),
    ),
  );
}

enum _ProfileMode { profile, devices, pairing }

class _ProfilePage extends StatefulWidget {
  const _ProfilePage({
    required this.backups,
    required this.russian,
    this.mode = _ProfileMode.profile,
  });
  final _ProfileMode mode;
  bool get setup => mode != _ProfileMode.profile;
  final ProfileBackups backups;
  final bool russian;
  @override
  State<_ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<_ProfilePage> {
  final name = TextEditingController();
  LocalProfile? profile;
  String? avatar;
  bool busy = false;
  bool previous = false;
  bool loaded = false;
  String? message;
  ProfileBackups get backups => widget.backups;
  String t(String ru, String en) => widget.russian ? ru : en;
  bool get mobile => Platform.isAndroid || Platform.isIOS;

  @override
  void initState() {
    super.initState();
    _run(() async {
      previous = await backups.canRevert;
      profile = await backups.profile.read();
      if (!mounted) return;
      name.text = profile?.name ?? '';
      avatar = profile?.avatar;
      loaded = true;
    });
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {String? error}) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await action();
    } catch (_) {
      message =
          error ??
          t(
            'Не удалось открыть профиль. Проверьте доступ к хранилищу ключей.',
            'Could not access the profile. Check secure storage.',
          );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _showKey() async {
    final key = encodeKey(await backups.profile.recoveryKey(profile!));
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(t('Ключ восстановления', 'Recovery key')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t(
                'Сохраните ключ отдельно от копии. Он открывает все копии этого профиля. Не отправляйте его другим людям.',
                'Save this key separately. It unlocks every backup of this profile. Keep it private.',
              ),
            ),
            const SizedBox(height: 16),
            SelectableText(
              key,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t('Закрыть', 'Close')),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (name.text.trim().isEmpty) {
      message = t('Введите имя', 'Enter a name');
      return;
    }
    final creating = profile == null;
    profile = creating
        ? await backups.profile.create(name.text, avatar: avatar)
        : await backups.profile.edit(name.text, avatar);
    message = t('Профиль сохранён', 'Profile saved');
    if (creating) await _showKey();
  }

  Future<void> _export() async {
    Future<bool> save(File file) async {
      try {
        await backups.export(file);
      } on MissingBackupAudio catch (error) {
        if (!mounted) return false;
        final count = error.ids.length;
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(
              t('В копии будет не вся музыка', 'Some audio is unavailable'),
            ),
            content: Text(
              t(
                'Нет файлов для треков: $count. Сохраним их названия и место в плейлистах. Для восстановления понадобится обновлённый Walone.',
                'Missing audio files: $count. Track names and playlist positions will be saved. Restore with an updated Walone.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t('Отмена', 'Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t('Продолжить', 'Continue')),
              ),
            ],
          ),
        );
        if (proceed != true || !mounted) return false;
        await backups.export(file, allowMissing: error.ids);
      }
      return true;
    }

    final fileName =
        'Walone-${DateTime.now().millisecondsSinceEpoch}.walonebackup';
    if (mobile) {
      final temp = await Directory.systemTemp.createTemp('walone-export-');
      try {
        final file = File(p.join(temp.path, fileName));
        if (!await save(file)) return;
        final result = await FlutterFileDialog.saveFile(
          params: SaveFileDialogParams(
            sourceFilePath: file.path,
            fileName: fileName,
          ),
        );
        if (result == null) return;
      } finally {
        await temp.delete(recursive: true);
      }
    } else {
      final location = await getSaveLocation(suggestedName: fileName);
      if (location == null) return;
      final file = File(location.path);
      if (await file.exists()) {
        message = t(
          'Выберите новое имя файла. Существующая копия сохранена.',
          'Choose a new filename. The existing backup is unchanged.',
        );
        return;
      }
      if (!await save(file)) return;
    }
    message = t(
      'Копия сохранена. Для восстановления нужен ключ.',
      'Backup saved. You will need the recovery key.',
    );
  }

  Future<void> _restore({bool revert = false}) async {
    if (backups.session.music.state.importing) {
      message = t(
        'Дождитесь окончания импорта',
        'Wait for the import to finish',
      );
      return;
    }
    String? path;
    if (!revert) {
      path = mobile
          ? await FlutterFileDialog.pickFile(
              params: const OpenFileDialogParams(
                allowedUtiTypes: ['public.data'],
              ),
            )
          : (await openFile())?.path;
      if (path == null) return;
    }
    if (!mounted) return;
    var key = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(
          revert
              ? t('Вернуть предыдущие данные?', 'Switch back?')
              : t('Восстановить копию?', 'Restore backup?'),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t(
                'Воспроизведение и таймеры остановятся. Приложение переключится на другой набор данных. Текущие файлы останутся на устройстве.',
                'Playback and timers will stop. The app will switch data sets. Your current files will remain on this device.',
              ),
            ),
            if (!revert)
              TextField(
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: t('Ключ восстановления', 'Recovery key'),
                ),
                onChanged: (v) => key = v,
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('Переключить', 'Switch')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (revert) {
      await backups.revert();
    } else {
      await backups.restore(File(path!), key);
    }
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.setup && profile != null && !busy) {
      return DevicesPage(
        devices: PairedDevices(backups.profile, profile!),
        sync: backups.session.sync,
        russian: widget.russian,
        setup: widget.mode == _ProfileMode.pairing,
      );
    }
    return _form(context);
  }

  Widget _form(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        titleSpacing: widget.setup ? 8 : null,
        title: Text(
          widget.setup
              ? t('Подключение', 'Device setup')
              : t('Профиль и копии', 'Profile and backups'),
        ),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(message!),
                  ),
                if (widget.setup && loaded)
                  SetupHeader(
                    title: t('Создайте профиль', 'Create your profile'),
                    icon: Icons.person_add_alt_1_rounded,
                  ),
                if (loaded) ...[
                  Text(
                    t(
                      'Личный профиль хранится на этом устройстве. Регистрация и интернет не нужны.',
                      'Your profile lives on this device. No account or internet required.',
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: name,
                    enabled: !busy,
                    maxLength: 80,
                    decoration: InputDecoration(labelText: t('Имя', 'Name')),
                  ),
                  if (widget.setup) ...[
                    Text(
                      t('Значок профиля', 'Profile icon'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                  ],
                  Wrap(
                    runSpacing: widget.setup ? 6 : 0,
                    spacing: 6,
                    children: [
                      for (final icon in LocalProfile.avatars)
                        ChoiceChip(
                          label: Text(icon),
                          showCheckmark: false,
                          selected: icon == avatar,
                          onSelected: busy
                              ? null
                              : (v) => setState(() => avatar = v ? icon : null),
                        ),
                    ],
                  ),
                  SizedBox(height: widget.setup ? 24 : 12),
                  FilledButton(
                    style: widget.setup ? setupButtonStyle(context) : null,
                    onPressed: busy ? null : () => _run(_save),
                    child: Text(
                      profile == null
                          ? t('Создать профиль', 'Create profile')
                          : t('Сохранить', 'Save'),
                    ),
                  ),
                ],
                if (!widget.setup && loaded)
                  ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: Text(t('Корзина медиатеки', 'Music trash')),
                    onTap: busy
                        ? null
                        : () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => MusicTrash(
                                music: backups.session.music,
                                russian: widget.russian,
                              ),
                            ),
                          ),
                  ),
                if (profile case final current? when !widget.setup) ...[
                  ListTile(
                    leading: const Icon(Icons.devices),
                    title: Text(t('Мои устройства', 'My devices')),
                    onTap: busy
                        ? null
                        : () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => DevicesPage(
                                sync: backups.session.sync,
                                devices: PairedDevices(
                                  backups.profile,
                                  current,
                                ),
                                russian: widget.russian,
                              ),
                            ),
                          ),
                  ),
                  ExpansionTile(
                    title: Text(t('Идентификаторы', 'Public IDs')),
                    children: [
                      for (final (label, id) in [
                        (t('Профиль', 'Profile'), current.id),
                        (t('Устройство', 'Device'), current.deviceId),
                      ])
                        ListTile(
                          title: Text(label),
                          subtitle: SelectableText(id),
                        ),
                    ],
                  ),
                  ListTile(
                    leading: const Icon(Icons.key),
                    title: Text(
                      t('Показать ключ восстановления', 'Show recovery key'),
                    ),
                    onTap: busy ? null : () => _run(_showKey),
                  ),
                  ListTile(
                    leading: const Icon(Icons.lock_outline),
                    title: Text(
                      t(
                        'Создать зашифрованную копию',
                        'Create encrypted backup',
                      ),
                    ),
                    subtitle: Text(
                      t(
                        'Профиль, треки, плейлисты, миксы и статистика',
                        'Profile, audio files, playlists, mixes and statistics',
                      ),
                    ),
                    onTap: busy
                        ? null
                        : () => _run(
                            _export,
                            error: t(
                              'Копия не создана. Проверьте наличие треков, доступ к ключу и свободное место.',
                              'Backup failed. Check audio files, key access and free space.',
                            ),
                          ),
                  ),
                ],
                if (!widget.setup) const Divider(),
                if (!widget.setup)
                  ListTile(
                    leading: const Icon(Icons.restore),
                    title: Text(
                      t('Восстановить из файла', 'Restore from file'),
                    ),
                    onTap: busy
                        ? null
                        : () => _run(
                            _restore,
                            error: t(
                              'Восстановление не удалось. Проверьте ключ, файл и свободное место.',
                              'Restore failed. Check the key, file and free space.',
                            ),
                          ),
                  ),
                if (!widget.setup && previous)
                  ListTile(
                    leading: const Icon(Icons.undo),
                    title: Text(
                      t('Вернуть предыдущие данные', 'Switch to previous data'),
                    ),
                    onTap: busy
                        ? null
                        : () => _run(() => _restore(revert: true)),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
