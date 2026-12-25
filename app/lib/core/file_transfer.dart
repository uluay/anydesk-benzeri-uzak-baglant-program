import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Güvenilir ve sıralı bir kanal (WebRTC veri kanalı veya testte bellek).
abstract class MessageChannel {
  void sendText(String text);
  void sendBytes(Uint8List bytes);
}

class Transfer {
  Transfer(this.id, this.name, this.size, {required this.incoming});
  final int id;
  final String name;
  final int size;
  final bool incoming;
  int done = 0;
  String? error;
  bool finished = false;
  String? path;
}

const chunkSize = 16 * 1024;
const _ackEvery = 256 * 1024;
const _window = 2 * 1024 * 1024;

/// Karşı taraftan gelen adı güvenli bir dosya adına çevirir.
String safeFileName(String name) {
  var n = name.split(RegExp(r'[/\\]')).last;
  n = n.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_').replaceAll(RegExp(r'[. ]+$'), '');
  if (n.length > 150) n = n.substring(n.length - 150);
  if (RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\.|$)', caseSensitive: false).hasMatch(n)) n = '_$n';
  return n.isEmpty || n == '.' || n == '..' ? 'dosya' : n;
}

File uniqueFile(Directory dir, String name) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  var file = File('${dir.path}${Platform.pathSeparator}$name');
  for (var i = 1; file.existsSync() || File('${file.path}.part').existsSync(); i++) {
    file = File('${dir.path}${Platform.pathSeparator}$stem ($i)$ext');
  }
  return file;
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

class _Incoming {
  _Incoming(this.info, this.target) : out = File('${target.path}.part').openSync(mode: FileMode.write) {
    hash = sha256.startChunkedConversion(digest);
  }
  final Transfer info;
  final File target;
  final RandomAccessFile out;
  final digest = _DigestSink();
  late final ByteConversionSink hash;
  int acked = 0;

  void discard() {
    out.closeSync();
    final part = File('${target.path}.part');
    if (part.existsSync()) part.deleteSync();
  }
}

/// İki yönlü dosya aktarımı. Her yönde aynı anda tek dosya gider, gerisi sırada bekler.
class FileTransferManager {
  FileTransferManager(this.channel, this.saveDirectory, {this.onChanged, this.onReceived});

  final MessageChannel channel;
  final Future<Directory> Function() saveDirectory;
  final void Function()? onChanged;
  final Future<void> Function(Transfer)? onReceived;

  final transfers = <Transfer>[];
  Future<void> _sendQueue = Future.value();
  Future<void> _receiveQueue = Future.value();
  _Incoming? _incoming;
  Transfer? _outgoing;
  int _acked = 0;
  Completer<void>? _progress;
  int _nextId = 1;
  bool _closed = false;

  Future<void> send(File file, {String? name}) {
    final info = Transfer(_nextId++, safeFileName(name ?? file.path), file.lengthSync(), incoming: false)
      ..path = file.path;
    transfers.add(info);
    onChanged?.call();
    return _sendQueue = _sendQueue.then((_) => _send(file, info));
  }

  Future<void> _send(File file, Transfer info) async {
    if (_closed || info.finished) return;
    _outgoing = info;
    _acked = 0;
    RandomAccessFile? input;
    try {
      input = await file.open();
      final digest = _DigestSink();
      final hash = sha256.startChunkedConversion(digest);
      _json({'t': 'begin', 'id': info.id, 'name': info.name, 'size': info.size});
      while (info.done < info.size) {
        while (info.done - _acked >= _window && !info.finished) {
          await _waitForPeer();
        }
        if (info.finished) return; // iptal veya karşı tarafta hata
        final left = info.size - info.done;
        final bytes = await input.read(left < chunkSize ? left : chunkSize);
        if (bytes.isEmpty) throw const FileSystemException('Dosya aktarım sırasında kısaldı');
        if (info.finished) return;
        hash.add(bytes);
        channel.sendBytes(bytes);
        info.done += bytes.length;
        onChanged?.call();
      }
      hash.close();
      _json({'t': 'end', 'id': info.id, 'sha256': '${digest.value}'});
      while (!info.finished) {
        await _waitForPeer();
      }
    } catch (e) {
      _finish(info, '$e');
      if (!_closed) _json({'t': 'cancel', 'id': info.id});
    } finally {
      await input?.close();
      _outgoing = null;
    }
  }

