import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:uzak_baglanti/platform/windows_input.dart';

void main() {
  test('INPUT yapısının boyutu Win32 ile aynı (64 bit)', () {
    expect(sizeOf<Input>(), 40);
  });
}
