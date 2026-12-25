import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/session.dart';

class FilesPanel extends StatelessWidget {
  const FilesPanel({super.key, required this.session});
  final Session session;

  Future<void> _pick() async {
    for (final file in await FilePicker.pickFiles()) {
      final path = file.path;
      if (path != null && session.state == SessionState.active) {
        session.files?.send(File(path), name: file.name);
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final transfers = session.files?.transfers.reversed.toList() ?? [];
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton.icon(
            onPressed: session.state == SessionState.active ? _pick : null,
            icon: const Icon(Icons.upload_file),
            label: const Text('Dosya gönder'),
          ),
          for (final t in transfers.take(20))
            ListTile(
              dense: true,
              leading: Icon(t.incoming ? Icons.download : Icons.upload),
              title: Text(t.name, overflow: TextOverflow.ellipsis),
              subtitle: t.finished
                  ? Text(t.error ?? (t.incoming ? 'Alındı: ${t.path}' : 'Gönderildi'))
                  : LinearProgressIndicator(value: t.size == 0 ? null : t.done / t.size),
              trailing: t.finished
                  ? null
                  : IconButton(icon: const Icon(Icons.close), onPressed: () => session.files!.cancel(t)),
            ),
        ],
      );
    },
  );
}
