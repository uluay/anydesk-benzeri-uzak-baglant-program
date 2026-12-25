import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'auth.dart';
import 'file_transfer.dart';
import 'signaling.dart';

enum SessionState { connecting, waitingApproval, active, closed }

/// Ekran paylaşımı ve uzaktan giriş; platforma özgü kısım.
abstract class HostPlatform {
  Future<MediaStream> startCapture();
  Future<void> stopCapture();
  void handleInput(Map<String, dynamic> event);

  /// Basılı kalan tuş ve fare düğmelerini bırakır.
  void releaseInput();
}

class _DataChannel implements MessageChannel {
  _DataChannel(this.channel);
  final RTCDataChannel channel;
  @override
  void sendText(String text) => channel.send(RTCDataChannelMessage(text));
  @override
  void sendBytes(Uint8List bytes) => channel.send(RTCDataChannelMessage.fromBinary(bytes));
}

/// Bir uzak bağlantının ortak kısmı: WebRTC, kimlik doğrulama, dosya aktarımı.
abstract class Session extends ChangeNotifier {
  Session({required this.signaling, required this.sid, required this.saveDirectory, this.onFileReceived});

  final Signaling signaling;
  final String sid;
  final Future<Directory> Function() saveDirectory;
  final Future<void> Function(Transfer)? onFileReceived;

  SessionState state = SessionState.connecting;
  String? closeReason;
  FileTransferManager? files;

  RTCPeerConnection? _pc;
  RTCDataChannel? _control;
  StreamSubscription<Map<String, dynamic>>? _signals;
  Timer? _timeout;
  Future<void> _queue = Future.value();
  final _pendingCandidates = <RTCIceCandidate>[];
  bool _hasRemote = false;
  String _offerPrint = '';
  String _answerPrint = '';
  bool _authenticated = false;

  Future<RTCPeerConnection> _createPeer(List<dynamic> iceServers) async {
    final pc = await createPeerConnection({'iceServers': iceServers, 'sdpSemantics': 'unified-plan'});
    _pc = pc;
    pc.onIceCandidate = (c) => _signal({'candidate': c.toMap()});
    pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        close('Bağlantı kurulamadı veya koptu');
      }
    };
    _signals = signaling.messages.listen((m) {
      if (m['sid'] != sid) return;
      if (m['type'] == 'bye') close('Karşı taraf bağlantıyı kapattı', false);
      if (m['type'] == 'signal') _enqueue(() => _onSignal(m['data'] as Map<String, dynamic>));
    });
    _timeout = Timer(const Duration(seconds: 75), () => close('Zaman aşımı'));
    return pc;
  }

  /// Gelen mesajlar geliş sırasıyla ve tek tek işlenir.
  void _enqueue(Future<void> Function() job) {
    _queue = _queue
        .then((_) async {
          if (state != SessionState.closed) await job();
        })
        .catchError((Object e) {
          close('Hata: $e');
        });
  }

  void _signal(Map<String, Object?> data) => signaling.send({'type': 'signal', 'sid': sid, 'data': data});

  Future<void> _onSignal(Map<String, dynamic> data);

  Future<void> _addCandidate(Map<String, dynamic> c) async {
    final candidate = RTCIceCandidate(c['candidate'], c['sdpMid'], c['sdpMLineIndex']);
    if (_hasRemote) {
      await _pc!.addCandidate(candidate);
    } else {
      _pendingCandidates.add(candidate);
    }
  }

  Future<void> _setRemote(RTCSessionDescription description) async {
    await _pc!.setRemoteDescription(description);
    _hasRemote = true;
    for (final c in _pendingCandidates) {
      await _pc!.addCandidate(c);
    }
    _pendingCandidates.clear();
  }

  void _bindControl(RTCDataChannel channel) {
    _control = channel;
    channel.onMessage = (m) {
      if (!m.isBinary) _enqueue(() => _onControl(jsonDecode(m.text) as Map<String, dynamic>));
    };
    channel.onDataChannelState = (s) {
      if (s == RTCDataChannelState.RTCDataChannelClosed) close('Karşı taraf bağlantıyı kapattı');
    };
  }

  void _bindFiles(RTCDataChannel channel) {
    final manager = FileTransferManager(
      _DataChannel(channel),
      saveDirectory,
      onChanged: _changed,
      onReceived: onFileReceived,
    );
    files = manager;
    channel.onMessage = (m) {
      // Doğrulanmamış karşı taraftan dosya kabul edilmez.
      if (!_authenticated) return;
      m.isBinary ? manager.handleBytes(m.binary) : manager.handleText(m.text);
    };
  }

  Future<void> _onControl(Map<String, dynamic> message);

  void sendControl(Map<String, Object?> message) {
    final c = _control;
    if (c != null && c.state == RTCDataChannelState.RTCDataChannelOpen) {
      c.send(RTCDataChannelMessage(jsonEncode(message)));
    }
  }

  void _activate() {
    _timeout?.cancel();
    state = SessionState.active;
    notifyListeners();
  }

  void _changed() {
    if (state != SessionState.closed) notifyListeners();
  }

  @mustCallSuper
  Future<void> close([String reason = 'Bağlantı kapatıldı', bool notifyPeer = true]) async {
    if (state == SessionState.closed) return;
    state = SessionState.closed;
    closeReason = reason;
    _authenticated = false;
    _timeout?.cancel();
    files?.close();
    notifyListeners();
    if (notifyPeer) signaling.send({'type': 'bye', 'sid': sid});
    await _signals?.cancel();
    await _pc?.close();
  }
}