  Future<void> _waitForPeer() => (_progress = Completer<void>()).future;

  void _wake() {
    final p = _progress;
    _progress = null;
    p?.complete();
  }

  void cancel(Transfer t) {
    if (t.finished) return;
    if (t.incoming) {
      _incoming?.discard();
      _incoming = null;
      _json({'t': 'fail', 'id': t.id, 'error': 'İptal edildi'});
    } else if (identical(t, _outgoing)) {
      _json({'t': 'cancel', 'id': t.id});
    }
    _finish(t, 'İptal edildi');
    _wake();
  }

  void handleText(String text) {
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    switch (m['t']) {
      case 'ack':
        if (m['id'] == _outgoing?.id) _acked = m['bytes'] as int;
        _wake();
      case 'done':
      case 'fail':
        final t = _outgoing;
        if (t != null && m['id'] == t.id) _finish(t, m['t'] == 'fail' ? '${m['error']}' : null);
        _wake();
      default:
        // begin/end/cancel ikili parçalarla aynı sırada işlenmeli.
        _enqueue(() => _receiveControl(m));
    }
  }

  void handleBytes(Uint8List bytes) => _enqueue(() async => _receiveChunk(bytes));

  /// Testler için: gelen her şey diske yazılana kadar bekler.
  Future<void> get idle => _receiveQueue;

  void _enqueue(Future<void> Function() job) {
    _receiveQueue = _receiveQueue
        .then((_) async {
          if (!_closed) await job();
        })
        .catchError((Object e) => _abortIncoming('$e'));
  }

  Future<void> _receiveControl(Map<String, dynamic> m) async {
    switch (m['t']) {
      case 'begin':
        _abortIncoming('Yeni dosya başladı');
        final id = m['id'] as int;
        try {
          final dir = await saveDirectory();
          await dir.create(recursive: true);
          final target = uniqueFile(dir, safeFileName(m['name'] as String));
          final info = Transfer(id, target.uri.pathSegments.last, m['size'] as int, incoming: true);
          _incoming = _Incoming(info, target);
          transfers.add(info);
          onChanged?.call();
        } catch (e) {
          _json({'t': 'fail', 'id': id, 'error': '$e'});
        }
      case 'end':
        final r = _incoming;
        if (r == null || r.info.id != m['id']) return;
        r.hash.close();
        if (r.info.done != r.info.size || '${r.digest.value}' != m['sha256']) {
          return _abortIncoming('Dosya bozuk geldi');
        }
        _incoming = null;
        r.out.closeSync();
        File('${r.target.path}.part').renameSync(r.target.path);
        r.info.path = r.target.path;
        try {
          await onReceived?.call(r.info);
        } catch (e) {
          _finish(r.info, '$e');
          return _json({'t': 'fail', 'id': r.info.id, 'error': '$e'});
        }
        _finish(r.info, null);
        _json({'t': 'done', 'id': r.info.id});
      case 'cancel':
        if (_incoming?.info.id == m['id']) _abortIncoming('Gönderen iptal etti', notify: false);
    }
  }

  void _receiveChunk(Uint8List bytes) {
    final r = _incoming;
    if (r == null) return; // iptal edilmiş aktarımın artıkları
    if (r.info.done + bytes.length > r.info.size) return _abortIncoming('Bildirilenden büyük dosya');
    r.out.writeFromSync(bytes);
    r.hash.add(bytes);
    r.info.done += bytes.length;
    if (r.info.done - r.acked >= _ackEvery) {
      r.acked = r.info.done;
      _json({'t': 'ack', 'id': r.info.id, 'bytes': r.acked});
    }
    onChanged?.call();
  }

  void _abortIncoming(String reason, {bool notify = true}) {
    final r = _incoming;
    if (r == null) return;
    _incoming = null;
    r.discard();
    if (notify && !_closed) _json({'t': 'fail', 'id': r.info.id, 'error': reason});
    _finish(r.info, reason);
  }

  void _finish(Transfer t, String? error) {
    if (t.finished) return;
    t
      ..finished = true
      ..error = error;
    onChanged?.call();
  }

  void _json(Map<String, Object?> m) => channel.sendText(jsonEncode(m));

  void close() {
    if (_closed) return;
    _closed = true;
    _incoming?.discard();
    _incoming = null;
    for (final t in transfers) {
      _finish(t, 'Bağlantı kapandı');
    }
    _wake();
  }
}
