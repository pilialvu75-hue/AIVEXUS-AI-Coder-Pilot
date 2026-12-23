import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/main.dart';
import '../lib/contract.dart';
class MemoryStorage implements DraftStorage {
  String? data;
  bool fail=false;
  @override Future<String?> read() async => data;
  @override Future<void> write(String value) async {if(fail)throw StateError('fail');data=value;}
}
void main(){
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
  testWidgets('Corrupt archive stays untouched', (tester) async{
    final storage=MemoryStorage()..data='broken';
    await tester.pumpWidget(CoderApp(storage:storage));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Salva bozza locale')).onPressed,isNull);
    expect(storage.data,'broken');
  });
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
