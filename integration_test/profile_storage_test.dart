import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:walone/features/profile/data/profile_store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Профиль читает ключ из системного хранилища после повторного открытия',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp(
        'walone-key-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = ProfileStore(directory);
      final created = await store.create('Test');
      addTearDown(() => store.discardKeys(created));
      final reopened = ProfileStore(directory);
      final profile = (await reopened.read())!;
      final root = await reopened.recoveryKey(profile);
      expect(await ProfileStore.profileId(root), created.id);
      expect(profile.deviceId, created.deviceId);
      expect(await profile.verify(), isTrue);
    },
  );
}
