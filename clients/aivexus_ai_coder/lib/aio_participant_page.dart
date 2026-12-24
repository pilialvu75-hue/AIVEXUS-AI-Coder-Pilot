import 'package:flutter/foundation.dart';
import 'dart:math';

import 'package:flutter/material.dart';
import 'participant_bridge.dart';

/// Native Coder view. No repository/session context is auto-filled; the owner
/// chooses the exact prompt and model before pressing Send. The pairing key
/// is in memory only, never persisted or included in the conversation.
class AioParticipantPage extends StatefulWidget {
  const AioParticipantPage({super.key, this.clientFactory});

  /// Test seam only. Normal navigation never supplies a factory or key.
  final AioParticipantClient Function(String)? clientFactory;

  @override
  State<AioParticipantPage> createState() => _AioParticipantPageState();
}

class _AioParticipantPageState extends State<AioParticipantPage> {
  final _key = TextEditingController();
  final _prompt = TextEditingController();
  AioParticipantClient? _client;
  AioParticipantInstance? _paired;
  AioParticipantReceipt? _receipt;
  String? _requestId;
  String? _error;
  bool _busy = false;
  bool _connectionConfirmed = false;

  String _newId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256)
        .toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> _connect() async {
    if (_busy || _client != null) return;
    setState(() { _busy = true; _error = null; });
    AioParticipantClient? candidate;
    try {
      final key = _key.text.trim();
      candidate = widget.clientFactory?.call(key) ?? AioParticipantClient(pairingKey: key);
      _key.clear();
      final info = await candidate.instance();
      if (!mounted) {
        candidate.close();
        return;
      }
      _client = candidate;
      _paired = info;
      _connectionConfirmed = true;
    } catch (_) {
      candidate?.close();
      if (mounted) _key.clear();
      _error = 'Collegamento non disponibile. Attiva una nuova sessione in AI Orchestrator.';
    } finally {
      if (mounted) setState(() { _busy = false; });
    }
  }

  Future<void> _send() async {
    final client = _client;
    final paired = _paired;
    final model = paired?.model;
    final prompt = _prompt.text;
    if (_busy || !_connectionConfirmed || client == null || paired == null || model == null ||
        prompt.trim().isEmpty || prompt.length > paired.maxPromptChars) return;
    final id = _newId();
    setState(() {
      _busy = true;
      _error = null;
      _receipt = null;
      _requestId = id;
    });
    try {
      _receipt = await client.send(
        requestId: id, instanceId: paired.id, expectedModel: model,
        mode: 'local', prompt: prompt,
      );
    } catch (_) {
      // Unknown result may already have executed. Do not retry automatically.
      _connectionConfirmed = false;
      _error = 'Invio non confermato. Controlla lo stato prima di un nuovo invio.';
    } finally {
      if (mounted) setState(() { _busy = false; });
    }
  }

  Future<void> _check({bool cancel = false}) async {
    final client = _client;
    final id = _requestId;
    if (_busy || client == null || id == null) return;
    setState(() { _busy = true; _error = null; });
    try {
      _receipt = cancel ? await client.cancel(id) : await client.status(id);
      _connectionConfirmed = true;
    } catch (_) {
      _connectionConfirmed = false;
      _error = 'Stato non confermato. Verifica la sessione in AI Orchestrator.';
    } finally {
      if (mounted) setState(() { _busy = false; });
    }
  }

  void _disconnect() {
    if (_busy) return;
    _client?.close();
    _key.clear();
    _prompt.clear();
    setState(() {
      _client = null;
      _paired = null;
      _connectionConfirmed = false;
      _receipt = null;
      _requestId = null;
      _error = null;
    });
  }

  @override
  void dispose() {
    _client?.close();
    _key.clear();
    _prompt.clear();
    _key.dispose();
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paired = _paired;
    final receipt = _receipt;
    final terminal = receipt != null &&
        ['completed', 'failed', 'cancelled'].contains(receipt.status);
    return Scaffold(
      appBar: AppBar(title: const Text('AI Orchestrator — partecipante LOCAL')),
      body: kIsWeb || defaultTargetPlatform != TargetPlatform.windows
          ? const Center(child: Text('Il collegamento di prova è disponibile '
              'solo sullo stesso PC Windows; Android e rete remota non sono ancora supportati.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('Partecipante AI Orchestrator sullo stesso PC. '
                    'Solo LOCAL. CLOUD e HYBRID non disponibili in questo collaudo.'),
                const SizedBox(height: 12),
                if (paired == null) ...[
                  const Text('Stato: non collegato — invio indisponibile'),
                  const Text('Autorizza una sessione in AI Orchestrator, poi '
                      'incolla qui il codice temporaneo. Il codice non viene salvato.'),
                  TextField(
                    controller: _key,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    maxLength: 64,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Codice di sessione'),
                  ),
                  FilledButton(
                    onPressed: _busy || !RegExp(r'^[a-f0-9]{64}$').hasMatch(_key.text.trim())
                        ? null : _connect,
                    child: const Text('Collega AI Orchestrator'),
                  ),
                ] else ...[
                  Text(_connectionConfirmed ? 'Stato: istanza locale collegata' :
                      'Stato: collegamento non confermato — nuovo invio indisponibile'),
                  Text('Modello selezionato: ${paired.model ?? "Non disponibile"}'),
                  const Text('Scrivi o incolla soltanto il testo che vuoi '
                      'inviare. Nessuna cronologia o repository viene allegato automaticamente.'),
                  TextField(
                    controller: _prompt,
                    maxLength: paired.maxPromptChars,
                    maxLines: 5,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Prompt da inviare'),
                  ),
                  FilledButton(
                    onPressed: _busy || !_connectionConfirmed || paired.model == null || _prompt.text.trim().isEmpty ||
                        (_requestId != null && !terminal) ? null : _send,
                    child: const Text('Invia questo testo a LOCAL'),
                  ),
                  if (_requestId != null) ...[
                    Text('Stato: ${receipt?.status ?? "Non confermato"}'),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _check(),
                      child: const Text('Controlla stato'),
                    ),
                    OutlinedButton(
                      onPressed: _busy || terminal ? null : () => _check(cancel: true),
                      child: const Text('Interrompi richiesta'),
                    ),
                    if (receipt?.answer != null) SelectableText(receipt!.answer!),
                    if (receipt?.error != null) Text('Esito: ${receipt!.error}'),
                  ],
                  OutlinedButton(
                    onPressed: _busy ? null : _disconnect,
                    child: const Text('Disconnetti client'),
                  ),
                  const Text('Per revocare la chiave e interrompere eventuale '
                      'lavoro residuo, usa Revoca in AI Orchestrator.'),
                ],
                if (_busy) const LinearProgressIndicator(),
                if (_error != null) Text(_error!),
              ],
            ),
    );
  }
}
