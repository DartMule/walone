import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class AutoSync {
  const AutoSync({
    this.statistics = false,
    this.music = false,
    this.networks = const [],
  });

  final bool statistics;
  final bool music;
  final List<String> networks;

  factory AutoSync.read(Map<String, dynamic> json) => AutoSync(
    statistics: json['autoStatistics'] == true,
    music: json['autoMusic'] == true,
    networks: List<String>.unmodifiable(json['networks'] as List? ?? const []),
  );

  Map<String, dynamic> get json => {
    'autoStatistics': statistics,
    'autoMusic': music,
    'networks': networks,
  };

  AutoSync limited(bool allowStatistics, bool allowMusic) => AutoSync(
    statistics: statistics && allowStatistics,
    music: music && allowMusic,
    networks: networks,
  );

  static Future<String?> wifi({bool request = false}) async {
    try {
      const channel = MethodChannel('dev.soyjanks.walone/wifi');
      final name = await channel.invokeMethod<String>('ssid', request);
      if (name == null || name.isEmpty || name == '<unknown ssid>') return null;
      return name;
    } catch (_) {
      return null;
    }
  }

  Future<bool> allows(bool library) async {
    if (!(library ? music : statistics)) return false;
    if ((Platform.isAndroid || Platform.isIOS) &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return false;
    }
    return networks.isEmpty || networks.contains(await wifi());
  }
}
