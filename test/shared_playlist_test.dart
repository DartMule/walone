import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/playlist_offer.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/pairing/data/pair_invite.dart';
import 'package:walone/features/pairing/data/playlist_audio.dart';
import 'package:walone/features/pairing/data/playlist_channel.dart';
import 'package:walone/features/profile/data/profile_store.dart';
import 'package:walone/features/shared_playlists/shared_playlist.dart';
import 'package:walone/features/shared_playlists/shared_session.dart';
import 'package:walone/features/shared_playlists/shared_store.dart';

import 'media_fakes.dart';

typedef User = ({SharedStore store, MusicCubit music, PlaylistKey key});
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late User a, b, c;
  late SharedPlaylist group;
  late MusicTrack first, second, third;
  late String id;
  Future<User> user(String name) async {
    final dir = await Directory('${root.path}/$name').create();
    final profiles = ProfileStore(dir);
    final store = SharedStore(profiles, await profiles.create(name));
    final music = MusicCubit(
      MusicRepository(
        Directory('${dir.path}/Music'),
        audioFactory: FakeAudio.new,
      ),
    );
    addTearDown(music.close);
    await music.initialize();
    return (store: store, music: music, key: await store.key(id));
  }

  Future<MusicTrack> track(User u, String name) async {
    final file = await File('${root.path}/$name.mp3')
        .writeAsString(name * (name == 'one' ? 30000 : 10000));
    final t = await u.music.repository.prepareFile(
      file.path,
      title: name,
      sourceID: 'private-secret',
    );
    await u.music.accept([t], playlistID: allMusicID);
    return t;
  }

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
    });
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('walone-group-');
    addTearDown(() => root.delete(recursive: true));
    id = encodeKey(randomBytes(32));
    a = await user('A');
    b = await user('B');
    c = await user('C');
    first = await track(a, 'one');
    second = await track(b, 'two');
    third = await track(a, 'three');
    group = await SharedPlaylist.create(a.key, 'Mix', 'A', [first]);
    await a.store.save(group);
    await a.store.materialize(a.music, group);
  });
  Future<SharedPlaylist> roles() async {
    final withEditor = await group.setRole(
      a.key,
      b.key.id,
      'B',
      MemberRole.editor,
    );
    return withEditor.setRole(a.key, c.key.id, 'C', MemberRole.listener);
  }

  test(
    'Чужой профиль не узнаёт ключ устройства, слушатель не меняет список',
    () async {
      final g = await roles();
      final json = jsonEncode(g.toJson());
      expect(json, isNot(contains('private-secret')));
      expect(json, isNot(contains(a.store.profile.deviceId)));
      expect(json, isNot(contains(a.store.profile.id)));
      expect(
        (await a.store.key(encodeKey(randomBytes(32)))).id,
        isNot(a.key.id),
      );
      await expectLater(g.add(c.key, [second]), throwsStateError);
      await expectLater(g.dissolve(b.key), throwsStateError);
      await expectLater(
        g.setRole(b.key, c.key.id, 'C', MemberRole.editor),
        throwsStateError,
      );
      final raw = jsonDecode(json) as Map<String, dynamic>;
      raw['policy'][2][0][5][2] = 'editor';
      await expectLater(SharedPlaylist.read(raw), throwsFormatException);
      final fields = [
        c.key.id,
        g.version,
        4,
        DateTime.now().millisecondsSinceEpoch,
        'remove',
        [first.id],
      ];
      final forged = jsonDecode(json) as Map<String, dynamic>;
      forged['edits'].add([fields, await c.key.sign('event', fields)]);
      await expectLater(SharedPlaylist.read(forged), throwsFormatException);
    },
  );
  test(
    'Слияние независимых правок, перестановка, авторство и повторная доставка',
    () async {
      final g = await roles();
      final left = await g.add(a.key, [third]);
      final right = await g.add(b.key, [second]);
      final merged = left.merge(right);
      expect(
        merged.tracks.map((t) => t.id),
        right.merge(left).tracks.map((t) => t.id),
      );
      expect(merged.addedBy(second.id), 'B');
      expect(merged.merge(right).history.length, merged.history.length);
      final moved = await merged.order(b.key, [third.id, first.id, second.id]);
      final removed = await moved.remove(b.key, first.id);
      expect(removed.tracks.map((t) => t.id), [third.id, second.id]);
      await a.store.materialize(a.music, removed);
      expect(a.music.state.library.track(first.id), isNotNull);
      expect(await File(a.music.repository.pathFor(first)).exists(), isTrue);
    },
  );
  test('Отзыв до или после доставки изолирует неизвестные правки до решения владельца', () async {
    final g = await (await roles()).add(b.key, [second]);
    final offline = await g.remove(b.key, first.id);
    final revoked = await g.setRole(a.key, b.key.id, 'B', null);
    final result = offline.merge(revoked);
    for (final x in [result, revoked.merge(offline)]) {
      expect(x.tracks.map((t) => t.id), [first.id, second.id]);
      expect(x.members.containsKey(b.key.id), isFalse);
      expect(x.history.where(x.blocked), hasLength(1));
      await expectLater(x.add(b.key, [third]), throwsStateError);
    }
    final approved = await result.approve(
      a.key,
      result.history.where(result.blocked).single,
    );
    expect(approved.tracks.single.id, second.id);
    final down = await g.setRole(a.key, b.key.id, 'B', MemberRole.listener);
    await expectLater(down.order(b.key, []), throwsStateError);
    final closed = await g.dissolve(a.key);
    expect(closed.members, isEmpty);
    await expectLater(closed.add(a.key, [third]), throwsStateError);
  });

  test(
    'Назначения разным людям объединяются без потери правок обеих ветвей',
    () async {
      final left = await (await group.setRole(
        a.key,
        b.key.id,
        'B',
        MemberRole.editor,
      )).add(b.key, [second]);
      final right = await (await group.setRole(
        a.key,
        c.key.id,
        'C',
        MemberRole.editor,
      )).add(c.key, [third]);
      final merged = left.merge(right);
      expect(merged.conflicts, isEmpty);
      expect(merged.canEdit(b.key.id), isTrue);
      expect(merged.canEdit(c.key.id), isTrue);
      expect(merged.tracks, hasLength(3));
      expect(merged.history.where(merged.blocked), isEmpty);
      expect(merged.toJson(), right.merge(left).merge(left).toJson());
      final edit = await merged.remove(b.key, third.id);
      final loaded = await SharedPlaylist.read(
        jsonDecode(jsonEncode(edit.toJson())) as Map<String, dynamic>,
      );
      expect(loaded.tracks, hasLength(2));
      expect(loaded.version, merged.version);
    },
  );

  test(
    'Отзыв сильнее параллельного назначения даже в более длинной ветке',
    () async {
      final initial = await roles();
      final revoked = await initial.setRole(a.key, b.key.id, 'B', null);
      final other = await initial.setRole(
        a.key,
        c.key.id,
        'C',
        MemberRole.editor,
      );
      final promoted = await other.setRole(
        a.key,
        b.key.id,
        'B',
        MemberRole.editor,
      );
      final edited = await promoted.add(b.key, [second]);
      final merged = revoked.merge(edited);
      expect(merged.toJson(), edited.merge(revoked).toJson());
      expect(merged.members[b.key.id], isNull);
      expect(merged.conflicts[b.key.id], hasLength(2));
      expect(merged.canEdit(c.key.id), isTrue);
      expect(merged.history.where(merged.blocked), hasLength(1));
      expect(merged.tracks.single.id, first.id);
      await expectLater(merged.add(b.key, [third]), throwsStateError);
      final proof = await SharedPlaylist.read(merged.policyFor(b.key.id));
      expect(proof.version, revoked.version);
      expect(edited.merge(proof).members[b.key.id], isNull);
      final denied = await merged.setRole(a.key, b.key.id, 'B', null);
      expect(denied.merge(edited).conflicts, isEmpty);
      expect(denied.members[b.key.id], isNull);
      final resolved = await merged.setRole(
        a.key,
        b.key.id,
        'B',
        MemberRole.editor,
      );
      final again = await SharedPlaylist.read(resolved.merge(edited).toJson());
      expect(again.conflicts, isEmpty);
      expect(again.canEdit(b.key.id), isTrue);
      expect(again.history.where(again.blocked), hasLength(1));
      expect((await again.add(b.key, [third])).tracks.last.id, third.id);
      await expectLater(
        merged.setRole(c.key, b.key.id, 'B', MemberRole.editor),
        throwsStateError,
      );
    },
  );

  test(
    'Независимые решения конфликта также сходятся, роспуск окончателен',
    () async {
      final left = await group.setRole(a.key, b.key.id, 'B', MemberRole.editor);
      final right = await group.setRole(
        a.key,
        b.key.id,
        'B',
        MemberRole.listener,
      );
      final granted = await group.setRole(
        a.key,
        c.key.id,
        'C',
        MemberRole.listener,
      );
      final both = left.merge(right);
      expect(both.members[b.key.id]!.role, MemberRole.listener);
      expect(
        both.merge(granted).toJson(),
        granted.merge(left.merge(right)).toJson(),
      );
      expect(
        both.merge(granted).toJson(),
        left.merge(right.merge(granted)).toJson(),
      );
      final one = await both.setRole(a.key, b.key.id, 'B', MemberRole.listener);
      final two = await both.setRole(a.key, b.key.id, 'B', MemberRole.editor);
      expect(one.conflicts, isEmpty);
      expect(one.merge(two).canEdit(b.key.id), isFalse);
      expect(two.merge(one).conflicts.keys, [b.key.id]);
      final closed = await left.dissolve(a.key);
      final result = two.merge(closed);
      expect(result.closed, isTrue);
      expect(result.conflicts, isEmpty);
      expect(result.members, isEmpty);
      expect(result.toJson(), closed.merge(two).toJson());
      await expectLater(
        result.setRole(a.key, b.key.id, 'B', MemberRole.editor),
        throwsStateError,
      );
    },
  );

  test(
    'Потерянный родитель, вторая запись создания и подмена ветви отклоняются',
    () async {
      final left = await group.setRole(a.key, b.key.id, 'B', MemberRole.editor);
      final right = await group.setRole(
        a.key,
        c.key.id,
        'C',
        MemberRole.editor,
      );
      final resolved = await left
          .merge(right)
          .setRole(a.key, b.key.id, 'B', MemberRole.listener);
      final data = resolved.toJson();
      (data['policy'] as List).removeAt(1);
      await expectLater(SharedPlaylist.read(data), throwsFormatException);
      final fakeRoot = await SharedPlaylist.create(a.key, 'Another', 'A', []);
      expect(() => group.merge(fakeRoot), throwsFormatException);
      final tampered =
          jsonDecode(jsonEncode(resolved.toJson())) as Map<String, dynamic>;
      tampered['policy'].last[0][1] = left.version;
      await expectLater(SharedPlaylist.read(tampered), throwsFormatException);
    },
  );

  Future<void> exchange(
    InternetAddress ip,
    User host,
    User guest, {
    MemberRole? invite,
    bool audio = false,
    bool interrupt = false,
    bool accept = true,
    void Function(AudioProgress)? progress,
    List<MusicTrack>? selection,
  }) async {
    final current = (await host.store.find(id))!;
    final files = selection != null
        ? await PlaylistOffer.sharedAudio(
            host.music.repository,
            current.name,
            selection,
          )
        : audio
        ? await PlaylistOffer.prepare(
            host.music.repository,
            current.localId,
            audio: true,
          )
        : null;
    final code = Completer<String>();
    final sender = SharedSession(host.store, host.music);
    late final SharedSession receiver;
    receiver = SharedSession(
      guest.store,
      guest.music,
      progress: (value) {
        progress?.call(value);
        if (interrupt && value.transferred >= 65536) receiver.close();
      },
    );
    final sent = sender.host(
      ip,
      current,
      code.complete,
      invite: invite,
      confirm: (_, _, _) async => true,
      audio: files,
    );
    final joined = receiver.join(
      await code.future,
      confirm: (_, _, _) async => true,
      acceptAudio: (_) async => accept,
    );
    await Future.wait([
      if (interrupt) ...[
        expectLater(sent, throwsA(anything)),
        expectLater(joined, throwsA(isA<PlaylistCancelled>())),
      ] else ...[
        sent,
        joined,
      ],
    ]).timeout(const Duration(seconds: 15));
  }

  test(
    'Докачка после приглашения требует подтверждения аудио и действующих прав',
    () async {
      final ip = (await lanAddresses()).firstOrNull;
      if (ip == null) return markTestSkipped('No LAN');
      final file = File(b.music.repository.pathFor(first));
      await exchange(
        ip,
        a,
        b,
        invite: MemberRole.listener,
        selection: [first],
        interrupt: true,
      );
      expect(await file.exists(), isFalse);
      await exchange(
        ip,
        a,
        b,
        selection: [first],
        accept: false,
        progress: (_) => fail('Declined'),
      );
      expect(await file.exists(), isFalse);
      AudioProgress? result;
      await exchange(
        ip,
        a,
        b,
        selection: [first],
        progress: (value) => result = value,
      );
      expect(result, (total: 90000, resumed: 65536, transferred: 24464));
      expect(await b.music.repository.matches(file, first.id), isTrue);

      await exchange(
        ip,
        a,
        c,
        invite: MemberRole.listener,
        selection: [first],
        interrupt: true,
      );
      final latest = (await a.store.find(id))!;
      await a.store.save(await latest.setRole(a.key, c.key.id, 'C', null));
      await exchange(
        ip,
        a,
        c,
        selection: [first],
        progress: (_) => fail('Revoked'),
      );
      expect(await File(c.music.repository.pathFor(first)).exists(), isFalse);
      expect((await c.store.find(id))!.members[c.key.id], isNull);
    },
  );

  test('Роль нельзя перенести в другую группу или выдать себе', () async {
    final g = await roles();
    final own = await a.store.create('Other', [first]);
    await expectLater(
      SharedPlaylist.checkGrant(own.id, own.owner, b.key.id, g.grant(b.key.id)),
      throwsFormatException,
    );
    final fields = [
      b.key.id,
      g.version,
      5,
      DateTime.now().millisecondsSinceEpoch,
      'role',
      [c.key.id, 'C', 'editor', <String>[]],
    ];
    final forged = jsonDecode(jsonEncode(g.toJson())) as Map<String, dynamic>;
    forged['policy'].add([fields, await b.key.sign('event', fields)]);
    await expectLater(SharedPlaylist.read(forged), throwsFormatException);
    final session = SharedSession(b.store, b.music);
    await expectLater(
      session.host(
        InternetAddress.loopbackIPv4,
        g,
        (_) => fail('Editor issued QR'),
        invite: MemberRole.listener,
        confirm: (_, _, _) async => true,
      ),
      throwsStateError,
    );
    final offList = await PlaylistOffer.sharedAudio(
      a.music.repository,
      g.name,
      [third],
    );
    await expectLater(
      SharedSession(a.store, a.music).host(
        InternetAddress.loopbackIPv4,
        g,
        (_) => fail('Wrong audio'),
        audio: offList,
      ),
      throwsStateError,
    );
  });

  test(
    'TLS: конфликтующий отзыв блокирует передачу до решения владельца',
    () async {
      final ip = (await lanAddresses()).firstOrNull;
      if (ip == null) {
        markTestSkipped('No LAN');
        return;
      }
      await exchange(ip, a, b, invite: MemberRole.listener);
      final original = (await a.store.find(id))!;
      final editor = await original.setRole(
        a.key,
        b.key.id,
        'B',
        MemberRole.editor,
      );
      await b.store.save(editor);
      final revoked = await original.setRole(a.key, b.key.id, 'B', null);
      final merged = await a.store.save(
        await editor.merge(revoked).add(a.key, [third]),
      );
      await exchange(ip, a, b, selection: [third]);
      final denied = (await b.store.find(id))!;
      expect(denied.members[b.key.id], isNull);
      expect(denied.tracks.single.id, first.id);
      expect(b.music.state.library.track(third.id), isNull);
      await a.store.save(
        await merged.setRole(a.key, b.key.id, 'B', MemberRole.listener),
      );
      await exchange(ip, a, b, selection: [third]);
      final resolved = (await b.store.find(id))!;
      expect(resolved.conflicts, isEmpty);
      expect(resolved.members[b.key.id]!.role, MemberRole.listener);
      expect(resolved.history.where(resolved.resolves), hasLength(1));
      expect(
        await b.music.repository.matches(
          File(b.music.repository.pathFor(third)),
          third.id,
        ),
        isTrue,
      );
    },
  );

  test('TLS: три участника, приглашение, ретрансляция через слушателя, отзыв и роспуск', () async {
    final ip = (await lanAddresses()).firstOrNull;
    if (ip == null) {
      markTestSkipped('No LAN');
      return;
    }
    await exchange(ip, a, b, invite: MemberRole.editor, audio: true);
    expect(
      await b.music.repository.matches(
        File(b.music.repository.pathFor(first)),
        first.id,
      ),
      isTrue,
    );
    expect(b.music.state.library.track(third.id), isNull);
    await exchange(ip, a, c, invite: MemberRole.listener);
    final changed = await (await b.store.find(id))!.add(b.key, [second]);
    await b.store.save(changed);
    await exchange(ip, b, c, selection: [second]);
    expect(
      await c.music.repository.matches(
        File(c.music.repository.pathFor(second)),
        second.id,
      ),
      isTrue,
    );
    expect(await File(c.music.repository.pathFor(first)).exists(), isFalse);
    await exchange(ip, c, a, selection: [second]);
    expect(
      await a.music.repository.matches(
        File(a.music.repository.pathFor(second)),
        second.id,
      ),
      isTrue,
    );
    final back = (await a.store.find(id))!;
    expect(back.addedBy(second.id), 'B');
    final revoked = await back.setRole(a.key, b.key.id, 'B', null);
    await a.store.save(await revoked.add(a.key, [third]));
    await exchange(ip, a, b);
    final excluded = (await b.store.find(id))!;
    expect(excluded.members.containsKey(b.key.id), isFalse);
    expect(excluded.tracks.any((t) => t.id == third.id), isFalse);
    expect(b.music.state.library.track(first.id), isNotNull);
    await a.store.save(await (await a.store.find(id))!.dissolve(a.key));
    await exchange(ip, a, c);
    expect((await c.store.find(id))!.closed, isTrue);
  });
}
