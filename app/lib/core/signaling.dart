import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Sinyal sunucusuna bağlantı. Koparsa kendiliğinden yeniden bağlanır.
class Signaling {
  Signaling(this.url, this.secret);
  final Uri url;
  final String secret;

  final _messages = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get messages => _messages.stream;

  WebSocketChannel? _ws;
  Timer? _retry;
  bool _closed = false;
  String? id;

  Future<void> connect() async {
    if (_closed) return;
    try {
      final ws = WebSocketChannel.connect(url);
      await ws.ready;
      if (_closed) {
        await ws.sink.close();
        return;
      }
      _ws = ws;
      ws.stream.listen(_receive, onDone: _lost, onError: (_) {});
      send({'type': 'register', 'secret': secret});
    } catch (_) {
      _lost();
    }
  }

  void _receive(dynamic raw) {
    final m = jsonDecode(raw as String) as Map<String, dynamic>;
    if (m['type'] == 'registered') id = m['id'] as String;
    _messages.add(m);
  }

  void _lost() {
    _ws = null;
    id = null;
    if (_closed) return;
    _messages.add({'type': 'offline'});
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 3), connect);
  }

  void send(Map<String, Object?> message) => _ws?.sink.add(jsonEncode(message));

  Future<void> close() async {
    _closed = true;
    _retry?.cancel();
    await _ws?.sink.close();
    await _messages.close();
  }
}