/// Ekranı izleyen ve yöneten taraf.
class ControllerSession extends Session {
  ControllerSession({
    required super.signaling,
    required super.sid,
    required super.saveDirectory,
    required this.password,
    super.onFileReceived,
  });

  final String password;
  MediaStream? remoteStream;
  String? _hostNonce;
  final _nonce = newNonce();

  Future<void> start(List<dynamic> iceServers) async {
    final pc = await _createPeer(iceServers);
    pc.onTrack = (e) {
      if (e.streams.isNotEmpty) {
        remoteStream = e.streams.first;
        _changed();
      }
    };
    _bindControl(await pc.createDataChannel('control', RTCDataChannelInit()));
    _bindFiles(await pc.createDataChannel('files', RTCDataChannelInit()));
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    _offerPrint = fingerprintOf(offer.sdp!);
    _signal({'sdp': offer.sdp, 'type': offer.type});
  }

  @override
  Future<void> _onSignal(Map<String, dynamic> data) async {
    if (data['candidate'] != null) return _addCandidate(data['candidate']);
    if (data['type'] == 'answer' && !_hasRemote) {
      _answerPrint = fingerprintOf(data['sdp']);
      await _setRemote(RTCSessionDescription(data['sdp'], 'answer'));
    }
  }

  String _proof(String role) => authProof(
    password: password,
    role: role,
    hostNonce: _hostNonce!,
    controllerNonce: _nonce,
    offerFingerprint: _offerPrint,
    answerFingerprint: _answerPrint,
  );

  @override
  Future<void> _onControl(Map<String, dynamic> m) async {
    switch (m['t']) {
      case 'challenge':
        _hostNonce = m['nonce'] as String;
        sendControl({'t': 'auth', 'nonce': _nonce, 'proof': _proof('controller')});
        state = SessionState.waitingApproval;
        notifyListeners();
      case 'auth-ok':
        if (_hostNonce == null || !constantTimeEquals(m['proof'] as String, _proof('host'))) {
          return close('Karşı cihaz doğrulanamadı');
        }
        _authenticated = true;
        // Ekran görüntüsü için ikinci pazarlık, doğrulanmış kanal üzerinden.
        await _pc!.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
        );
        final offer = await _pc!.createOffer();
        await _pc!.setLocalDescription(offer);
        sendControl({'t': 'offer', 'sdp': offer.sdp});
      case 'answer':
        if (!_authenticated) return;
        await _pc!.setRemoteDescription(RTCSessionDescription(m['sdp'], 'answer'));
        _activate();
      case 'denied':
        await close(m['reason'] as String);
    }
  }

  void sendInput(Map<String, Object?> event) {
    if (state == SessionState.active) sendControl({'t': 'input', ...event});
  }
}

/// Ekranı paylaşılan taraf. Her bağlantı parola VE kullanıcı onayı ister.
class HostSession extends Session {
  HostSession({
    required super.signaling,
    required super.sid,
    required super.saveDirectory,
    required this.peerId,
    required this.password,
    required this.platform,
    required this.askApproval,
    required this.onAuthFailed,
    super.onFileReceived,
  });

  final String peerId;
  final String password;
  final HostPlatform platform;
  final Future<bool> Function(String peerId) askApproval;
  final VoidCallback onAuthFailed;

