import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'contract.dart';
import 'handoff.dart';

class ManualHandoffPage extends StatefulWidget {
  final List<Draft> drafts;
  final Future<bool> Function(ExternalNote) onSave;
  final Future<void> Function(String)? copyText;
  const ManualHandoffPage({super.key, required this.drafts, required this.onSave, this.copyText});

  @override
  State<ManualHandoffPage> createState() => _ManualHandoffPageState();
}

class _ManualHandoffPageState extends State<ManualHandoffPage> {
  int? selected;
  String? preview, message;
  ManualProposal? proposal;
  bool exportConsent = false, proposalConsent = false, busy = false;
  final note = TextEditingController();
  final base = TextEditingController();
  Draft? get draft => selected == null ? null : widget.drafts[selected!];

  @override
  void dispose() {
    note.dispose();
    base.dispose();
    super.dispose();
  }

  void select(int? index) {
    setState(() {
      selected = index;
      preview = null;
      proposal = null;
      exportConsent = false; proposalConsent = false;
      message = null;
    });
  }

  void makePreview() {
    try {
      final result = exportDraft(draft!);
      setState(() {
        preview = result;
        exportConsent = false; proposalConsent = false;
        message = null;
      });
    } on FormatException {
      setState(() {
        preview = null;
        exportConsent = false; proposalConsent = false;
        message = 'Possibile credenziale: copia bloccata. Correggi la bozza.';
      });
    }
  }

  Future<void> copy(String text, {required bool approved}) async {
    if (!approved || busy || possibleSecret(text)) return;
    setState(() => busy = true);
    try {
      final action = widget.copyText;
      if (action == null) {
        await Clipboard.setData(ClipboardData(text: text));
      } else {
        await action(text);
      }
      if (mounted) setState(() {
        message = 'Copiato localmente negli appunti. Nessun invio eseguito.';
        exportConsent = false; proposalConsent = false;
      });
    } catch (_) {
      if (mounted) setState(() => message = 'Copia non riuscita.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void parseProposal() {
    try {
      final result = ManualProposal.parse(note.text,
        expectedRepo: draft?.target == pilot ? pilotRepository : '',
        expectedBase: base.text.trim(),
      );
      setState(() {
        proposal = result;
        exportConsent = false; proposalConsent = false;
        message = 'Proposta strutturata leggibile, provenienza solo dichiarata e non verificata.';
      });
    } on FormatException {
      setState(() {
        proposal = null;
        exportConsent = false; proposalConsent = false;
        message = 'Proposta rifiutata: controlla repo pilot, SHA, percorso e formato.';
      });
    }
  }

  Future<void> saveNote() async {
    if (busy || draft == null) return;
    if (possibleSecret(note.text)) {
      setState(() => message = 'Possibile credenziale: nota non salvata.');
      return;
    }
    try {
      final entry = ExternalNote(draft!.target, note.text);
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Salvare come nota esterna non verificata?'),
          content: const Text('La nota sarà conservata solo nell’archivio protetto locale. Nessuna identità o patch è verificata; non verrà inviata o applicata.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annulla')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Salva nota')),
          ],
        ),
      );
      if (yes != true || !mounted) return;
      setState(() => busy = true);
      final saved = await widget.onSave(entry);
      if (mounted) {
        setState(() {
          busy = false;
          message = saved ? 'Nota esterna salvata localmente.' : 'Salvataggio non riuscito: testo conservato in questa schermata.';
          if (saved) {
            note.clear();
            proposal = null;
            exportConsent = false; proposalConsent = false;
          }
        });
      }
    } on FormatException {
      if (mounted) setState(() => message = 'Nota vuota o troppo lunga.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Passaggio manuale')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Non è una chat collegata. Scegli una bozza, controlla il testo e copialo negli appunti. Apri tu il servizio desiderato e incolla solo ciò che vuoi condividere.'),
        const Text('Non condividere credenziali, sorgenti privati senza autorizzazione o log riservati. Il rilevamento dei segreti è parziale. Gli appunti sono accessibili al sistema operativo.'),
        DropdownButton<int>(
          isExpanded: true,
          hint: const Text('Scegli una bozza salvata'),
          value: selected,
          items: List.generate(widget.drafts.length, (i) => DropdownMenuItem(
            value: i,
            child: Text('${i+1}. ${widget.drafts[i].target} · ${widget.drafts[i].mode.name}', overflow: TextOverflow.ellipsis),
          )),
          onChanged: busy ? null : select,
        ),
        OutlinedButton(onPressed: draft == null || busy ? null : makePreview, child: const Text('Anteprima bozza da copiare')),
        if (preview != null) ...[
          Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(preview!))),
          CheckboxListTile(
            value: exportConsent,
            onChanged: busy ? null : (value) => setState(() => exportConsent = value ?? false),
            title: const Text('Ho esaminato la bozza e posso copiarla localmente'),
          ),
          FilledButton(
            onPressed: exportConsent && !busy ? () => copy(preview!, approved: exportConsent) : null,
            child: const Text('Copia bozza (non invia)'),
          ),
        ],
        const Divider(),
        const Text('Incolla manualmente una risposta o una proposta. È una nota esterna non verificata, non un messaggio di Dudù.'),
        TextField(
          controller: note, enabled: draft != null && !busy, maxLength: maxExternalNote, minLines: 3, maxLines: 6,
          onChanged: (_) => setState(() {proposal = null; exportConsent = false; proposalConsent = false; message = null;}),
          decoration: const InputDecoration(labelText: 'Nota esterna incollata', border: OutlineInputBorder()),
        ),
        OutlinedButton(onPressed: draft == null || busy ? null : saveNote, child: const Text('Conserva nota locale')),
        const Divider(),
        const Text('Anteprima proposta: solo pilot pubblico, singolo file demo/calculator.py. Indica lo SHA base selezionato. Nessuna applicazione automatica.'),
        const SelectableText('AIVEXUS-HANDOFF/1\nrepo: pilialvu75-hue/AIVEXUS-AI-Coder-Pilot\nbase: <SHA di 40 caratteri>\npath: demo/calculator.py\n--- content ---\n<contenuto completo proposto>'),
        TextField(
          controller: base, enabled: draft?.target == pilot && !busy, maxLength: 40,
          onChanged: (_) => setState(() {proposal = null; exportConsent = false; proposalConsent = false;}),
          decoration: const InputDecoration(labelText: 'SHA base selezionato'),
        ),
        OutlinedButton(
          onPressed: draft?.target == pilot && !busy ? parseProposal : null,
          child: const Text('Valida proposta (solo anteprima)'),
        ),
        if (proposal != null) Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text('Proposta non verificata · ${proposal!.path}\n${proposal!.content}'),
          ),
        ),
        if (proposal != null) ...[
          CheckboxListTile(
            value: proposalConsent,
            onChanged: busy ? null : (value) => setState(() => proposalConsent = value ?? false),
            title: const Text('Ho esaminato la proposta e posso copiarla localmente'),
          ),
          FilledButton(
            onPressed: proposalConsent && !busy ? () => copy(proposal!.envelope, approved: proposalConsent) : null,
            child: const Text('Copia proposta (non applica)'),
          ),
        ],
        if (message != null) Text(message!),
      ],
    ),
  );
}
