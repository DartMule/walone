import 'dart:async';
import 'dart:convert';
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
import 'package:walone/features/music/data/youtube_audio.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/now_playing.dart';
import 'package:walone/features/music/presentation/online_sources.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/mobile_workspace.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

class _Vk extends VkLibrary {
  _Vk(super.directory) : super(player: true);
  var rows = <Map<String, dynamic>>[];
  @override
  int get proxyPort => 32123;
  var signedOut = false;
  final asked = <String>[];
  @override
  Future<void> start({bool login = false}) async => signedOut = false;
  var stops = 0;
  @override
  void stop() {
    stops++;
    super.stop();
  }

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

class _Headers implements HttpHeaders {
  final values = <String, Object>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) =>
      values[name] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Как YouTube: первый запрос без метки получает отказ вместе с ней.
class _Youtube implements HttpClient {
  final asked = <Object?>[];
  var host = 'r1.googlevideo.com';

  /// Сколько меток подряд YouTube не примет.
  var rejects = 0;
  @override
  Future<HttpClientRequest> postUrl(Uri url) async => _PlayerRequest(this);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PlayerRequest implements HttpClientRequest {
  _PlayerRequest(this.site);
  final _Youtube site;
  @override
  final _Headers headers = _Headers();

  @override
  Future<HttpClientResponse> close() async {
    final label = headers.values['X-Goog-Visitor-Id'];
    site.asked.add(label);
    return _Response(
      jsonEncode(
        label == null || site.rejects-- > 0
            ? {
                'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
                'responseContext': {'visitorData': 'label'},
              }
            : {
                'playabilityStatus': {'status': 'OK'},
                'streamingData': {
                  'adaptiveFormats': [
                    for (final (type, rate) in [
                      ('video/mp4', 900),
                      ('audio/webm', 160),
                      ('audio/mp4', 128),
                    ])
                      {
                        'mimeType': type,
                        'bitrate': rate,
                        'approxDurationMs': '200000',
                        'url': 'https://${site.host}/$rate',
                      },
                  ],
                },
              },
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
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
  _Client(this.body, this.status, [this.wait]);
  final Future<void> Function()? wait;
  @override
  set findProxy(String Function(Uri)? resolve) {
    proxy = resolve;
  }

  String Function(Uri)? proxy;
  final String body;
  final int status;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    await wait?.call();
    return _Request(body, status);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.body, this.status);
  final String body;
  final int status;
  @override
  final _Headers headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => _Response(body, status);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(String body, [this.statusCode = 200])
    : super(Stream.value(utf8.encode(body)));
  @override
  final int statusCode;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Vk vk;
  late OnlineAudio online;
  var body = '200';
  var status = 200;
  var catalog = <MusicTrack>[];
  var refusals = 0;
  late _Youtube youtube;
  late _Client download;
  Completer<void>? slow;
  late Completer<void> asked;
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
    youtube: YoutubeAudio(
      client: () => youtube,
      search: (_) async => catalog,
      retryDelay: Duration.zero,
    ),
    client: () => download = _Client(
      body,
      refusals-- > 0 ? HttpStatus.forbidden : status,
      () async {
        if (!asked.isCompleted) asked.complete();
        await slow?.future;
      },
    ),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-sources-');
    vk = _Vk(root);
    online = OnlineAudio(Directory(p.join(root.path, 'Online')));
    body = '200';
    status = 200;
    catalog = [];
    refusals = 0;
    youtube = _Youtube();
    slow = null;
    asked = Completer();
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
    expect(
      download.proxy!(Uri.parse('https://cdn.invalid/')),
      'PROXY 127.0.0.1:32123',
    );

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

  test('YouTube: негодные адрес и метка запрашиваются заново', () async {
    final track = MusicTrack.online(
      key: 'youtube:abcdefghijk',
      title: 'Песня',
      artists: ['Автор'],
      duration: 200,
    );
    await create().initialize();
    refusals = 2;
    youtube.rejects = 1;
    await online.fetch(track);
    expect(await online.ready(track), isTrue);
    // Постоянный отказ не зацикливается и не значит, что записи нет.
    await online.remove(track);
    refusals = 100;
    await expectLater(
      online.fetch(track),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('YouTube временно отказывает'),
        ),
      ),
    );
    expect(refusals, 94);
  });

  test('YouTube играет без входа: метку берёт из отказа и помнит', () async {
    MusicTrack found(String id, String title) => MusicTrack.online(
      key: 'youtube:$id',
      title: title,
      artists: ['Автор'],
      duration: 200,
    );
    catalog = [found('aaaaaaaaaaa', 'Другая'), found('bbbbbbbbbbb', 'Песня')];
    await create().initialize();
    await online.fetch(track);
    expect(await online.file(track).readAsString(), '200');
    expect(youtube.asked, [null, 'label']);

    // Источник звука помнится и после перезапуска.
    expect(online.sourceOf(track), AudioSource.youtube);
    final reopened = OnlineAudio(online.directory);
    await reopened.loadSettings();
    await reopened.prune();
    expect(reopened.sourceOf(track), AudioSource.youtube);

    // Метка уже есть, а чужой адрес в ответе не открывается.
    youtube.host = 'example.com';
    await online.remove(track);
    expect(online.sourceOf(track), isNull);
    await expectLater(
      online.fetch(track),
      unavailable('YouTube — запись недоступна'),
    );
    expect(youtube.asked, [null, 'label', 'label']);

    catalog = [found('aaaaaaaaaaa', 'Другая')];
    await expectLater(online.fetch(track), unavailable('YouTube — записи нет'));
    expect(youtube.asked, hasLength(3));
  });

  test('Сбой сервера не объявляет трек ненайденным', () async {
    final sources = create();
    await sources.initialize();
    await sources.connect();
    vk.rows = [row('1_1')];
    status = 503;
    await expectLater(
      online.fetch(track),
      throwsA(isA<ImportTemporaryFailure>()),
    );
    expect(online.missing.value, isEmpty);
    expect(online.directory.listSync(), isEmpty, reason: 'Без черновиков');
  });

  test('Запись источника не отменяет «Только скачанное»', () async {
    online.loader = (_, target, _) => target.writeAsString('200');
    Future<void>? change;
    online.cached.addListener(() => change ??= online.setOffline(true));
    await online.fetch(track);
    await change;
    // Быстрое двойное нажатие: остаётся последнее.
    final off = online.setOffline(false);
    await online.setOffline(true);
    await off;
    expect(online.offline.value, isTrue);
    final again = OnlineAudio(online.directory);
    await again.loadSettings();
    expect(again.offline.value, isTrue);
  });

  test('Вход в другой сервис ждёт загрузку аудио из VK', () async {
    vk.rows = [row('1_1')];
    final sources = create();
    await sources.initialize();
    await sources.connect();
    slow = Completer();
    final loading = online.fetch(track);
    await asked.future;
    final stops = vk.stops;
    expect(
      () => WebLibrary.releaseVk([vk]),
      throwsA(isA<ImportTemporaryFailure>()),
    );
    expect(vk.stops, stops);
    slow!.complete();
    await loading;
    expect(online.cached.value, contains(track.id));
    WebLibrary.releaseVk([vk]);
    expect(vk.stops, stops + 1);
  });

  test('Старый WebView при очистке входа просит обновление', () async {
    const channel = MethodChannel('dev.soyjanks.walone/site');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (_) => throw PlatformException(code: 'unavailable', message: 'outdated'),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await expectLater(
      SiteWindow.clear('spotify'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Android System WebView'),
        ),
      ),
    );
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
    expect(window.blocked, isFalse);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('blocked', 7)),
      (_) {},
    );
    expect(window.blocked, isTrue);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('closed', 7)),
      (_) {},
    );
    await window.onClose.timeout(const Duration(seconds: 1));
    // Страница, закрытая во время запроса, может не ответить никогда.
    messenger.setMockMethodCallHandler(
      channel,
      (_) => Completer<Object?>().future,
    );
    expect(
      await window.evaluateJavaScript('1').timeout(const Duration(seconds: 1)),
      isNull,
    );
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
    Future<void> until(bool Function() done) async {
      // Под нагрузкой запись в базу идёт секунды.
      for (var i = 0; i < 1000 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done(), isTrue);
      await tester.pump(const Duration(milliseconds: 400));
    }

    // Настройки пишутся по очереди, и она могла начаться в тестовом времени.
    Future<void> load(MusicTrack track) async {
      var done = false;
      await tester.runAsync(() async {
        unawaited(online.fetch(track).then((_) => done = true));
      });
      await until(() => done);
    }

    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Audio sources'));
    await tester.pumpAndSettle();
    expect(find.byType(OnlineSourcesSettings), findsOneWidget);
    expect(find.text('YouTube'), findsOneWidget);
    expect(find.text('Вход в YouTube'), findsNothing);
    await tester.runAsync(() => tester.tap(find.text('Sign in to VK')));
    await until(() => find.text('Sign out of VK').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Sign out of VK'), findsOneWidget);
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
    await tester.runAsync(
      () => tester.tap(find.byTooltip(RegExp('Add “Другое”'))),
    );
    await until(() => session.music.state.library.tracks.length == 2);
    expect(
      session.music.state.library.tracks.map((t) => t.sourceID),
      contains('online:vk:5_5'),
    );
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Search online'), findsNothing);
    expect(find.byType(MobileWorkspace), findsOneWidget);

    // Меню трека умеет то же, что на компьютере.
    List<MusicTrack> all() => session.music.state.library.tracks;
    Future<void> menu(String title, String action) async {
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, title),
          matching: find.byTooltip('Track actions'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await tester.pumpAndSettle();
    // Обычный онлайн-трек без значка, он только у скачанных и потерянных.
    expect(find.byIcon(Icons.cloud_queue), findsNothing);
    await menu('Песня', 'Edit track…');
    await tester.enterText(
      find.widgetWithText(TextField, 'Track title'),
      'Моя песня',
    );
    await tester.tap(find.text('Save'));
    await until(() => all().any((t) => t.title == 'Моя песня'));

    vk.rows = [
      {...row('7_7'), 'title': 'Замена'},
    ];
    await menu('Моя песня', 'Find another version…');
    expect(vk.asked.last, 'Автор Моя песня');
    expect(find.textContaining('to replace “Моя песня”'), findsOneWidget);
    await until(() => find.text('Замена').evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('Replace with “Замена”'));
    await until(() => all().any((t) => t.title == 'Замена'));
    expect(all().map((t) => t.title), isNot(contains('Моя песня')));
    expect(all(), hasLength(2));
    await until(() => find.textContaining('to replace').evaluate().isEmpty);

    // Значок сменяется, когда звук на диске; «Скачать» делает трек файлом.
    online.loader = (_, target, _) => target.writeAsString('200');
    final other = all().singleWhere((t) => t.title == 'Другое');
    await load(other);
    await tester.pump();
    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    // Если источник известен, вместо облачка его логотип.
    online.loader = (_, target, worker) async {
      await target.writeAsString('200');
      worker.source = AudioSource.vk;
    };
    await tester.runAsync(() => online.remove(other));
    await load(other);
    await tester.pump();
    expect(find.byIcon(Icons.cloud_done_outlined), findsNothing);
    expect(
      find.image(const AssetImage('assets/sources/vk.png')),
      findsOneWidget,
    );

    await menu('Другое', 'Download');
    await until(() => all().any((t) => t.title == 'Другое' && !t.online));
    await until(() => find.text('Downloaded: Другое').evaluate().isNotEmpty);
    expect(find.byIcon(Icons.download_done), findsOneWidget);
    expect(find.byIcon(Icons.cloud_done_outlined), findsNothing);
    expect(all(), hasLength(2));

    // Без заготовки в кэше звук загружается сразу в файл, сбой виден.
    online.loader = (_, _, _) => throw OnlineUnavailable('записи нет');
    await menu('Замена', 'Download');
    await until(() => find.textContaining('записи нет').evaluate().isNotEmpty);
    expect(all().singleWhere((t) => t.title == 'Замена').online, isTrue);

    // «•••» в большом плеере ищет другую запись, хотя «Музыка» закрыта.
    online.loader = (_, target, _) => target.writeAsString('200');
    final kept = all().singleWhere((t) => t.title == 'Замена');
    await tester.runAsync(
      () => session.music.play(trackID: kept.id, playlistID: allMusicID),
    );
    await tester.pump();
    await tester.tap(find.text('Focus').last);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Замена'));
    await until(() => find.byType(NowPlaying).evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('Track actions'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Find another version…'));
    await until(() => find.byType(NowPlaying).evaluate().isEmpty);
    expect(vk.asked.last, 'Автор Замена');
    expect(find.textContaining('to replace “Замена”'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.runAsync(session.music.pause);
    await tester.pump(const Duration(milliseconds: 400));
    // Очередь начата в тестовом времени: до закрытия её надо дождаться.
    var idle = false;
    await tester.runAsync(() async {
      unawaited(session.music.pause().then((_) => idle = true));
    });
    await until(() => idle);
    await tester.runAsync(session.close);
    expect(tester.takeException(), isNull);
  });
}
