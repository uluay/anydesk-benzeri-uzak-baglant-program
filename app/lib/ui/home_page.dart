import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/auth.dart';
import '../core/session.dart';
import '../core/signaling.dart';
import '../platform/platform.dart';
import '../platform/settings.dart';
import 'files_panel.dart';
import 'remote_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  Settings? _settings;
  Signaling? _signaling;
  StreamSubscription<Map<String, dynamic>>? _messages;
  HostSession? _host;
  List<dynamic> _iceServers = [];
  String _password = newPassword();
  int _failures = 0;
  bool _controlEnabled = true;
  Completer<Map<String, dynamic>>? _connecting;
  final _peerId = TextEditingController();
  final _peerPassword = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Settings.load().then((s) {
      _settings = s;
      _connectServer();
    });
    _checkControl();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkControl();
  }

  Future<void> _checkControl() async {
    final enabled = await isControlEnabled();
    if (mounted) setState(() => _controlEnabled = enabled);
  }

  Future<void> _connectServer() async {
    await _messages?.cancel();
    await _signaling?.close();
    final url = Uri.tryParse(_settings!.serverUrl);
    if (url == null || !(url.isScheme('ws') || url.isScheme('wss'))) {
      return _snack('Sunucu adresi ws:// veya wss:// ile başlamalı');
    }
    final signaling = _signaling = Signaling(url, _settings!.secret);
    _messages = signaling.messages.listen(_onMessage);
    setState(() {});
    await signaling.connect();
  }

  void _onMessage(Map<String, dynamic> m) {
    switch (m['type']) {
      case 'registered':
        _iceServers = m['iceServers'] as List;
      case 'incoming':
        _incoming(m);
      case 'connected':
      case 'error':
        _connecting?.complete(m);
        _connecting = null;
    }
    if (mounted) setState(() {});
  }

  Future<void> _incoming(Map<String, dynamic> m) async {
    final sid = m['sid'] as String;
    if (_host != null) {
      _signaling!.send({'type': 'bye', 'sid': sid});
      return;
    }
    final host = HostSession(
      signaling: _signaling!,
      sid: sid,
      peerId: m['from'] as String,
      password: _password,
      platform: DeviceHost(),
      saveDirectory: receiveDirectory,
      onFileReceived: publishReceivedFile,
      askApproval: _askApproval,
      onAuthFailed: () {
        // Üç yanlış denemede parolayı değiştir.
        if (++_failures >= 3) {
          _failures = 0;
          setState(() => _password = newPassword());
        }
      },
    );
    _host = host;
    host.addListener(() {
      if (!mounted) return;
      setState(() {
        if (host.state == SessionState.closed && identical(_host, host)) _host = null;
      });
    });
    await host.start(m['iceServers'] as List);
  }

  Future<bool> _askApproval(String peerId) async {
    if (!mounted) return false;
    final session = _host;
    var open = true;
    BuildContext? dialog;
    void dismissIfClosed() {
      if (open && session?.state == SessionState.closed && dialog != null) Navigator.pop(dialog!, false);
    }

    session?.addListener(dismissIfClosed);
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        dialog = context;
        return AlertDialog(
          title: const Text('Bağlantı isteği'),
          content: Text(
            '${_formatId(peerId)} numaralı cihaz ekranınızı görmek, cihazınızı yönetmek '
            've dosya göndermek istiyor.\n\nYalnızca tanıdığınız ve beklediğiniz birine izin verin.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Reddet')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('İzin ver')),
          ],
        );
      },
    );
    open = false;
    session?.removeListener(dismissIfClosed);
    return ok ?? false;
  }

  Future<void> _connect() async {
    final to = _peerId.text.replaceAll(RegExp(r'\s'), '');
    final password = _peerPassword.text.trim().toLowerCase();
    if (to.length != 9 || password.isEmpty) return _snack('9 haneli ID ve parolayı girin');
    if (_signaling?.id == null) return _snack('Sunucuya bağlı değil');
    if (_connecting != null) return;
    final reply = _connecting = Completer();
    _signaling!.send({'type': 'connect', 'to': to});
    final m = await reply.future.timeout(const Duration(seconds: 10), onTimeout: () => {'code': 'timeout'});
    _connecting = null;
    if (!mounted) return;
    if (m['type'] != 'connected') {
      return _snack(switch (m['code']) {
        'offline' => 'Bu ID şu anda çevrimdışı',
        'rate-limit' => 'Çok fazla deneme. Bir dakika bekleyin',
        _ => 'Sunucudan yanıt yok',
      });
    }
    final session = ControllerSession(
      signaling: _signaling!,
      sid: m['sid'] as String,
      password: password,
      saveDirectory: receiveDirectory,
      onFileReceived: publishReceivedFile,
    );
    unawaited(session.start(m['iceServers'] as List? ?? _iceServers));
    _peerPassword.clear();
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => RemotePage(session: session)));
    if (session.state == SessionState.closed && session.closeReason != null) _snack(session.closeReason!);
    await session.close();
  }

  void _snack(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _formatId(String id) => id.replaceAllMapped(RegExp(r'(\d{3})(?=\d)'), (m) => '${m[1]} ');

  Future<void> _editServer() async {
    final controller = TextEditingController(text: _settings!.serverUrl);
    final url = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sunucu adresi'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'wss://ornek.com'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Kaydet')),
        ],
      ),
    );
    if (url == null || url.isEmpty) return;
    await _host?.close();
    _settings!.serverUrl = url;
    await _settings!.save();
    await _connectServer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _messages?.cancel();
    _host?.close();
    _signaling?.close();
    _peerId.dispose();
    _peerPassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final id = _signaling?.id;
    final host = _host;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Uzak Bağlantı'),
        actions: [
          IconButton(
            tooltip: 'Sunucu ayarı',
            icon: const Icon(Icons.settings),
            onPressed: _settings == null ? null : _editServer,
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (host != null && host.state == SessionState.active)
                Card(
                  color: theme.colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.screen_share),
                          title: Text('${_formatId(host.peerId)} bağlı'),
                          subtitle: const Text('Ekranınız paylaşılıyor'),
                          trailing: FilledButton(onPressed: host.close, child: const Text('Kes')),
                        ),
                        FilesPanel(session: host),
                      ],
                    ),
                  ),
                ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Bu cihaz', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 8),
                      if (id == null)
                        const Text('Sunucuya bağlanılıyor…')
                      else ...[
                        SelectableText(_formatId(id), style: theme.textTheme.headlineMedium),
                        Row(
                          children: [
                            const Text('Parola: '),
                            SelectableText(_password, style: theme.textTheme.titleLarge),
                            IconButton(
                              tooltip: 'Kopyala',
                              icon: const Icon(Icons.copy),
                              onPressed: () => Clipboard.setData(ClipboardData(text: '$id $_password')),
                            ),
                            IconButton(
                              tooltip: 'Yeni parola',
                              icon: const Icon(Icons.refresh),
                              onPressed: () => setState(() => _password = newPassword()),
                            ),
                          ],
                        ),
                      ],
                      if (Platform.isAndroid && !_controlEnabled) ...[
                        const Text('Uzaktan dokunma kapalı: karşı taraf ekranı görebilir ama kontrol edemez.'),
                        TextButton(onPressed: openControlSettings, child: const Text('Erişilebilirlik ayarını aç')),
                      ],
                    ],
                  ),
                ),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Uzak cihaza bağlan', style: theme.textTheme.titleMedium),
                      TextField(
                        controller: _peerId,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Karşı cihazın ID\'si'),
                      ),
                      TextField(
                        controller: _peerPassword,
                        autocorrect: false,
                        onSubmitted: (_) => _connect(),
                        decoration: const InputDecoration(labelText: 'Parola'),
                      ),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _connect, child: const Text('Bağlan')),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
