import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/main.dart';
import '../lib/contract.dart';
class MemoryStorage implements DraftStorage {
  String? data;
  bool fail=false;
  @override Future<String?> read() async => data;
  @override Future<void> write(String value) async {if(fail)throw StateError('fail');data=value;}
}
Future<void> revealInChat(WidgetTester tester, Finder item, {bool down = true}) async {
  // ListView lazily creates offscreen rows. Move the actual outer scrollable
  // before requesting its element; ensureVisible alone cannot find absent rows.
  final scrollable = find.descendant(
    of: find.byType(ListView), matching: find.byType(Scrollable),
  ).first;
  await tester.scrollUntilVisible(item, down ? 180 : -180,
    scrollable: scrollable, maxScrolls: 20);
  await tester.pumpAndSettle();
}

// Fixture-only commissioned host; production main never creates this.
class _RouteFeed implements CoderPrivateFeed {
  _RouteFeed(this.config,{this.authorized=true});
  final CoderPrivateFeedConfig config;
  final bool authorized;
  int reads=0,downloads=0;
  @override
  Future<String> readManifest(Uri exactUri,{required int maximumBytes}) async {
    reads++;
    expect(exactUri,config.manifestUri);
    expect(maximumBytes,8192);
    const name='AIVEXUS-AI-Coder-0.1.1-beta.1-x64-Setup.exe';
    return jsonEncode({
      'schema':1,'repository':authorized?CoderPrivateFeedConfig.repository:'other/repo',
      'target':config.target,'platform':config.platform.name,'source_commit':'b'*40,
      'signer_sha256':config.signerSha256,'version':'0.1.1-beta.1','versionCode':2,
      'channel':'beta','min_supported':'0.1.0','asset_name':name,
      'asset_url':'${config.assetRoot}v0.1.1-beta.1+2/$name',
      'asset_size':65536,'asset_sha256':'c'*64,
    });
  }
  @override
  Future<File> download(Uri exactUri,{required String exactName,required int maximumBytes}) async {
    downloads++;
    throw StateError('No download expected in this route fixture');
  }
}
class _RouteNative implements CoderNativeUpdatePort {
  _RouteNative(this.config,{this.trusted=true});
  final CoderPrivateFeedConfig config;
  final bool trusted;
  @override
  Future<CoderNativeIdentity?> installed() async => CoderNativeIdentity(
    target:config.target,version:'0.1.0',build:1,
    signerSha256:config.signerSha256,osTrusted:trusted);
  @override Future<CoderNativeIdentity?> inspect(File exactFile) async => null;
  @override Future<bool> launch(File exactFile) async => false;
}