  final _nonce = newNonce();
  MediaStream? _capture;
  bool _authStarted = false;

  Future<void> start(List<dynamic> iceServers) async {
    final pc = await _createPeer(iceServers);
    pc.onDataChannel = (channel) {
      if (channel.label == 'control') {
        _bindControl(channel);
        sendControl({'t': 'challenge', 'nonce': _nonce});
      } else if (channel.label == 'files') {
        _bindFiles(channel);
      }
    };
  }

  @override
  Future<void> _onSignal(Map<String, dynamic> data) async {
    if (data['candidate'] != null) return _addCandidate(data['candidate']);
    if (data['type'] == 'offer' && !_hasRemote) {
      _offerPrint = fingerprintOf(data['sdp']);
      await _setRemote(RTCSessionDescription(data['sdp'], 'offer'));
      final answer = await _pc!.createAnswer();
      await _pc!.setLocalDescription(answer);
      _answerPrint = fingerprintOf(answer.sdp!);
      _signal({'sdp': answer.sdp, 'type': answer.type});
    }
  }

  @override
  Future<void> _onControl(Map<String, dynamic> m) async {
    switch (m['t']) {
      case 'auth':
        if (_authStarted) return;
        _authStarted = true;
        String proof(String role) => authProof(
          password: password,
          role: role,
          hostNonce: _nonce,
          controllerNonce: m['nonce'] as String,
          offerFingerprint: _offerPrint,
          answerFingerprint: _answerPrint,
        );
        if (!constantTimeEquals(m['proof'] as String, proof('controller'))) {
          onAuthFailed();
          return _deny('Parola yanlış');
        }
        state = SessionState.waitingApproval;
        notifyListeners();
        // Onay beklerken kuyruk tıkanmasın.
        unawaited(
          askApproval(peerId).then(
            (ok) => _enqueue(() async {
              if (!ok) return _deny('Bağlantı reddedildi');
              try {
                _capture = await platform.startCapture();
              } catch (e) {
                return _deny('Ekran paylaşılamadı: $e');
              }
              if (state == SessionState.closed) return _stopCapture();
              _authenticated = true;
              sendControl({'t': 'auth-ok', 'proof': proof('host')});
            }),
          ),
        );
      case 'offer':
        if (!_authenticated || _capture == null) return;
        await _pc!.setRemoteDescription(RTCSessionDescription(m['sdp'], 'offer'));
        for (final track in _capture!.getVideoTracks()) {
          await _pc!.addTrack(track, _capture!);
        }
        final answer = await _pc!.createAnswer();
        await _pc!.setLocalDescription(answer);
        // Kodlayıcı ayarları ancak pazarlık bittikten sonra kalıcı olur.
        // addTrack'in döndürdüğü nesne eskimiş olabilir; güncelini al.
        for (final sender in await _pc!.getSenders()) {
          if (sender.track?.kind == 'video') await _keepSharp(sender);
        }
        sendControl({'t': 'answer', 'sdp': answer.sdp});
        _activate();
      case 'input':
        if (_authenticated) platform.handleInput(m);
    }
  }

  /// Ağ yavaşlarsa kare hızı düşsün ama çözünürlük (yazıların okunurluğu) kalsın.
  Future<void> _keepSharp(RTCRtpSender sender) => sender.setParameters(
    RTCRtpParameters(
      transactionId: sender.parameters.transactionId,
      // Boş bırakılır: eklentinin geri yolladığı sıfır değerli ayarlar reddediliyor.
      encodings: [],
      degradationPreference: RTCDegradationPreference.MAINTAIN_RESOLUTION,
    ),
  );

  Future<void> _deny(String reason) async {
    sendControl({'t': 'denied', 'reason': reason});
    // Mesajın yola çıkması için kısa bir süre tanı.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await close(reason);
  }

  Future<void> _stopCapture() async {
    final capture = _capture;
    _capture = null;
    if (capture == null) return;
    for (final track in capture.getTracks()) {
      await track.stop();
    }
    await capture.dispose();
    await platform.stopCapture();
  }

  @override
  Future<void> close([String reason = 'Bağlantı kapatıldı', bool notifyPeer = true]) async {
    if (state == SessionState.closed) return;
    platform.releaseInput();
    await super.close(reason, notifyPeer);
    await _stopCapture();
  }
}
