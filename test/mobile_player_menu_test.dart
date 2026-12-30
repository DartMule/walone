import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/design_system.dart';
import 'package:walone/core/widgets.dart' show WaloneGlassHost;
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/mobile_workspace.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

void main() {
  late Directory root;
  late PlaybackSession session;

  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.runAsync(() => tester.tap(f));
    await wait(tester);
  }

  Future<void> start(
    WidgetTester tester, {
    bool online = false,
    Size size = const Size(360, 720),
    double scale = 1,
  }) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-rev-');
      session = PlaybackSession(root, audio: FakeAudio.new);
      await session.music.initialize();
      final MusicTrack track;
      if (online) {
        track = MusicTrack.online(
          key: 'youtube:abcdefghijk',
          title: 'Sunrise',
          artists: const ['A'],
          duration: 120,
        );
      } else {
        final f = await File('${root.path}/Sunrise.wav').writeAsString('120');
        track = await session.music.repository.prepareFile(f.path);
      }
      await session.music.accept([track], playlistID: allMusicID);
      await session.music.play(trackID: track.id, playlistID: allMusicID);
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await session.close();
        await root.delete(recursive: true);
      });
    });
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: session.music),
          BlocProvider.value(value: session.atmosphere),
          BlocProvider.value(value: session.timer),
          BlocProvider.value(value: session.sleep),
          BlocProvider.value(value: session.statistics),
        ],
        child: MaterialApp(
          builder: (_, child) => WaloneGlassHost(
            flat: true,
            onThemeModeChanged: (_) {},
            child: child!,
          ),
          theme: WaloneDesign.theme(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('ru'), Locale('en')],
          home: const MobileWorkspace(),
        ),
      ),
    );
    await wait(tester);
    await tap(
      tester,
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Music'),
      ),
    );
  }

  testWidgets('Во время импорта меню трека в плеере выключено', (tester) async {
    await start(tester);
    session.music.setImporting(true);
    await tester.pump();
    await tap(tester, find.text('Sunrise').last);
    final menu = find.ancestor(
      of: find.byIcon(Icons.more_horiz_rounded),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(menu).onPressed, isNull);
    session.music.setImporting(false);
    await wait(tester);
    expect(tester.widget<IconButton>(menu).onPressed, isNotNull);
  });

  testWidgets('Лист трека закрывается, когда трек скачался', (tester) async {
    await start(tester, online: true);
    final old = session.music.state.library.tracks.single;
    await tap(tester, find.byTooltip('Track actions').first);
    expect(find.text('Move to trash'), findsOneWidget);
    await tester.runAsync(() async {
      final file = await File('${root.path}/dl.wav').writeAsString('120');
      await session.music.saveOnline(old, file);
    });
    await wait(tester);
    expect(session.music.state.library.tracks.single.online, isFalse);
    expect(find.text('Move to trash'), findsNothing);
  });

  testWidgets('Поиск с клавиатурой на низком экране', (tester) async {
    await start(tester, size: const Size(360, 640));
    await tester.tap(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await wait(tester);
    expect(tester.takeException(), isNull);
    expect(
      find.widgetWithText(ListTile, 'Sunrise').hitTestable(),
      findsOneWidget,
    );
  });

  for (final (size, scale) in const [
    (Size(360, 640), 2.0),
    (Size(320, 568), 2.0),
    (Size(568, 320), 1.0),
  ]) {
    testWidgets('Музыка и плеер помещаются: $size, шрифт $scale', (
      tester,
    ) async {
      await start(tester, size: size, scale: scale);
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('Sunrise').last);
      expect(tester.takeException(), isNull);
    });
  }
}
