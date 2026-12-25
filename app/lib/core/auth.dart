import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

final _random = Random.secure();

// Karışan karakterler (0/o, 1/l/i) yok.
const _alphabet = 'abcdefghjkmnpqrstuvwxyz23456789';

String newPassword([int length = 8]) =>
    List.generate(length, (_) => _alphabet[_random.nextInt(_alphabet.length)]).join();

String newNonce() => base64Encode(List.generate(32, (_) => _random.nextInt(256)));

/// SDP içindeki DTLS sertifika parmak izleri.
String fingerprintOf(String sdp) {
  final prints = RegExp(
    r'^a=fingerprint:(.+?)\s*$',
    multiLine: true,
  ).allMatches(sdp).map((m) => m.group(1)!.toLowerCase()).toSet().toList()..sort();
  if (prints.isEmpty) throw const FormatException('SDP parmak izi yok');
  return prints.join(',');
}

/// Parolayı göndermeden bildiğini kanıtlar. Kanıt iki tarafın DTLS parmak
/// izine bağlıdır; araya giren (ör. ele geçirilmiş sunucu) bunu aktaramaz.
/// Yineleme sayısı, parolayı deneme yanılmayla bulmayı pahalılaştırır.
String authProof({
  required String password,
  required String role,
  required String hostNonce,
  required String controllerNonce,
  required String offerFingerprint,
  required String answerFingerprint,
  int iterations = 50000,
}) {
  final mac = Hmac(sha256, utf8.encode(password));
  var digest = mac
      .convert(utf8.encode(jsonEncode([role, hostNonce, controllerNonce, offerFingerprint, answerFingerprint])))
      .bytes;
  for (var i = 1; i < iterations; i++) {
    digest = mac.convert(digest).bytes;
  }
  return base64Encode(digest);
}

bool constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}
