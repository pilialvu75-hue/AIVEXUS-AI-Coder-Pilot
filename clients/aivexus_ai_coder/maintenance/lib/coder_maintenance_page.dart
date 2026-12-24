import 'package:flutter/material.dart';
import 'coder_local_diagnostics.dart';
import 'coder_installed_version.dart';

/// Future isolated route for the native AI Coder shell. The user can read
/// the actual local diagnostic projection. A release channel has not yet
/// been authorized, so this page never pretends that an update was checked.
class CoderMaintenancePage extends StatefulWidget {
  const CoderMaintenancePage({super.key, required this.diagnostics,
    this.startupElapsedMs, this.readInstalledVersion});
  final CoderLocalDiagnostics diagnostics;
  final int? startupElapsedMs;
  final Future<CoderInstalledVersion?> Function()? readInstalledVersion;

  @override
  State<CoderMaintenancePage> createState() => _CoderMaintenancePageState();
}

class _CoderMaintenancePageState extends State<CoderMaintenancePage> {
  String? _preview;
  bool _busy = false;
  bool _failed = false;
  late final Future<CoderInstalledVersion?> _installed;

  @override
  void initState() {
    super.initState();
    // Read only the local native metadata when the maintenance route opens.
    // No network, updater commissioning, or diagnostic capture here.
    _installed = Future<CoderInstalledVersion?>.sync(
      widget.readInstalledVersion ?? CoderInstalledVersion.read);
  }

  Future<void> _setCapture(bool enabled) async {
    if (_busy) return;
    setState(() { _busy = true; _failed = false; });
    try {
      if (enabled) {
        await widget.diagnostics.enableCapture(
          confirmed: true, startupElapsedMs: widget.startupElapsedMs,
        );
      } else {
        widget.diagnostics.disableCapture();
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _read() async {
    if (_busy) return;
    setState(() { _busy = true; _failed = false; });
    try {
      final result = await widget.diagnostics.localPreview();
      if (mounted) setState(() => _preview = result);
    } catch (_) {
      if (mounted) setState(() { _failed = true; _preview = null; });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Azzera diagnostica locale?'),
        content: const Text('Cancella soltanto il registro tecnico di questa app.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annulla')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Cancella')),
        ],
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    setState(() { _busy = true; _failed = false; });
    try {
      await widget.diagnostics.clear(confirmed: true);
      if (mounted) setState(() => _preview = null);
    } catch (_) {
      if (mounted) setState(() { _failed = true; _preview = null; });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Aggiorna e diagnostica')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      const Text('Aggiorna', style: TextStyle(fontWeight: FontWeight.bold)),
      FutureBuilder<CoderInstalledVersion?>(
        future: _installed,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Text('Lettura della versione installata…');
          }
          final installed = snapshot.data;
          return Text(installed == null
            ? 'Versione installata non disponibile'
            : 'Versione installata: ${installed.label}');
        },
      ),
      const Text('Canale beta non ancora abilitato. Nessuna verifica online effettuata.'),
      const SizedBox(height: 16),
      const FilledButton(onPressed: null, child: Text('Controlla aggiornamenti')),
      const Divider(),
      const Text('Diagnostica locale', style: TextStyle(fontWeight: FontWeight.bold)),
      const Text('Solo eventi tecnici filtrati. Nessun invio al repository pubblico.'),
      SwitchListTile(
        title: const Text('Attiva diagnostica locale per questa sessione'),
        subtitle: const Text('Registra avvio e ritorno in primo piano. Nessun testo delle conversazioni. Si disattiva chiudendo l’app.'),
        value: widget.diagnostics.captureEnabled,
        onChanged: _busy ? null : _setCapture,
      ),
      OutlinedButton(onPressed: _busy ? null : _read, child: const Text('Mostra registro locale')),
      OutlinedButton(onPressed: _busy ? null : _clear, child: const Text('Azzera registro locale')),
      if (_busy) const LinearProgressIndicator(),
      if (_failed) const Text('Registro non disponibile. Riprova.'),
      if (_preview != null) SelectableText(_preview!),
    ]),
  );
}
