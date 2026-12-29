import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:aivexus_ai_coder_maintenance/coder_local_diagnostics.dart';
import 'package:aivexus_ai_coder_maintenance/coder_maintenance_page.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'contract.dart';
import 'handoff_page.dart';
import 'aio_participant_page.dart';

void main() {
  final startupWatch=Stopwatch()..start();
  runApp(CoderApp(storage: SecureDraftStorage(),startupWatch:startupWatch));
}
class SecureDraftStorage implements DraftStorage {
  final _storage=const FlutterSecureStorage();
  static const _key='aivexus.ai_coder.local_drafts.v1';
  @override Future<String?> read() => _storage.read(key:_key);
  @override Future<void> write(String value) => _storage.write(key:_key,value:value);
}

class CoderApp extends StatelessWidget {
  final DraftStorage storage;
  final Stopwatch? startupWatch;
  final Future<bool> Function(Uri)? externalLauncher;
  // Supplied only by an independently commissioned host. Production main has
  // no approved signer/feed/staging host yet and intentionally supplies null.
  final CoderPrivateUpdateSession? updateSession;
  final Future<CoderInstalledVersion?> Function()? readInstalledVersion;
  const CoderApp({super.key,required this.storage,this.startupWatch,this.externalLauncher,
    this.updateSession,this.readInstalledVersion});
  @override Widget build(BuildContext context) => MaterialApp(title:'AIVEXUS AI Coder',theme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.indigo,brightness:Brightness.dark),useMaterial3:true),home:CoderPage(storage:storage,startupWatch:startupWatch,externalLauncher:externalLauncher,
    updateSession:updateSession,readInstalledVersion:readInstalledVersion));
}
class CoderPage extends StatefulWidget {
  final DraftStorage storage;
  final Stopwatch? startupWatch;
  final Future<bool> Function(Uri)? externalLauncher;
  final CoderPrivateUpdateSession? updateSession;
  final Future<CoderInstalledVersion?> Function()? readInstalledVersion;
  const CoderPage({super.key,required this.storage,this.startupWatch,this.externalLauncher,
    this.updateSession,this.readInstalledVersion});
  @override State<CoderPage> createState()=>_CoderPageState();
}
class _CoderPageState extends State<CoderPage> with WidgetsBindingObserver {
  final input=TextEditingController();
  final chatScroll=ScrollController();
  // Remains local/idle until the owner opens or requests diagnostic history.
  final maintenanceDiagnostics=CoderLocalDiagnostics();
  int? _firstFrameElapsedMs;
  DraftBook book=DraftBook();
  Mode mode=Mode.risparmio;
  String target=pilot;
  int tab=0;
  int? editingDraftIndex;
  bool ready=false, busy=true;
  String? failure;
  @override void initState(){
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final watch=widget.startupWatch;
    if(watch!=null){
      WidgetsBinding.instance.addPostFrameCallback((_){
        watch.stop();
        _firstFrameElapsedMs=watch.elapsedMilliseconds;
      });
    }
    load();
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state){
    // No disk or network work until explicit local capture is enabled.
    if(state==AppLifecycleState.resumed)maintenanceDiagnostics.recordForeground();
  }
  Future<void> load() async {
    try {
      final saved=await widget.storage.read();
      if(!mounted)return;
      setState((){book=saved==null?DraftBook():DraftBook.decode(saved);ready=true;busy=false;});
    } catch (_) {
      if(mounted)setState((){failure='Archivio locale non leggibile: nessun dato verrà sovrascritto.';busy=false;});
    }
  }
  @override void dispose(){WidgetsBinding.instance.removeObserver(this);maintenanceDiagnostics.disableCapture();input.dispose();chatScroll.dispose();super.dispose();}
  Future<bool> persist(DraftBook next) async {
    if(!ready||busy)return false;
    setState((){busy=true;failure=null;});
    try{
      await widget.storage.write(next.encode());
      if(mounted)setState((){book=next;busy=false;});
      return mounted;
    } catch (_) {
      if(mounted)setState((){busy=false;failure='Salvataggio non riuscito. I dati precedenti sono conservati.';});
      return false;
    }
  }
  bool get _composerDirty {
    final editing = editingDraftIndex;
    if (editing == null) return input.text.trim().isNotEmpty;
    final original = book.drafts[editing];
    return input.text != original.prompt || target != original.target || mode != original.mode;
  }

