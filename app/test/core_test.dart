import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:uzak_baglanti/core/auth.dart';
import 'package:uzak_baglanti/core/file_transfer.dart';

/// İki yöneticiyi bellekte birbirine bağlar.
class Pipe implements MessageChannel {
  late FileTransferManager peer;
  Uint8List Function(Uint8List) tamper = (b) => b;
  @override
  void sendText(String text) => Future(() => peer.handleText(text));
  @override
  void sendBytes(Uint8List bytes) {
    final copy = tamper(Uint8List.fromList(bytes));
    Future(() => peer.handleBytes(copy));
  }
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 2000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue);
}

void main() {
  late Directory tmp;
  late Pipe aOut, bOut;
  late FileTransferManager a, b;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ft');
    aOut = Pipe();
    bOut = Pipe();
    a = FileTransferManager(aOut, () async => Directory('${tmp.path}/a'));
    b = FileTransferManager(bOut, () async => Directory('${tmp.path}/b'));
    aOut.peer = b;
    bOut.peer = a;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File make(String name, int size) {
    final r = Random(size);
    return File('${tmp.path}/$name')..writeAsBytesSync(List.generate(size, (_) => r.nextInt(256)));
  }

  test('iki yönde büyük, küçük ve boş dosyalar bozulmadan gider', () async {
    final big = make('büyük dosya.bin', 5 * 1024 * 1024 + 7);
    final empty = make('boş.txt', 0);
    final back = make('geri.bin', 300000);
    await Future.wait([a.send(big), a.send(empty), b.send(back)]);
    await b.idle;
    expect(File('${tmp.path}/b/büyük dosya.bin').readAsBytesSync(), big.readAsBytesSync());
    expect(File('${tmp.path}/b/boş.txt').lengthSync(), 0);
    expect(File('${tmp.path}/a/geri.bin').readAsBytesSync(), back.readAsBytesSync());
    expect([...a.transfers, ...b.transfers].map((t) => t.error), everyElement(isNull));
  });

  test('aynı adlı dosya üzerine yazılmaz', () async {
    final f = make('x.txt', 10);
    await a.send(f);
    await a.send(f);
    expect(File('${tmp.path}/b/x.txt').existsSync(), isTrue);
    expect(File('${tmp.path}/b/x (1).txt').existsSync(), isTrue);
  });

  test('yolda bozulan dosya reddedilir ve silinir', () async {
    aOut.tamper = (bytes) => bytes..[0] ^= 1;
    await a.send(make('z.bin', 1000));
    expect(a.transfers.single.error, isNotNull);
    expect(Directory('${tmp.path}/b').listSync(), isEmpty);
  });

  test('iptal edilince yarım dosya kalmaz, sıradaki dosya gider', () async {
    final big = a.send(make('iptal.bin', 8 * 1024 * 1024));
    final next = a.send(make('sonraki.bin', 100));
    await until(() => b.transfers.isNotEmpty && b.transfers.first.done > 0);
    a.cancel(a.transfers.first);
    await Future.wait([big, next]);
    await b.idle;
    expect(Directory('${tmp.path}/b').listSync().map((e) => e.uri.pathSegments.last), ['sonraki.bin']);
  });

  test('karşıdan gelen ad klasör dışına çıkamaz', () {
    expect(safeFileName('../../etc/passwd'), 'passwd');
    expect(safeFileName(r'C:\Windows\x.dll'), 'x.dll');
    expect(safeFileName('..'), 'dosya');
    expect(safeFileName('CON.txt'), '_CON.txt');
    expect(safeFileName('a:b?.txt'), 'a_b_.txt');
  });

  test('parola kanıtı role, parolaya ve parmak izine bağlı', () {
    String p({String password = 'abc', String role = 'host', String fp = 'x'}) => authProof(
      password: password,
      role: role,
      hostNonce: '1',
      controllerNonce: '2',
      offerFingerprint: fp,
      answerFingerprint: 'y',
      iterations: 10,
    );
    expect(p(), p());
    expect({p(), p(password: 'abd'), p(role: 'controller'), p(fp: 'z')}.length, 4);
    expect(fingerprintOf('v=0\r\na=fingerprint:sha-256 AB:CD\r\nm=x\r\n'), 'sha-256 ab:cd');
    expect(() => fingerprintOf('v=0'), throwsFormatException);
  });
}
