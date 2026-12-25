import 'dart:ffi';

import 'package:ffi/ffi.dart';

// Win32 INPUT yapıları (user32!SendInput).
final class MouseInput extends Struct {
  @Int32()
  external int dx;
  @Int32()
  external int dy;
  @Uint32()
  external int mouseData;
  @Uint32()
  external int flags;
  @Uint32()
  external int time;
  @IntPtr()
  external int extra;
}

final class KeyboardInput extends Struct {
  @Uint16()
  external int vk;
  @Uint16()
  external int scan;
  @Uint32()
  external int flags;
  @Uint32()
  external int time;
  @IntPtr()
  external int extra;
}

final class InputUnion extends Union {
  external MouseInput mouse;
  external KeyboardInput keyboard;
}

final class Input extends Struct {
  @Uint32()
  external int type;
  external InputUnion data;
}

typedef _SendInputNative = Uint32 Function(Uint32, Pointer<Input>, Int32);
typedef _SendInput = int Function(int, Pointer<Input>, int);

const _move = 0x0001, _wheel = 0x0800, _hwheel = 0x1000, _absolute = 0x8000;
const _down = [0x0002, 0x0008, 0x0020]; // sol, sağ, orta
const _up = [0x0004, 0x0010, 0x0040];
const _keyExtended = 0x1, _keyUp = 0x2, _keyUnicode = 0x4;
const _extendedKeys = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x5B};

class WindowsInput {
  late final _SendInput _sendInput = DynamicLibrary.open('user32.dll')
      .lookupFunction<_SendInputNative, _SendInput>('SendInput');

  final _heldKeys = <int>{};
  final _heldButtons = <int>{};

  void _emit(void Function(Input) fill) {
    final input = calloc<Input>();
    try {
      fill(input.ref);
      _sendInput(1, input, sizeOf<Input>());
    } finally {
      calloc.free(input);
    }
  }

  void _mouse(int flags, {int dx = 0, int dy = 0, int data = 0}) => _emit((i) {
    i.type = 0;
    i.data.mouse
      ..dx = dx
      ..dy = dy
      ..mouseData = data
      ..flags = flags;
  });

  void _keyboard(int vk, int scan, int flags) => _emit((i) {
    i.type = 1;
    i.data.keyboard
      ..vk = vk
      ..scan = scan
      ..flags = flags;
  });

  void _key(int vk, bool down) {
    down ? _heldKeys.add(vk) : _heldKeys.remove(vk);
    _keyboard(vk, 0, (down ? 0 : _keyUp) | (_extendedKeys.contains(vk) ? _keyExtended : 0));
  }

  /// x ve y, birincil ekranda 0..1 arasıdır.
  void _moveTo(num x, num y) =>
      _mouse(_move | _absolute, dx: (x.clamp(0, 1) * 65535).round(), dy: (y.clamp(0, 1) * 65535).round());

  void handle(Map<String, dynamic> e) {
    switch (e['k']) {
      case 'move':
        _moveTo(e['x'], e['y']);
      case 'down':
      case 'up':
        final button = (e['b'] as int).clamp(0, 2);
        final down = e['k'] == 'down';
        _moveTo(e['x'], e['y']);
        down ? _heldButtons.add(button) : _heldButtons.remove(button);
        _mouse(down ? _down[button] : _up[button]);
      case 'scroll':
        final dy = (e['dy'] as num).round(), dx = (e['dx'] as num).round();
        if (dy != 0) _mouse(_wheel, data: (-dy) & 0xFFFFFFFF);
        if (dx != 0) _mouse(_hwheel, data: dx & 0xFFFFFFFF);
      case 'key':
        _key(e['vk'] as int, e['down'] as bool);
      case 'text':
        for (final unit in (e['s'] as String).codeUnits) {
          _keyboard(0, unit, _keyUnicode);
          _keyboard(0, unit, _keyUnicode | _keyUp);
        }
      case 'global':
        // Android'deki Geri/Ana ekran düğmelerinin Windows karşılığı.
        final keys = switch (e['a']) {
          'home' => [0x5B],
          'back' => [0x12, 0x25],
          _ => [0x5B, 0x09],
        };
        for (final k in keys) {
          _key(k, true);
        }
        for (final k in keys.reversed) {
          _key(k, false);
        }
    }
  }

  void releaseAll() {
    for (final k in _heldKeys.toList()) {
      _key(k, false);
    }
    for (final b in _heldButtons.toList()) {
      _mouse(_up[b]);
    }
    _heldButtons.clear();
  }
}
