import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../core/session.dart';
import 'files_panel.dart';
import 'keys.dart';

class RemotePage extends StatefulWidget {
  const RemotePage({super.key, required this.session});
  final ControllerSession session;

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  final _renderer = RTCVideoRenderer();
  final _focus = FocusNode();
  // Android yazılım klavyesi: boşluk dolgusu silme tuşunu algılamayı sağlar.
  static const _pad = '    ';
  final _typing = TextEditingController(text: _pad);
  final _typingFocus = FocusNode();
  bool _ready = false;
  bool _rightClick = false;
  int _button = 0;

  ControllerSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _renderer.initialize().then((_) {
      _renderer.onResize = () => setState(() {});
      _ready = true;
      _update();
    });
    _session.addListener(_update);
  }

  void _update() {
    if (!mounted) return;
    if (_session.state == SessionState.closed) {
      _session.removeListener(_update);
      // Üstte açık panel varsa onu da kapatır.
      final navigator = Navigator.of(context);
      navigator.popUntil((r) => r.isFirst);
      return;
    }
    if (_ready && _renderer.srcObject != _session.remoteStream) _renderer.srcObject = _session.remoteStream;
    setState(() {});
  }

  void _pointer(String kind, Offset p, Size size) => _session.sendInput({
    'k': kind,
    'x': (p.dx / size.width).clamp(0.0, 1.0),
    'y': (p.dy / size.height).clamp(0.0, 1.0),
    if (kind != 'move') 'b': _button,
  });

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (_typingFocus.hasFocus) return KeyEventResult.ignored;
    final down = event is! KeyUpEvent;
    final keyboard = HardwareKeyboard.instance;
    final shortcut = keyboard.isControlPressed || keyboard.isAltPressed || keyboard.isMetaPressed;
    final character = event.character;
    // Yazılabilir karakterler metin olarak gider: klavye düzeni farkı sorun olmaz.
    // AltGr (Türkçe Q'da @, { vb.) Ctrl+Alt olarak görünür ama karakter üretir.
    final altGr = keyboard.isControlPressed && keyboard.isAltPressed;
    if (down &&
        character != null &&
        character.codeUnitAt(0) >= 0x20 &&
        character.codeUnitAt(0) != 0x7F &&
        (!shortcut || altGr)) {
      if (altGr) {
        _session.sendInput({'k': 'key', 'vk': 0xA2, 'down': false});
        _session.sendInput({'k': 'key', 'vk': 0xA5, 'down': false});
      }
      _session.sendInput({'k': 'text', 's': character});
      return KeyEventResult.handled;
    }
    final vk = virtualKeys[event.logicalKey];
    if (vk == null) return KeyEventResult.ignored;
    // Metin olarak gönderilen harfin bırakma olayını yollama.
    final printable = event.logicalKey.keyId < 0x80 && !shortcut;
    if (!printable) _session.sendInput({'k': 'key', 'vk': vk, 'down': down});
    return KeyEventResult.handled;
  }

  void _typed(String value) {
    if (value.length < _pad.length) {
      for (var i = value.length; i < _pad.length; i++) {
        _tap(0x08);
      }
    } else if (value.length > _pad.length) {
      final text = value.substring(_pad.length);
      text == '\n' ? _tap(0x0D) : _session.sendInput({'k': 'text', 's': text});
    }
    _typing.value = const TextEditingValue(
      text: _pad,
      selection: TextSelection.collapsed(offset: _pad.length),
    );
  }

  void _tap(int vk) {
    _session.sendInput({'k': 'key', 'vk': vk, 'down': true});
    _session.sendInput({'k': 'key', 'vk': vk, 'down': false});
  }

  void _showFiles() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: FilesPanel(session: _session),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _session.removeListener(_update);
    _renderer.srcObject = null;
    _renderer.dispose();
    _focus.dispose();
    _typing.dispose();
    _typingFocus.dispose();
    super.dispose();
  }

  Widget _video() {
    if (_session.state != SessionState.active || _renderer.videoWidth == 0) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(switch (_session.state) {
            SessionState.waitingApproval => 'Karşı tarafın onayı bekleniyor…',
            SessionState.active => 'Görüntü bekleniyor…',
            _ => 'Bağlanılıyor…',
          }, style: const TextStyle(color: Colors.white)),
          // Görüntü boyutu ancak bir RTCVideoView bağlıyken bildirilebilir.
          if (_ready) SizedBox(width: 1, height: 1, child: RTCVideoView(_renderer)),
        ],
      );
    }
    return AspectRatio(
      aspectRatio: _renderer.videoWidth / _renderer.videoHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          return Listener(
            onPointerDown: (e) {
              _focus.requestFocus();
              _button = switch (e.buttons) {
                kSecondaryMouseButton => 1,
                kMiddleMouseButton => 2,
                _ => _rightClick ? 1 : 0,
              };
              _pointer('down', e.localPosition, size);
            },
            onPointerMove: (e) => _pointer('move', e.localPosition, size),
            onPointerHover: (e) => _pointer('move', e.localPosition, size),
            onPointerUp: (e) => _pointer('up', e.localPosition, size),
            onPointerCancel: (e) => _pointer('up', e.localPosition, size),
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) {
                _session.sendInput({'k': 'scroll', 'dx': e.scrollDelta.dx, 'dy': e.scrollDelta.dy});
              }
            },
            child: RTCVideoView(_renderer),
          );
        },
      ),
    );
  }

  Widget _tool(IconData icon, String tooltip, VoidCallback onPressed, {bool selected = false}) => IconButton(
    tooltip: tooltip,
    isSelected: selected,
    color: selected ? Colors.amber : Colors.white,
    icon: Icon(icon),
    onPressed: onPressed,
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: SafeArea(
      child: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _tool(Icons.close, 'Bağlantıyı kes', () => Navigator.pop(context)),
                _tool(Icons.folder, 'Dosyalar', _showFiles),
                _tool(Icons.keyboard, 'Klavye', () {
                  _typingFocus.hasFocus ? _focus.requestFocus() : _typingFocus.requestFocus();
                }),
                _tool(
                  Icons.ads_click,
                  'Sağ tık modu',
                  () => setState(() => _rightClick = !_rightClick),
                  selected: _rightClick,
                ),
                _tool(
                  Icons.keyboard_arrow_up,
                  'Yukarı kaydır',
                  () => _session.sendInput({'k': 'scroll', 'dx': 0, 'dy': -240}),
                ),
                _tool(
                  Icons.keyboard_arrow_down,
                  'Aşağı kaydır',
                  () => _session.sendInput({'k': 'scroll', 'dx': 0, 'dy': 240}),
                ),
                _tool(Icons.arrow_back, 'Geri', () => _session.sendInput({'k': 'global', 'a': 'back'})),
                _tool(Icons.home, 'Ana ekran', () => _session.sendInput({'k': 'global', 'a': 'home'})),
                _tool(Icons.apps, 'Son uygulamalar', () => _session.sendInput({'k': 'global', 'a': 'recents'})),
              ],
            ),
          ),
          Expanded(
            child: Focus(
              focusNode: _focus,
              autofocus: true,
              onKeyEvent: _key,
              child: Center(child: _video()),
            ),
          ),
          // Görünmez yazı alanı, yalnızca yazılım klavyesini açmak için.
          SizedBox(
            height: 1,
            child: Opacity(
              opacity: 0,
              child: TextField(
                controller: _typing,
                focusNode: _typingFocus,
                maxLines: null,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: _typed,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