  Future<bool> _confirmDiscardComposer() async {
    if (!_composerDirty) return true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Scartare il testo non salvato?'),
        content: const Text('Le bozze già salvate restano nell’archivio locale.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Scarta modifiche')),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> resumeDraft(int index) async {
    if (!ready || busy || editingDraftIndex == index) return;
    final draft = book.drafts[index];
    if (!await _confirmDiscardComposer() || !mounted || busy) return;
    // The local archive cannot be edited while a save is in flight.
    // Recheck identity after the dialog before replacing the compositor.
    if (index >= book.drafts.length || !identical(book.drafts[index], draft)) return;
    setState(() {
      editingDraftIndex = index;
      input.text = draft.prompt;
      target = draft.target;
      mode = draft.mode;
      failure = null;
    });
    // The edit action lives below the composer. Bring the resumed text into
    // view instead of leaving mobile users stranded at the bottom of the list.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && chatScroll.hasClients) chatScroll.jumpTo(0);
    });
  }

  Future<void> finishEditing() async {
    if (busy || editingDraftIndex == null) return;
    if (!await _confirmDiscardComposer() || !mounted || busy) return;
    setState(() {
      editingDraftIndex = null;
      input.clear();
      failure = null;
    });
  }

  Future<void> save() async {
    if (!ready || busy) return;
    try {
      final draft = Draft(input.text.trim(), target, mode);
      final editing = editingDraftIndex;
      final next = editing == null ? book.append(draft) : book.replace(editing, draft);
      if (await persist(next) && mounted) {
        setState(() {
          editingDraftIndex = null;
          input.clear();
        });
      }
    } catch (_) {
      if(mounted)setState(()=>failure='Inserisci un testo (massimo 2000 caratteri); massimo 10 bozze.');
    }
  }
  Future<void> remove(int index) async {
    // Freeze deletions while editing a draft: its index must not shift.
    if (!ready || busy || editingDraftIndex != null) return;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Eliminare questa bozza locale?'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Annulla')),TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Elimina'))]));
    if(ok==true&&mounted)await persist(book.remove(index));
  }
  Future<bool> saveExternalNote(ExternalNote note) async {
    try {
      return await persist(book.appendNote(note));
    } on FormatException {
      return false;
    }
  }
  Future<void> deleteExternalNote(int index) async {
    final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Eliminare questa nota esterna locale?'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Annulla')),
        TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Elimina')),
      ],
    ));
    if(yes==true&&mounted)await persist(book.removeNote(index));
  }
  void manualHandoff() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder:(_)=>ManualHandoffPage(drafts:book.drafts,onSave:saveExternalNote),
    ));
  }
  static const github='https://github.com/pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
  static const ownerPortal='https://aivexus.pages.dev/?view=ai-coder';
  Future<void> open(String url) async {
    try {
      final uri=Uri.parse(url);
      final launched=await (widget.externalLauncher?.call(uri) ?? launchUrl(uri,mode:LaunchMode.externalApplication));
      if(launched)return;
    }catch(_){}
    if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Impossibile aprire il collegamento.')));
  }
  Widget link(String title,String url)=>OutlinedButton(onPressed:()=>open(url),child:Text(title));
  Widget chat()=>ListView(controller:chatScroll,padding:const EdgeInsets.all(16),children:[
    Text('Chat a tre · anteprima locale',style:Theme.of(context).textTheme.headlineSmall),
    const Text('Roberto — proprietario · Bozze locali'),
    const Text('Dudù — supervisore · non collegato'),
    const Text('AI Coder — esecutore · non collegato'),
    const Card(child:Padding(padding:EdgeInsets.all(12),child:Text('Questa app non è autenticata presso il servizio Web. Invio nativo e sincronizzazione non disponibili. Nessuna risposta simulata.'))),
    DropdownButton<String>(value:target,isExpanded:true,items:targets.map((t)=>DropdownMenuItem(value:t,child:Text(t))).toList(),onChanged:busy?null:(t)=>setState(()=>target=t!)),
    Wrap(spacing:8,children:Mode.values.map((m)=>ChoiceChip(label:Text(m==Mode.risparmio?'Risparmio':'Potenza'),selected:mode==m,onSelected:busy?null:(_)=>setState(()=>mode=m))).toList()),
    Text(mode==Mode.risparmio?'Priorità ai modelli gratuiti; Copilot solo come ultima riserva se autorizzato.':'Copilot prima se disponibile nel limite autorizzato, poi modelli gratuiti. Nessun costo extra automatico.'),
    TextField(controller:input,enabled:!busy,maxLength:2000,minLines:2,maxLines:5,decoration:const InputDecoration(labelText:'Scrivi il tuo prompt',border:OutlineInputBorder())),
    if(failure!=null)Text(failure!,style:TextStyle(color:Theme.of(context).colorScheme.error)),
    if (editingDraftIndex != null)
      Text('Modifica bozza locale n. ${editingDraftIndex! + 1} — non inviata'),
    Wrap(spacing:8,children:[
      FilledButton(onPressed:ready&&!busy?save:null,
        child:Text(editingDraftIndex == null ? 'Salva bozza locale' : 'Salva modifiche bozza')),
      if (editingDraftIndex != null)
        OutlinedButton(onPressed:busy?null:finishEditing,child:const Text('Annulla modifica')),
      const FilledButton(onPressed:null,child:Text('Invia (non collegato)')),
    ]),
    if(target==pilot) ...[
      const SizedBox(height:12),
      const Text('Prova sintetica già collaudata nel portale Web: puoi aprirla nel browser, autenticarti come proprietario e controllare lì disponibilità e avanzamento. Non invia questo prompt o la modalità selezionata.'),
      link('Apri prova pilot nel portale proprietario',ownerPortal),
    ],
    const SizedBox(height:18),
    const Text('Bozze locali — non inviate'),
    for(var i=0;i<book.drafts.length;i++)Card(child:ListTile(
      title:Text(book.drafts[i].prompt),
      subtitle:Text('Bozza · '+book.drafts[i].target+' · '+book.drafts[i].mode.name),
      trailing:Row(mainAxisSize:MainAxisSize.min,children:[
        IconButton(tooltip:'Riprendi bozza ${i+1}',
          onPressed:ready&&!busy&&editingDraftIndex!=i?()=>resumeDraft(i):null,
          icon:const Icon(Icons.edit_outlined)),
        IconButton(tooltip:'Elimina bozza',
          onPressed:busy||editingDraftIndex!=null?null:()=>remove(i),
          icon:const Icon(Icons.delete_outline)),
      ]),
    )),
  ]);
  Widget jobs(){
    final repo=repositoryForTarget(target);
    return ListView(padding:const EdgeInsets.all(16),children:[
    Text('Lavori e verifiche',style:Theme.of(context).textTheme.headlineSmall),
    Text('Progetto selezionato: $target'),
    const Text('Nessun lavoro condiviso sincronizzato. I collegamenti aprono GitHub nel browser, non sono uno stato in tempo reale.'),
    if(repo!=null) ...[
      SelectableText(repo.fullName),
      const Text('Repository pubblico: non inserire in Issues, PR o commenti codice privato, log sensibili o credenziali.'),
      Wrap(spacing:8,children:[
        link('Apri repository',repo.location(RepositorySection.root).toString()),
        link('Apri Issues',repo.location(RepositorySection.issues).toString()),
        link('Apri Pull Request',repo.location(RepositorySection.pulls).toString()),
        link('Apri Actions del progetto',repo.location(RepositorySection.actions).toString()),
      ]),
    ] else
      const Text('Collegamento repository non verificato per questo progetto.'),
    if(target==aiOrchestrator)
      const Text('Puoi consultare il repository AI Orchestrator ed eventualmente creare una Issue manualmente in GitHub. La bozza resta locale: nessun invio, modifica o avvio automatico; workflow di esecuzione non collegato.'),
    link('Apri AI Coder Web (accesso proprietario)',ownerPortal),
    const Text('Apre il portale privato nel browser con il tuo accesso proprietario. Solo la prova sintetica pilot è stata collaudata; verifica lì disponibilità, invio e ricevuta. Questa app non trasferisce bozze o credenziali.'),
    if(target!=pilot)
      const Text('Il portale non invia un lavoro per il progetto selezionato qui.'),
    if(target==pilot) ...[
    const SizedBox(height:16),
    const Text('Verifica storica Web: il flusso di proposta, verifica e pubblicazione ha aperto la PR #26 in bozza. Le verifiche successive della PR non risultano completate. Non è lo stato in tempo reale.'),
    Wrap(spacing:8,children:[
      link('Apri PR #26 in bozza',github+'/pull/26'),
      link('Apri verifica Web storica',github+'/actions/runs/51691686036'),
      link('Apri PR #2 precedente',github+'/pull/2'),
      link('Apri Actions',github+'/actions'),
      link('Apri Issue pilot',github+'/issues/1'),
    ]),
    const SizedBox(height:16),
    SelectableText(mode==Mode.risparmio?'/ai correggi la somma in demo/calculator.py':'/ai-potenza correggi la somma in demo/calculator.py'),
    OutlinedButton(onPressed:()=>Clipboard.setData(ClipboardData(text:mode==Mode.risparmio?'/ai correggi la somma in demo/calculator.py':'/ai-potenza correggi la somma in demo/calculator.py')),child:const Text('Copia comando pilot (non invia)')),
    const Text('Sono supportati solo i comandi esatti del pilot. Non inserire codice privato o credenziali nel pilot pubblico.'),
    ],
  ]);
  }
  Widget dudu()=>ListView(padding:const EdgeInsets.all(16),children:[
    Text('Dudù · collegamento privato',style:Theme.of(context).textTheme.headlineSmall),
    const Text('Obiettivo: dialogo autentico a tre fra utente, Dudù e il modello esecutore, con stato, revisione, PR e test nella stessa conversazione.'),
    const Text('Collegamento bidirezionale non disponibile. Questa app non è autenticata presso ChatGPT; non simula risposte di Dudù.'),
    const FilledButton(onPressed:null,child:Text('Collega Dudù tramite servizio privato')),
    link('Apri ChatGPT ufficiale','https://chatgpt.com/'),
    OutlinedButton(onPressed:ready&&!busy&&book.drafts.isNotEmpty?manualHandoff:null,
      child:const Text('Passaggio manuale da bozza salvata')),
    const Text('Copia e incolla espliciti, nessuna sincronizzazione e nessun invio automatico.'),
    const Text('Note esterne non verificate — archivio locale'),
    for(var i=0;i<book.notes.length;i++)Card(child:ListTile(
      title:Text(book.notes[i].text),
      subtitle:Text('Nota esterna non verificata · '+book.notes[i].target),
      trailing:IconButton(tooltip:'Elimina nota',onPressed:busy?null:()=>deleteExternalNote(i),icon:const Icon(Icons.delete_outline)),
    )),
    const Text('Collegamento esterno volontario, non trasferisce il prompt. Voce e sincronizzazione richiederanno un servizio autorizzato.'),
  ]);
  void _openMaintenance() => Navigator.of(context).push<void>(MaterialPageRoute(
    builder: (_) => CoderMaintenancePage(
      diagnostics: maintenanceDiagnostics,
      startupElapsedMs: _firstFrameElapsedMs,
      updateSession: widget.updateSession,
      readInstalledVersion: widget.readInstalledVersion,
    ),
  ));

  @override
  Widget build(BuildContext context) {
    final body = [chat(), jobs(), dudu()][tab];
    return Scaffold(
      appBar: AppBar(title: const Text('AIVEXUS AI Coder'), actions: [
        Tooltip(
          message: 'AI Orchestrator LOCAL — non collegato',
          child: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const AioParticipantPage()),
            ),
            child: const Text('AIO LOCAL'),
          ),
        ),
        if (MediaQuery.sizeOf(context).width >= 700)
          Tooltip(
            message: 'Aggiorna e diagnostica',
            child: TextButton.icon(
              onPressed: _openMaintenance,
              icon: const Icon(Icons.system_update),
              label: const Text('Aggiorna'),
            ),
          )
        else
          IconButton(
            tooltip: 'Aggiorna e diagnostica',
            icon: const Icon(Icons.settings),
            onPressed: _openMaintenance,
          ),
      ]),
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 700) {
            return Row(
              children: [
                NavigationRail(
                  selectedIndex: tab,
                  onDestinationSelected: (i) => setState(() => tab = i),
                  labelType: NavigationRailLabelType.all,
                  destinations: const [
                    NavigationRailDestination(
                      icon: Icon(Icons.chat),
                      label: Text('Chat'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.assignment),
                      label: Text('Lavori'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.support_agent),
                      label: Text('Dudù'),
                    ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            );
          }
          return Column(
            children: [
              Expanded(child: body),
              NavigationBar(
                selectedIndex: tab,
                onDestinationSelected: (i) => setState(() => tab = i),
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.chat),
                    label: 'Chat',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.assignment),
                    label: 'Lavori',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.support_agent),
                    label: 'Dudù',
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
