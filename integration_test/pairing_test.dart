import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:walone/features/shared_playlists/shared_playlist.dart';
import 'package:walone/features/shared_playlists/shared_page.dart';
import 'package:walone/features/shared_playlists/shared_store.dart';
import 'package:walone/features/shared_playlists/shared_session.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/playlist_offer.dart';
import 'package:walone/features/music/presentation/playlist_exchange.dart';
import 'package:walone/features/pairing/data/playlist_transfer.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/core/storage.dart';
import 'package:walone/features/atmosphere/data/atmosphere_audio.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_cubit.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';
import 'package:walone/features/timer/presentation/timer_cubit.dart';
import 'package:walone/features/pairing/data/remote_player.dart';
import 'package:walone/features/pairing/data/auto_sync.dart';
import 'package:walone/features/pairing/data/statistics_service.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/domain/activity.dart';
import 'package:walone/features/statistics/presentation/statistics_cubit.dart';
import 'package:flutter/rendering.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:zxing2/qrcode.dart' as zxing;
import 'package:walone/features/pairing/presentation/devices_page.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:walone/features/pairing/data/pair_invite.dart';
import 'package:walone/features/pairing/data/paired_devices.dart';
import 'package:walone/features/pairing/data/pairing_session.dart';
import 'package:walone/features/profile/data/profile_store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Сопряжение по TLS с ключами из системного хранилища', (
    tester,
  ) async {
    Future<PairedDevices> device(String name, {List<int>? recovery}) async {
      final directory = await Directory.systemTemp.createTemp('walone-local-');
      addTearDown(() => directory.delete(recursive: true));
      final store = ProfileStore(directory);
      final profile = await store.create(name, recovery: recovery);
      addTearDown(() => store.discardKeys(profile));
      return PairedDevices(store, profile);
    }

    final first = await device('A');
    final second = await device(
      'B',
      recovery: await first.store.recoveryKey(first.owner),
    );
    if ((await lanAddresses()).isNotEmpty) {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      addTearDown(() {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
      });
      Future<StatisticsService> start(PairedDevices device, int start) async {
        final db = StatisticsDatabase.open(
          File('${device.store.directory.path}/statistics.sqlite'),
        );
        final stats = StatisticsCubit(db, syncKeys: null);
        addTearDown(stats.close);
        await stats.initialize();
        final samples = ActivityAccumulator()
          ..record(
            DateTime(2025, 1, 1, 12, start),
            DateTime(2025, 1, 1, 13, start),
            const PlaybackActivity(playlistId: 'p'),
            1,
          );
        await db.record(samples.days, await db.preferences(), {
          ('music', 'p'): 'Playlist',
        });
        final music = MusicCubit(
          MusicRepository(Directory('${device.store.directory.path}/Music')),
        );
        addTearDown(music.close);
        await music.initialize();
        final sound = start == 0 ? 'birds-0' : 'birds-1';
        final bytes = await rootBundle.load('assets/atmosphere/$sound.wav');
        final source = await File('${device.store.directory.path}/$sound.wav')
            .writeAsBytes(Uint8List.sublistView(bytes));
        final track = await music.repository.prepareFile(source.path);
        await music.accept([track], newPlaylistName: sound);
        RemotePlayer? player;
        if (start == 0) {
          final atmosphere = AtmosphereCubit(
            store: JsonStore(File('${device.store.directory.path}/mix.json')),
            audio: AtmosphereAudio(),
            music: music,
            lifecycle: const Stream.empty(),
          );
          addTearDown(atmosphere.close);
          await atmosphere.initialize();
          final timer = TimerCubit();
          final sleep = SleepTimerCubit(music, atmosphere);
          addTearDown(timer.close);
          addTearDown(sleep.close);
          player = RemotePlayer(music, atmosphere, timer, sleep);
        }
        final sync = StatisticsService(
          device.store,
          stats,
          music: music,
          player: player,
        );
        addTearDown(sync.close);
        await sync.refresh();
        return sync;
      }

      final receiver = await start(first, 0);
      await tester.pumpWidget(
        MaterialApp(
          home: DevicesPage(devices: first, russian: true, sync: receiver),
        ),
      );
      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsOneWidget);
      }

      await waitFor(find.text('Показать QR-код'));
      await tester.tap(find.text('Показать QR-код'));
      await tester.pump(const Duration(milliseconds: 500));
      if (find.byType(SimpleDialogOption).evaluate().isNotEmpty) {
        await tester.tap(find.byType(SimpleDialogOption).first);
      }
      await waitFor(find.byType(QrImageView));
      await tester.pump(const Duration(milliseconds: 400));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find
            .ancestor(
              of: find.byType(QrImageView),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final source = zxing.RGBLuminanceSource(
        image.width,
        image.height,
        bytes!.buffer.asInt32List(),
      );
      image.dispose();
      final bitmap = zxing.BinaryBitmap(zxing.GlobalHistogramBinarizer(source));
      final invite = PairInvite.parse(zxing.QRCodeReader().decode(bitmap).text);
      final joining = PairingSession(second);
      addTearDown(joining.close);
      final check = Completer<String>();
      final connected = joining.join(invite, (peer, code) async {
        check.complete(code);
        return true;
      });
      final digits = await check.future.timeout(const Duration(seconds: 10));
      await waitFor(find.text(digits));
      expect(await first.list(), isEmpty);
      expect(await second.list(), isEmpty);
      await tester.tap(find.text('Коды совпадают'));
      await connected;
      await waitFor(find.byTooltip('Управление доступом'));
      expect((await first.list()).single.deviceId, second.owner.deviceId);
      expect((await second.list()).single.deviceId, first.owner.deviceId);
      debugPrint('Walone: QR decoded from screen, private IPv4 TLS passed');
      await tester.ensureVisible(find.text('Обмен статистикой'));
      await tester.tap(find.text('Обмен статистикой'));
      await waitFor(find.text('Разрешить'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Разрешить'));
      await waitFor(find.text('Синхронизировать статистику'));
      expect(receiver.addresses, isNotEmpty);
      final sender = await start(second, 30);
      await sender.permit(
        first.owner.deviceId,
        true,
        address: '192.168.254.254',
      );
      for (var i = 0; i < 100 && !sender.automatic(sender.links.single); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(sender.discovered(sender.links.single), isIn(receiver.addresses));
      debugPrint('Walone: signed Bonjour discovery replaced stale IPv4');
      sender.overrideAddress(first.owner.deviceId, '192.168.254.254');
      expect(sender.endpoint(sender.links.single), '192.168.254.254');
      sender.overrideAddress(first.owner.deviceId, '');
      expect(sender.endpoint(sender.links.single), isIn(receiver.addresses));
      await tester.pumpWidget(
        MaterialApp(
          home: DevicesPage(
            key: const ValueKey('sender'),
            devices: second,
            russian: true,
            sync: sender,
          ),
        ),
      );
      await waitFor(find.text('Синхронизировать статистику'));
      Future<void> runSync(String label) async {
        final button = find.text('Синхронизировать статистику');
        await tester.ensureVisible(button);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(button);
        await tester.pump();
        await waitFor(find.text(label));
      }

      await runSync('Статистика обновлена');
      for (final service in [sender, receiver]) {
        expect(service.recordsSent, greaterThan(0));
        final day = (await service.statistics.database.days()).single;
        expect(day.listeningMs, 90 * 60000);
        expect(day.keyPresses, 2);
      }
      final last = sender.links.single.lastSyncMs!;
      final settings = find.text('Автосинхронизация');
      await tester.ensureVisible(settings);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(settings);
      await waitFor(find.text('Сохранить'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.widgetWithText(SwitchListTile, 'Статистика'));
      await tester.pump(const Duration(milliseconds: 300));
      const wifi = MethodChannel('dev.soyjanks.walone/wifi');
      final mock =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      mock.setMockMethodCallHandler(wifi, (_) async => 'Home');
      addTearDown(() => mock.setMockMethodCallHandler(wifi, null));
      await tester.tap(find.text('Только выбранные сети Wi-Fi'));
      await tester.pump(const Duration(milliseconds: 400));
      final addWifi = find.text('Добавить текущую сеть');
      await tester.ensureVisible(addWifi);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(addWifi);
      await waitFor(find.text('Home'));
      await tester.tap(find.text('Сохранить'));
      await receiver.setAuto(
        receiver.links.single,
        const AutoSync(statistics: true),
      );
      for (var i = 0; i < 150 && sender.links.single.lastSyncMs == last; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(sender.links.single.lastSyncMs, greaterThan(last));
      expect(sender.links.single.auto.networks, ['Home']);
      expect(sender.state, ExchangeState.unchanged);
      await sender.setAuto(sender.links.single, const AutoSync());
      await receiver.setAuto(receiver.links.single, const AutoSync());
      debugPrint(
        'Walone: automatic statistics sync after signed discovery passed',
      );
      final lost = await device('Lost');
      await first.remember(lost.owner);
      await second.remember(lost.owner);
      await sender.refresh();
      await waitFor(find.text('Lost'));
      final menu = find.descendant(
        of: find.widgetWithText(ListTile, 'Lost'),
        matching: find.byTooltip('Управление доступом'),
      );
      await tester.ensureVisible(menu);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(menu);
      await waitFor(find.text('Отозвать доступ'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Отозвать доступ'));
      await waitFor(find.text('Отозвать доступ?'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.widgetWithText(FilledButton, 'Отозвать доступ'));
      await tester.pump(const Duration(milliseconds: 400));
      // Подтверждение находится в начале списка, выше карточек устройств.
      tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .jumpTo(0);
      await waitFor(find.textContaining('Доступ отозван.'));
      expect(await first.revocations(), isEmpty);
      await runSync('История уже совпадает');
      expect(find.text('Записи · ↑ 0   ↓ 0'), findsOneWidget);
      expect((await first.revocations()).keys, [lost.owner.deviceId]);
      expect((await first.list()).single.deviceId, second.owner.deviceId);
      debugPrint(
        'Walone: profile revocation delivered before unchanged statistics',
      );
      debugPrint(
        'Walone: trusted reconnect and bidirectional statistics passed',
      );
      final sourcePlayer = receiver.music!;
      final pausedTrack = sourcePlayer.state.library.tracks.single;
      await sourcePlayer.play(
        trackID: pausedTrack.id,
        playlistID: sourcePlayer.state.library.selectedID,
      );
      await sourcePlayer.pause();
      await sourcePlayer.seek(2.25);
      await receiver.permitMusic(second.owner.deviceId, true);
      final enable = find.text('Обмен музыкой');
      await tester.ensureVisible(enable);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(enable);
      await waitFor(find.text('Разрешить'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Разрешить'));
      final button = find.text('Синхронизировать музыку');
      await waitFor(button);
      const storage = MethodChannel('dev.soyjanks.walone/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(storage, (_) async => 0);
      try {
        await tester.ensureVisible(button);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(button);
        await waitFor(find.text('Медиатека обновлена частично'));
        expect(find.text('Ожидают загрузки'), findsOneWidget);
        expect(sender.recordsSent, greaterThan(0));
        expect(sender.recordsReceived, greaterThan(0));
        expect(sender.received, 0);
        expect(sender.sent, 0);
        expect(sender.missing, 1);
        expect(sender.music!.state.library.tracks, hasLength(2));
        expect(sender.links.single.remotePosition, isNull);
        debugPrint(
          'Walone: simulated full disk, metadata synced without audio',
        );
      } finally {
        messenger.setMockMethodCallHandler(storage, null);
      }
      await tester.ensureVisible(button);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(button);
      await waitFor(find.text('Медиатека обновлена'));
      expect(sender.recordsSent, 0);
      expect(sender.recordsReceived, 0);
      debugPrint('Walone: audio resumed without resending catalog records');
      expect(sender.space!.requiredBytes, greaterThan(0));
      expect(sender.space!.initialShortage, 0);
      expect(receiver.space!.initialShortage, 0);
      debugPrint('Walone: native storage capacity checked for both libraries');
      for (final service in [sender, receiver]) {
        final music = service.music!;
        expect(music.state.library.tracks, hasLength(2));
        expect(music.state.library.playlists, hasLength(2));
        for (final track in music.state.library.tracks) {
          expect(
            await music.repository.matches(
              File(music.repository.pathFor(track)),
              track.id,
            ),
            isTrue,
          );
        }
      }
      debugPrint(
        'Walone: both WAV files and playlists verified on both clients',
      );
      final resume = find.textContaining('Продолжить с 0:02');
      await waitFor(resume);
      expect(sender.music!.state.playing, isFalse);
      await tester.ensureVisible(resume);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(resume);
      for (var i = 0; i < 50 && !sender.music!.state.playing; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(sender.music!.state.playing, isTrue);
      expect(sender.music!.state.library.trackID, pausedTrack.id);
      expect(sender.music!.state.library.position, closeTo(2.25, 0.2));
      await sender.music!.pause();
      debugPrint('Walone: confirmed cross-device playback position passed');
      await receiver.permitRemote(receiver.links.single, true);
      final enableRemote = find.text('Пульт компьютера');
      await tester.ensureVisible(enableRemote);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(enableRemote);
      final open = find.text('Открыть пульт');
      await waitFor(open);
      await tester.ensureVisible(open);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(open);
      await waitFor(find.text('Дождь'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Дождь'));
      for (
        var i = 0;
        i < 50 &&
            receiver.player!.atmosphere.state.mix.layers['rain']?.enabled !=
                true;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        receiver.player!.atmosphere.state.mix.layers['rain']!.enabled,
        isTrue,
      );
      expect(find.text('Плейлисты'), findsNothing);
      await receiver.permitCatalog(receiver.links.single, true);
      await waitFor(find.text('Плейлисты').hitTestable());
      await tester.tap(find.text('Плейлисты'));
      await waitFor(find.text('birds-1').hitTestable());
      await tester.tap(find.text('birds-1'));
      await waitFor(find.byIcon(Icons.play_circle_outline));
      await tester.tap(find.byIcon(Icons.play_circle_outline));
      await waitFor(find.text('Пресеты').hitTestable());
      expect(
        receiver.music!.state.library.playingID,
        receiver.music!.state.library.playlists
            .singleWhere((p) => p.name == 'birds-1')
            .id,
      );
      await receiver.music!.pause();
      await tester.tap(find.text('Пресеты'));
      // Пока каталог загружается, AbsorbPointer блокирует уже видимую кнопку.
      await waitFor(find.text('Сохранить текущий фон').hitTestable());
      await tester.tap(find.text('Сохранить текущий фон'));
      await waitFor(find.byType(TextFormField));
      await tester.enterText(find.byType(TextFormField), 'Rain mix');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Сохранить'));
      await waitFor(find.widgetWithText(ListTile, 'Rain mix'));
      expect(receiver.player!.atmosphere.state.presets.single.name, 'Rain mix');
      await receiver.permitCatalog(receiver.links.single, false);
      await waitFor(find.text('Дождь'));
      expect(find.text('Пресеты'), findsNothing);
      debugPrint(
        'Walone: remote playlist, preset and live catalog withdrawal passed',
      );
      await receiver.permitRemote(receiver.links.single, false);
      await waitFor(find.text('Подключиться'));
      await tester.pageBack();
      await tester.pump(const Duration(milliseconds: 500));
      debugPrint(
        'Walone: remote control over TLS and access withdrawal passed',
      );
      final guest = await device('Friend');
      final friend = MusicCubit(
        MusicRepository(Directory('${guest.store.directory.path}/Music')),
      );
      addTearDown(friend.close);
      await friend.initialize();
      final owner = sender.music!;
      final offer = await PlaylistOffer.prepare(
        owner.repository,
        owner.state.library.playlists.first.id,
        audio: true,
      );
      final address = (await lanAddresses()).first;
      final initial = Completer<String>();
      final interrupted = PlaylistTransfer(owner)
          .host(address, offer, initial.complete);
      late final PlaylistTransfer partial;
      partial = PlaylistTransfer(
        friend,
        progress: (value) {
          if (value.transferred >= 65536) partial.close();
        },
      );
      final firstCode = await initial.future;
      await Future.wait([
        expectLater(interrupted, throwsA(anything)),
        expectLater(
          partial.join(
            firstCode,
            (_) async => (action: PlaylistAction.copy, target: null),
          ),
          throwsA(isA<PlaylistCancelled>()),
        ),
      ]);
      expect(friend.state.library.tracks, isEmpty);
      var resumed = 0, transferred = 0;
      final transfer = PlaylistTransfer(
        owner,
        progress: (value) {
          resumed = value.resumed;
          transferred = value.transferred;
        },
      );
      addTearDown(transfer.close);
      final invitation = Completer<String>();
      final sent = transfer.host(address, offer, invitation.complete);
      final code = await invitation.future;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('friend'),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    showPlaylistExchange(ctx, friend, russian: true),
                child: const Text('Friend'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Friend'));
      await waitFor(find.text('Вставить приглашение'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Вставить приглашение'));
      await waitFor(find.byType(TextField));
      await tester.enterText(find.byType(TextField), code);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Открыть'));
      await waitFor(find.text('Принять'));
      expect(friend.state.library.tracks, isEmpty);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Принять'));
      await waitFor(find.text('Плейлист добавлен'));
      await sent;
      expect(resumed, 65536);
      expect(transferred, offer.bytes - resumed);
      expect((await guest.links()), isEmpty);
      expect((await second.links()), hasLength(1));
      expect(friend.state.library.playlists.single.name, offer.name);
      final received = friend.state.library.tracks.single;
      expect(
        await friend.repository.matches(
          File(friend.repository.pathFor(received)),
          received.id,
        ),
        isTrue,
      );
      debugPrint(
        'Walone: isolated one-time playlist preview and WAV resume passed',
      );
      final shared = SharedStore(second.store, second.owner);
      final group = await shared.create('Together', offer.tracks);
      final groupSession = SharedSession(shared, owner);
      addTearDown(groupSession.close);
      final qr = Completer<String>();
      final exchanged = groupSession.host(
        (await lanAddresses()).first,
        group,
        qr.complete,
        invite: MemberRole.listener,
        confirm: (_, _, _) async => true,
      );
      final inviteText = await qr.future;
      await tester.ensureVisible(find.text('Совместные плейлисты'));
      await tester.tap(find.text('Совместные плейлисты'));
      await tester.pump(const Duration(milliseconds: 600));
      await waitFor(find.text('Вставить приглашение'));
      await tester.tap(find.text('Вставить приглашение'));
      await waitFor(find.byType(TextFormField));
      await tester.enterText(find.byType(TextFormField), inviteText);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Продолжить'));
      await waitFor(find.text('Присоединиться?'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Подтвердить'));
      await waitFor(find.text('Обмен завершён'));
      await exchanged;
      expect(find.text('Слушатель'), findsOneWidget);
      expect(find.text('Добавить треки'), findsNothing);
      expect(await guest.links(), isEmpty);
      expect(friend.state.library.playlist(group.localId)!.trackIDs, [
        received.id,
      ]);
      await tester.ensureVisible(find.text('История изменений'));
      await tester.tap(find.text('История изменений'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Создан список'), findsOneWidget);
      debugPrint(
        'Walone: listener accepted, history visible, personal devices unchanged',
      );
      final before = (await shared.find(group.id))!;
      final signer = await shared.key(group.id);
      final participant = before.members.keys.singleWhere(
        (id) => id != before.owner,
      );
      await shared.save(
        await before.setRole(signer, participant, 'Friend', null),
      );
      await shared.save(
        await before.setRole(signer, participant, 'Friend', MemberRole.editor),
      );
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('resolve'),
          home: SharedPage(owner, true),
        ),
      );
      await waitFor(find.text('Конфликт прав · Friend'));
      expect(find.text('Доступ приостановлен'), findsOneWidget);
      await tester.tap(find.text('Конфликт прав · Friend'));
      await waitFor(find.text('Выберите права'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Слушатель'));
      await waitFor(find.text('Подтвердить'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Подтвердить'));
      await waitFor(find.text('Владелец'));
      final resolved = (await shared.find(group.id))!;
      expect(resolved.conflicts, isEmpty);
      expect(resolved.members[participant]!.role, MemberRole.listener);
      expect(resolved.history.where(resolved.resolves), hasLength(1));
      debugPrint('Walone: owner resolved offline access conflict in UI');
      await tester.pumpWidget(const SizedBox.shrink());
      return;
    }
    debugPrint('Walone: no private IPv4, testing loopback TLS');
    final host = PairingSession(first);
    final client = PairingSession(second);
    addTearDown(host.close);
    addTearDown(client.close);
    final ready = Completer<PairInvite>();
    final codes = <String>[];
    Future<bool> approve(LocalProfile peer, String code) async {
      codes.add(code);
      return true;
    }

    await Future.wait([
      host.host(InternetAddress.loopbackIPv4, ready.complete, approve),
      ready.future
          .timeout(const Duration(seconds: 15))
          .then((invite) => client.join(invite, approve)),
    ], eagerError: true);
    expect(codes, hasLength(2));
    expect(codes.first, codes.last);
    expect((await first.list()).single.deviceId, second.owner.deviceId);
    expect((await second.list()).single.deviceId, first.owner.deviceId);
  });
}