void main(){
  for(final scenario in ['trusted','unsigned','foreign manifest']) {
    testWidgets('Desktop Aggiorna opens actual maintenance route: $scenario', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024,800));
      addTearDown(()=>tester.binding.setSurfaceSize(null));
      final config=CoderPrivateFeedConfig.publicGithub(
        platform:CoderPlatform.windows,signerSha256:'a'*64);
      final feed=_RouteFeed(config,authorized:scenario!='foreign manifest');
      final native=_RouteNative(config,trusted:scenario!='unsigned');
      final storage=MemoryStorage();
      await tester.pumpWidget(CoderApp(storage:storage,
        updateSession:CoderPrivateUpdateSession(config:config,feed:feed,native:native),
        readInstalledVersion:() async=>const CoderInstalledVersion('0.1.0','1')));
      await tester.pumpAndSettle();
      expect(find.text('Aggiorna'),findsOneWidget);
      await tester.tap(find.text('Aggiorna'));
      await tester.pumpAndSettle();
      expect(feed.reads,0);
      final control=find.widgetWithText(FilledButton,'Controlla aggiornamenti');
      if(scenario=='unsigned'){
        expect(tester.widget<FilledButton>(control).onPressed,isNull);
        expect(find.textContaining('Firma o identità'),findsOneWidget);
      }else{
        expect(tester.widget<FilledButton>(control).onPressed,isNotNull);
        await tester.tap(control);
        await tester.pumpAndSettle();
        expect(feed.reads,1);
        if(scenario=='trusted'){
          expect(find.widgetWithText(FilledButton,'Aggiorna'),findsOneWidget);
          expect(find.textContaining('Aggiornamento disponibile'),findsOneWidget);
        }else{
          expect(find.widgetWithText(FilledButton,'Aggiorna'),findsNothing);
          expect(find.textContaining('Aggiornamento non valido'),findsOneWidget);
        }
      }
      expect(feed.downloads,0);
      expect(storage.data,isNull);
    });
  }

  testWidgets('No fake live send; mode persists into draft', (tester) async{
    final storage=MemoryStorage();
    await tester.pumpWidget(CoderApp(storage:storage));
    await tester.pumpAndSettle();
    expect(find.text('Dudù — supervisore · non collegato'),findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(FilledButton,'Invia (non collegato)'));
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Invia (non collegato)')).onPressed,isNull);
    await tester.ensureVisible(find.text('Potenza'));
    await tester.tap(find.text('Potenza'));
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField),'Prova');
    await tester.ensureVisible(find.text('Salva bozza locale'));
    await tester.tap(find.text('Salva bozza locale'));
    await tester.pumpAndSettle();
    expect(DraftBook.decode(storage.data!).drafts.single.mode,Mode.potenza);
  });
  for (final size in [const Size(390, 844), const Size(1024, 800)]) {
    testWidgets('Resume and edit the exact saved draft at $size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = MemoryStorage()..data = DraftBook([
        Draft('First saved task', pilot, Mode.risparmio),
        Draft('Second saved task', 'ADS Kill', Mode.potenza),
      ], [ExternalNote('ADS Kill', 'Preserve note')]).encode();
      await tester.pumpWidget(CoderApp(storage: storage));
      await tester.pumpAndSettle();
      final resume = find.byTooltip('Riprendi bozza 2');
      await revealInChat(tester, resume);
      await tester.tap(resume);
      await tester.pumpAndSettle();
      await revealInChat(tester, find.byType(TextField), down: false);
      final composer = tester.widget<TextField>(find.byType(TextField));
      expect(composer.controller!.text, 'Second saved task');
      final targetMenu = find.byType(DropdownButton<String>);
      await revealInChat(tester, targetMenu, down: false);
      expect(tester.widget<DropdownButton<String>>(targetMenu).value, 'ADS Kill');
      final modeChip = find.widgetWithText(ChoiceChip, 'Potenza');
      await revealInChat(tester, modeChip);
      expect(tester.widget<ChoiceChip>(modeChip).selected, isTrue);
      await revealInChat(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'Updated second task');
      await revealInChat(tester, find.text('Salva modifiche bozza'));
      await tester.tap(find.text('Salva modifiche bozza'));
      await tester.pumpAndSettle();
      final stored = DraftBook.decode(storage.data!);
      expect(stored.drafts.length, 2);
      expect(stored.drafts.first.prompt, 'First saved task');
      expect(stored.drafts.last.prompt, 'Updated second task');
      expect(stored.drafts.last.target, 'ADS Kill');
      expect(stored.drafts.last.mode, Mode.potenza);
      expect(stored.notes.single.text, 'Preserve note');
      await revealInChat(tester, find.widgetWithText(FilledButton,'Invia (non collegato)'), down: false);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Invia (non collegato)')).onPressed,isNull);
      // Reopen from the stored archive rather than retaining in-memory history.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(CoderApp(storage: storage));
      await tester.pumpAndSettle();
      await revealInChat(tester, find.byTooltip('Riprendi bozza 2'));
      await tester.tap(find.byTooltip('Riprendi bozza 2'));
      await tester.pumpAndSettle();
      await revealInChat(tester, find.byType(TextField), down: false);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Updated second task');
    });
  }
  testWidgets('A save failure keeps the old archive and unsaved change available for retry', (tester) async {
    final stored = DraftBook([Draft('Original draft', pilot, Mode.risparmio)]).encode();
    final storage = MemoryStorage()..data = stored;
    await tester.pumpWidget(CoderApp(storage: storage));
    await tester.pumpAndSettle();
    await revealInChat(tester, find.byTooltip('Riprendi bozza 1'));
    await tester.tap(find.byTooltip('Riprendi bozza 1'));
    await tester.pumpAndSettle();
    await revealInChat(tester, find.byType(TextField), down: false);
    await tester.enterText(find.byType(TextField), 'Unsaved change');
    storage.fail = true;
    await revealInChat(tester, find.text('Salva modifiche bozza'));
    await tester.tap(find.text('Salva modifiche bozza'));
    await tester.pumpAndSettle();
    expect(storage.data, stored);
    await revealInChat(tester, find.byType(TextField), down: false);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Unsaved change');
    await revealInChat(tester, find.textContaining('Salvataggio non riuscito'));
    expect(find.textContaining('Salvataggio non riuscito'), findsOneWidget);
    storage.fail = false;
    await revealInChat(tester, find.text('Salva modifiche bozza'));
    await tester.tap(find.text('Salva modifiche bozza'));
    await tester.pumpAndSettle();
    expect(DraftBook.decode(storage.data!).drafts.single.prompt, 'Unsaved change');
  });
  testWidgets('Opening or cancelling a draft cannot silently discard typed text', (tester) async {
    final stored = DraftBook([Draft('Saved draft', pilot, Mode.risparmio)]).encode();
    final storage = MemoryStorage()..data = stored;
    await tester.pumpWidget(CoderApp(storage: storage));
    await tester.pumpAndSettle();
    await revealInChat(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Unsaved new text');
    await revealInChat(tester, find.byTooltip('Riprendi bozza 1'));
    await tester.tap(find.byTooltip('Riprendi bozza 1'));
    await tester.pumpAndSettle();
    expect(find.text('Scartare il testo non salvato?'), findsOneWidget);
    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    await revealInChat(tester, find.byType(TextField), down: false);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Unsaved new text');
    expect(storage.data, stored);
    await revealInChat(tester, find.byTooltip('Riprendi bozza 1'));
    await tester.tap(find.byTooltip('Riprendi bozza 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scarta modifiche'));
    await tester.pumpAndSettle();
    await revealInChat(tester, find.byType(TextField), down: false);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Saved draft');
    await tester.enterText(find.byType(TextField), 'Unsaved edit');
    await revealInChat(tester, find.text('Annulla modifica'));
    await tester.tap(find.text('Annulla modifica'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scarta modifiche'));
    await tester.pumpAndSettle();
    expect(storage.data, stored);
    await revealInChat(tester, find.byType(TextField), down: false);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
  });
  testWidgets('Corrupt archive stays untouched', (tester) async{
    final storage=MemoryStorage()..data='broken';
    await tester.pumpWidget(CoderApp(storage:storage));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Salva bozza locale')).onPressed,isNull);
    expect(storage.data,'broken');
  });
  testWidgets('Selected AI Orchestrator opens exact public GitHub pages without moving a draft', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390,844));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final storage=MemoryStorage()..data=DraftBook([
      Draft('Private local task, do not export', aiOrchestrator, Mode.risparmio),
    ]).encode();
    final initial=storage.data;
    final opened=<Uri>[];
    await tester.pumpWidget(CoderApp(storage:storage,externalLauncher:(uri) async {
      opened.add(uri);
      return true;
    }));
    await tester.pumpAndSettle();
    await revealInChat(tester,find.byTooltip('Riprendi bozza 1'));
    await tester.tap(find.byTooltip('Riprendi bozza 1'));
    await tester.pumpAndSettle();
    await revealInChat(tester,find.widgetWithText(FilledButton,'Invia (non collegato)'));
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Invia (non collegato)')).onPressed,isNull);
    await tester.tap(find.text('Lavori'));
    await tester.pumpAndSettle();
    expect(opened,isEmpty);
    expect(find.text('Progetto selezionato: AI Orchestrator'),findsOneWidget);
    expect(find.text('pilialvu75-hue/Ai-orchestrator-riserva'),findsOneWidget);
    expect(find.text('Copia comando pilot (non invia)'),findsNothing);
    for(final entry in {
      'Apri repository':'',
      'Apri Issues':'/issues',
      'Apri Pull Request':'/pulls',
      'Apri Actions del progetto':'/actions',
    }.entries) {
      final button=find.text(entry.key);
      await revealInChat(tester,button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(opened.last.toString(),'https://github.com/pilialvu75-hue/Ai-orchestrator-riserva${entry.value}');
      expect(opened.last.hasQuery,isFalse);
    }
    expect(opened.length,4);
    expect(storage.data,initial);
  });
  for(final size in [const Size(390,844), const Size(1024,800)]) {
    testWidgets('Pilot offers owner browser flow without sending local text at $size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(()=>tester.binding.setSurfaceSize(null));
      final storage=MemoryStorage()..data=DraftBook([
        Draft('Saved private draft',pilot,Mode.potenza),
      ]).encode();
      final original=storage.data;
      final opened=<Uri>[];
      await tester.pumpWidget(CoderApp(storage:storage,externalLauncher:(uri) async {
        opened.add(uri);
        return true;
      }));
      await tester.pumpAndSettle();
      expect(opened,isEmpty);
      await revealInChat(tester,find.byTooltip('Riprendi bozza 1'));
      await tester.tap(find.byTooltip('Riprendi bozza 1'));
      await tester.pumpAndSettle();
      await revealInChat(tester,find.byType(TextField),down:false);
      await tester.enterText(find.byType(TextField),'Unsaved local text');
      final send=find.widgetWithText(FilledButton,'Invia (non collegato)');
      await revealInChat(tester,send);
      expect(tester.widget<FilledButton>(send).onPressed,isNull);
      final portal=find.text('Apri prova pilot nel portale proprietario');
      await revealInChat(tester,portal);
      await tester.tap(portal);
      await tester.pumpAndSettle();
      expect(opened.single.toString(),'https://aivexus.pages.dev/?view=ai-coder');
      expect(storage.data,original);
      await revealInChat(tester,find.byType(TextField),down:false);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,'Unsaved local text');
      // Selection does not silently turn a different repository into pilot work.
      final menu=find.byType(DropdownButton<String>);
      await revealInChat(tester,menu,down:false);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(aiOrchestrator).last);
      await tester.pumpAndSettle();
      await revealInChat(tester,send);
      expect(tester.widget<FilledButton>(send).onPressed,isNull);
      expect(portal,findsNothing);
      expect(opened.length,1);
      expect(storage.data,original);
      // Jobs retains a fixed portal link on other targets, clearly not a submit.
      await tester.tap(find.text('Lavori'));
      await tester.pumpAndSettle();
      final otherPortal=find.text('Apri AI Coder Web (accesso proprietario)');
      await revealInChat(tester,otherPortal);
      await tester.tap(otherPortal);
      await tester.pumpAndSettle();
      expect(opened.last.toString(),'https://aivexus.pages.dev/?view=ai-coder');
      expect(storage.data,original);
      await revealInChat(tester,find.text('Il portale non invia un lavoro per il progetto selezionato qui.'));
      expect(find.text('Il portale non invia un lavoro per il progetto selezionato qui.'),findsOneWidget);
    });
  }
  testWidgets('Mobile navigation exposes disconnected supervisor and jobs', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(CoderApp(storage:MemoryStorage()));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar),findsOneWidget);
    await tester.tap(find.text('Dudù'));
    await tester.pumpAndSettle();
    expect(find.text('Dudù · collegamento privato'),findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Collega Dudù tramite servizio privato')).onPressed,isNull);
    await tester.tap(find.text('Lavori'));
    await tester.pumpAndSettle();
    expect(find.text('Lavori e verifiche'),findsOneWidget);
    expect(find.text('Apri AI Coder Web (accesso proprietario)'),findsOneWidget);
  });
  for(final size in [const Size(390, 844), const Size(1024, 800)]) {
    testWidgets('Maintenance route in the native shell at $size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage=MemoryStorage();
      await tester.pumpWidget(CoderApp(storage:storage));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Aggiorna e diagnostica'));
      await tester.pumpAndSettle();
      expect(find.text('Aggiorna e diagnostica'),findsOneWidget);
      expect(find.text('Mostra registro locale'),findsOneWidget);
      expect(find.textContaining('Nessuna verifica online effettuata'),findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Controlla aggiornamenti')).onPressed,isNull);
      expect(storage.data,isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Dudù — supervisore · non collegato'),findsOneWidget);
    });
  }
}
