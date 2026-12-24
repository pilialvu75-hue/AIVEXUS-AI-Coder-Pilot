import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/contract.dart';
import '../lib/handoff.dart';
import '../lib/handoff_page.dart';

const sha = '0123456789abcdef0123456789abcdef01234567';
String envelope({String repo = pilotRepository, String base = sha, String path = 'demo/calculator.py', String content = 'def add(a,b):\n    return a+b\n'}) =>
    '$handoffHeader\nrepo: $repo\nbase: $base\npath: $path\n--- content ---\n$content';

void main() {
  test('preview includes only selected draft; secret patterns block export', () {
    expect(exportDraft(Draft('example',pilot,Mode.potenza)), contains('example'));
    expect(() => exportDraft(Draft('api_key=abcdefghijk',pilot,Mode.potenza)), throwsFormatException);
    expect(possibleSecret('ghp_abcdefghijklmnopqrstuvwxyz'), isTrue);
    expect(possibleSecret('Use unit tests on calculator'), isFalse);
  });
  test('strict single-file envelope and explicit provenance', () {
    final proposal = ManualProposal.parse(envelope(),expectedRepo:pilotRepository,expectedBase:sha);
    expect(proposal.path,'demo/calculator.py');
    expect(proposal.envelope,envelope());
    for (final path in ['../demo/calculator.py','/demo/calculator.py','demo\\calculator.py','.github/workflows/test.yml','.git/config','demo/calculator.py/../secret']) {
      expect(() => ManualProposal.parse(envelope(path:path),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
    }
    expect(() => ManualProposal.parse(envelope(base:'a'*40),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
    expect(() => ManualProposal.parse(envelope(repo:'owner/private'),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
    expect(() => ManualProposal.parse(envelope(),expectedRepo:pilotRepository,expectedBase:'not-a-sha'),throwsFormatException);
    expect(() => ManualProposal.parse(envelope(content:'x'*4001),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
    expect(() => ManualProposal.parse(envelope(content:'password=abcdefgh'),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
    expect(() => ManualProposal.parse(envelope().replaceFirst('--- content ---','mode: execute\n--- content ---'),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
  });
  test('Verified AI Orchestrator repository navigation grants no proposal authority', () {
    final actual=repositoryForTarget(aiOrchestrator)!.fullName;
    expect(()=>ManualProposal.parse(envelope(repo:actual),expectedRepo:actual,expectedBase:sha),throwsFormatException);
    expect(()=>ManualProposal.parse(envelope(repo:actual,path:'lib/main.dart'),expectedRepo:pilotRepository,expectedBase:sha),throwsFormatException);
  });
  test('external notes preserved across archive restart, old archive readable', () {
    final old = DraftBook.decode('{"version":1,"drafts":[]}');
    expect(old.notes,isEmpty);
    final next=old.append(Draft('demo',pilot,Mode.risparmio)).appendNote(ExternalNote(pilot,'External note'));
    final restored=DraftBook.decode(next.encode());
    expect(restored.notes.single.text,'External note');
    expect(restored.remove(0).notes.single.text,'External note');
    expect(restored.removeNote(0).drafts.single.prompt,'demo');
  });
  testWidgets('No automatic clipboard write; explicit preview and consent required', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1100));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final copied=<String>[];
    final notes=<ExternalNote>[];
    await tester.pumpWidget(MaterialApp(home:ManualHandoffPage(
      drafts:[Draft('Synthetic prompt',pilot,Mode.risparmio)],
      onSave:(n) async {notes.add(n);return true;},
      copyText:(text) async {copied.add(text);},
    )));
    expect(copied,isEmpty);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton,'Anteprima bozza da copiare')).onPressed,isNull);
    await tester.tap(find.byType(DropdownButton<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1. $pilot · risparmio').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anteprima bozza da copiare'));
    await tester.pumpAndSettle();
    expect(copied,isEmpty);
    final button=find.widgetWithText(FilledButton,'Copia bozza (non invia)');
    expect(tester.widget<FilledButton>(button).onPressed,isNull);
    await tester.tap(find.text('Ho esaminato la bozza e posso copiarla localmente'));
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(copied.single,contains('Synthetic prompt'));
    expect(tester.widget<FilledButton>(button).onPressed,isNull);
    expect(notes,isEmpty);
    final noteField=find.widgetWithText(TextField,'Nota esterna incollata');
    await tester.ensureVisible(noteField);
    await tester.enterText(noteField,'Unverified external response');
    await tester.ensureVisible(find.text('Conserva nota locale'));
    await tester.tap(find.text('Conserva nota locale'));
    await tester.pumpAndSettle();
    expect(notes,isEmpty);
    await tester.tap(find.text('Salva nota'));
    await tester.pumpAndSettle();
    expect(notes.single.text,'Unverified external response');
    expect(copied.length,1);
  });
}
