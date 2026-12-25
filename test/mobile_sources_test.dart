import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/core/design_system.dart';
import 'package:walone/core/storage.dart';
import 'package:walone/features/music/data/mobile_sources.dart';
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/data/site_window.dart';
import 'package:walone/features/music/data/soundcloud_audio.dart';
import 'package:walone/features/music/data/web_library.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/online_sources.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/mobile_workspace.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

class _Vk extends VkLibrary {
  _Vk(super.directory) : super(player: true);
  var rows = <Map<String, dynamic>>[];
  var signedOut = false;
  final asked = <String>[];
  @override
  Future<void> start({bool login = false}) async => signedOut = false;
  @override
  Future<void> forget() async {}
  @override
  Future<List<Map<String, dynamic>>> search(
    String query, {
    void Function()? check,
  }) async {
    check?.call();
    asked.add(query);
    if (signedOut) throw const LoginRequired('VK');
    return rows;
  }
}

class _Soundcloud extends SoundcloudAudio {
  @override
  Future<double> load(
    MusicTrack track,
    File target,
    MusicProcess worker, {
    String? own,
  }) => throw OnlineUnavailable('записи нет');
  @override
  Future<List<MusicTrack>> search(String query) async => [];
}

/// Отдаёт длительность вместо звука: её читает FakeAudio.
class _Client implements HttpClient {
  _Client(this.body);
  final String body;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Request(body);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.body);
  final String body;
  @override
  Future<HttpClientResponse> close() async => _Response(body);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(String body) : super(Stream.value(body.codeUnits));
  @override
  int get statusCode => 200;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Vk vk;
  late OnlineAudio online;
  var body = '200';
  final track = MusicTrack.online(
    key: 'spotify:1',
    title: 'Песня',
    artists: ['Автор'],
    duration: 200,
  );
  Map<String, dynamic> row(String id, {String ext = 'mp3'}) => {
    'id': id,
    'title': 'Песня',
    'artist': 'Автор',
    'duration': 200,
    'url': 'https://example.com/$id.$ext',
  };
  MobileSources create() => MobileSources(
    online,
    JsonStore(File(p.join(root.path, 'mobile-sources.json'))),
    audio: FakeAudio.new,
    vk: vk,
    soundcloud: _Soundcloud(),
    client: () => _Client(body),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-sources-');
    vk = _Vk(root);
    online = OnlineAudio(Directory(p.join(root.path, 'Online')));
    body = '200';
  });
  tearDown(() => root.delete(recursive: true));

  Matcher unavailable(String text) => throwsA(
    isA<OnlineUnavailable>().having(
      (e) => e.message,
      'message',
      contains(text),
    ),
  );

  test('VK играет после входа, вход переживает перезапуск', () async {
    vk.rows = [row('1_1')];
    var sources = create();
    await sources.initialize();
    await expectLater(online.fetch(track), unavailable('VK — нужен вход'));
    expect(vk.asked, isEmpty, reason: 'Без входа страница не открывается');

    await sources.connect();
    expect(online.missing.value, isEmpty);
    sources = create();
    await sources.initialize();
    expect(sources.connected.value, isTrue);
    await online.fetch(track);
    expect(await online.file(track).readAsString(), '200');

    final found = sources.search('песня');
    expect(found.keys, containsAll(['SoundCloud', 'VK']));
    found['YouTube Music']!.ignore();
    expect((await found['VK']!).single.sourceID, 'online:vk:1_1');
    sources.close();
  });

  test('Заглушка и чужой формат не выдаются за трек', () async {
    final sources = create();
    await sources.initialize();
    await sources.connect();
    vk.rows = [row('1_1')];
    body = '15';
    await expectLater(online.fetch(track), unavailable('неполный фрагмент'));
    body = '200';
    vk.rows = [row('1_1', ext: 'm3u8')];
    await expectLater(online.fetch(track), unavailable('другом формате'));
    expect(online.file(track).existsSync(), isFalse);
  });

  test('Завершённый вход выключает VK до нового входа', () async {
    final sources = create();
    await sources.initialize();
    await sources.connect();
    vk.signedOut = true;
    await expectLater(online.fetch(track), unavailable('VK — нужен вход'));
    expect(sources.connected.value, isFalse);
    await expectLater(online.fetch(track), unavailable('VK — нужен вход'));
    expect(vk.asked, hasLength(1));
  });

  test('Окно Android: ответ, закрытие пользователем', () async {
    const channel = MethodChannel('dev.soyjanks.walone/site');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'open' => 7,
        'run' => '"ready"',
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final window = await SiteWindow.open(
      '',
      origins: const ['https://vk.ru'],
      visible: true,
    );
    expect(await window.evaluateJavaScript('1'), '"ready"');
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('closed', 7)),
      (_) {},
    );
    await window.onClose.timeout(const Duration(seconds: 1));
    expect(calls, ['open', 'run']);
  });

  testWidgets('Поиск и источники на телефоне', (tester) async {
    final session = (await tester.runAsync(
      () async => PlaybackSession(root, audio: FakeAudio.new),
    ))!;
    addTearDown(session.close);
    online = session.music.repository.online;
    final sources = create();
    await tester.runAsync(() async {
      await session.initialize();
      await sources.initialize();
      await session.music.accept([track], playlistID: allMusicID);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    // Как в приложении: новые экраны открываются вне этих провайдеров.
    await tester.pumpWidget(
      MaterialApp(
        theme: WaloneDesign.theme(Brightness.light),
        home: MultiBlocProvider(
          providers: [
            RepositoryProvider.value(value: session),
            RepositoryProvider.value(value: sources),
            BlocProvider<MusicCubit>.value(value: session.music),
            BlocProvider.value(value: session.atmosphere),
            BlocProvider.value(value: session.timer),
            BlocProvider.value(value: session.sleep),
            BlocProvider.value(value: session.statistics),
          ],
          child: const MobileWorkspace(),
        ),
      ),
    );
    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Audio sources'));
    await tester.pumpAndSettle();
    expect(find.byType(OnlineSourcesSettings), findsOneWidget);
    expect(find.text('YouTube'), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Войти в VK'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(find.text('Выйти из VK'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    Finder rows(String text) =>
        find.descendant(of: find.byType(ListTile), matching: find.text(text));
    await tester.enterText(find.byType(TextField), 'пес');
    await tester.pump();
    expect(rows('Песня'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'другое');
    await tester.pump();
    expect(rows('Песня'), findsNothing);

    vk.rows = [
      {...row('5_5'), 'title': 'Другое'},
    ];
    await tester.tap(find.text('Search online'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Другое'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip(RegExp('Добавить «Другое»')));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    expect(
      session.music.state.library.tracks.map((t) => t.sourceID),
      contains('online:vk:5_5'),
    );
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Search online'), findsNothing);
    expect(find.byType(MobileWorkspace), findsOneWidget);
    await tester.runAsync(session.close);
    expect(tester.takeException(), isNull);
  });
}
