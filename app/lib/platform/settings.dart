import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/auth.dart';

/// Sunucu adresi ve cihazın gizli anahtarı.
class Settings {
  Settings(this.file, this.serverUrl, this.secret);
  final File file;
  String serverUrl;
  final String secret;

  static const defaultServer = String.fromEnvironment('SERVER_URL', defaultValue: 'ws://localhost:8080');

  static Future<Settings> load() async {
    final file = File('${(await getApplicationSupportDirectory()).path}/settings.json');
    Map<String, dynamic> json = {};
    try {
      json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      // İlk açılış.
    }
    final settings = Settings(
      file,
      json['server'] as String? ?? defaultServer,
      json['secret'] as String? ?? newNonce(),
    );
    await settings.save();
    return settings;
  }

  Future<void> save() => file.writeAsString(jsonEncode({'server': serverUrl, 'secret': secret}));
}
