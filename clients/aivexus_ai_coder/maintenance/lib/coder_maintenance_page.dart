import 'package:flutter/material.dart';
import 'coder_local_diagnostics.dart';
import 'coder_installed_version.dart';
import 'coder_private_update.dart';

/// Future isolated route for the native AI Coder shell. The user can read
/// the actual local diagnostic projection. A release channel has not yet
/// been authorized, so this page never pretends that an update was checked.
class CoderMaintenancePage extends StatefulWidget {
  const CoderMaintenancePage({super.key, required this.diagnostics,
    this.startupElapsedMs, this.readInstalledVersion, this.updateSession});
  final CoderLocalDiagnostics diagnostics;
  final int? startupElapsedMs;
  final Future<CoderInstalledVersion?> Function()? readInstalledVersion;
  /// Null until the real owner-private feed/native signing port is commissioned.
  final CoderPrivateUpdateSession? updateSession;

  @override
  State<CoderMaintenancePage> createState() => _CoderMaintenancePageState();
}

class _CoderMaintenancePageState extends State<CoderMaintenancePage> {
  String? _preview;
  bool _busy = false;
  bool _failed = false;
  bool _updateBusy = false;
  bool? _nativeReady;
  PrivateUpdateState? _updateState;
  CoderInstalledVersion? _installedIdentity;
  late final Future<CoderInstalledVersion?> _installed;

  @override
  void initState() {
    super.initState();
    // Read only the local native metadata when the maintenance route opens.
    // No network, updater commissioning, or diagnostic capture here.
    _installed = Future<CoderInstalledVersion?>.sync(
      widget.readInstalledVersion ?? CoderInstalledVersion.read).catchError((Object _) => null).then((value) async {
        final session=widget.updateSession;
        final localReady=session!=null && await session.canCheck(value);
        if(mounted)setState((){
          _installedIdentity=value;
          _nativeReady=localReady;
        });
        return value;
      });
  }

  Future<void> _checkUpdate() async {
    final session=widget.updateSession;
    if(session==null||_updateBusy||_installedIdentity==null||_nativeReady!=true)return;
    setState(()=>_updateBusy=true);
    final state=await session.check(_installedIdentity);
    if(mounted)setState((){_updateState=state;_updateBusy=false;});
  }
  Future<void> _installUpdate() async {
    final session=widget.updateSession;
    final receipt=session?.candidate;
    if(session==null||receipt==null||_updateBusy)return;
    final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Scaricare e installare l’aggiornamento?'),
      content:Text('Versione ${receipt.version}+${receipt.manifest.versionCode}. Il sistema operativo deve confermare l’installazione. Salva prima eventuali bozze aperte.'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Annulla')),
        TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Scarica e installa')),
      ],
    ));
    if(!mounted||confirmed!=true||_updateBusy)return;
    setState(()=>_updateBusy=true);
    final state=await session.install(receipt,_installedIdentity,confirmed:true);
    if(mounted)setState((){_updateState=state;_updateBusy=false;});
  }
  String get _updateMessage => switch(_updateState) {
    null => widget.updateSession==null
      ? 'Canale beta non ancora abilitato: rilascio firmato e sorgente approvata richiesti. Nessuna verifica online effettuata.'
      : _nativeReady==null
        ? 'Verifica locale dell’identità installata…'
        : _nativeReady==false
          ? 'Firma o identità della versione installata non verificabile. Nessuna verifica online effettuata.'
          : 'Controllo manuale; nessuna verifica online effettuata.',
    PrivateUpdateState.current => 'Versione già aggiornata.',
    PrivateUpdateState.candidate => 'Aggiornamento disponibile, da verificare prima di installare.',
    PrivateUpdateState.stale => 'Aggiornamento non applicabile: versione precedente.',
    PrivateUpdateState.invalid => 'Aggiornamento non valido. Nessuna installazione.',
    PrivateUpdateState.unavailable => 'Verifica o installazione non disponibile. Riprova il controllo.',
    PrivateUpdateState.launchRequested => 'Installazione richiesta al sistema operativo; versione non ancora verificata.',
  };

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
      Text(_updateMessage),
      const SizedBox(height: 16),
      FilledButton(onPressed: widget.updateSession==null||_installedIdentity==null||_nativeReady!=true||_updateBusy
        ?null:_checkUpdate, child: const Text('Controlla aggiornamenti')),
      if(_updateState==PrivateUpdateState.candidate)
        FilledButton(onPressed:_updateBusy?null:_installUpdate,
          child:const Text('Aggiorna')),
      if(_updateBusy)const LinearProgressIndicator(),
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
