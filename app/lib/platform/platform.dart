import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';

import '../core/file_transfer.dart';
import '../core/session.dart';
import 'windows_input.dart';

const _android = MethodChannel('uzak_baglanti/platform');

class DeviceHost implements HostPlatform {
  final _windows = Platform.isWindows ? WindowsInput() : null;

  @override
  Future<MediaStream> startCapture() async {
    if (Platform.isAndroid) {
      // Android 14+ sırası: önce ekran izni, sonra ön plan servisi, sonra yakalama.
      if (!await Helper.requestCapturePermission()) throw 'Ekran izni verilmedi';
      await _android.invokeMethod('startCaptureService');
      try {
        return await navigator.mediaDevices.getDisplayMedia({'video': true, 'audio': false});
      } catch (_) {
        await stopCapture();
        rethrow;
      }
    }
    final screens = await desktopCapturer.getSources(types: [SourceType.Screen]);
    if (screens.isEmpty) throw 'Paylaşılacak ekran bulunamadı';
    return navigator.mediaDevices.getDisplayMedia({
      'video': {
        'deviceId': {'exact': screens.first.id},
        'mandatory': {'frameRate': 30.0},
      },
      'audio': false,
    });
  }

  @override
  Future<void> stopCapture() async {
    if (Platform.isAndroid) await _android.invokeMethod('stopCaptureService');
  }

  @override
  void handleInput(Map<String, dynamic> event) {
    if (Platform.isWindows) {
      _windows!.handle(event);
    } else if (Platform.isAndroid) {
      _android.invokeMethod('input', event);
    }
  }

  @override
  void releaseInput() => _windows?.releaseAll();
}

/// Android'de uzaktan dokunmaya izin veren erişilebilirlik servisi açık mı?
Future<bool> isControlEnabled() async =>
    !Platform.isAndroid || (await _android.invokeMethod<bool>('isControlEnabled') ?? false);

Future<void> openControlSettings() => _android.invokeMethod('openControlSettings');

Future<Directory> receiveDirectory() async {
  if (Platform.isAndroid) return Directory('${(await getTemporaryDirectory()).path}/gelen');
  final downloads = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
  return Directory('${downloads.path}${Platform.pathSeparator}UzakBaglanti');
}

/// Android'de dosyayı herkesin görebildiği İndirilenler klasörüne taşır.
Future<void> publishReceivedFile(Transfer t) async {
  if (!Platform.isAndroid) return;
  t.path = await _android.invokeMethod<String>('saveToDownloads', {'path': t.path, 'name': t.name});
}
