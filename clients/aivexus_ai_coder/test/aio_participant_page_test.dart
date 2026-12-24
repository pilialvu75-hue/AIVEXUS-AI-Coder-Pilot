import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aivexus_ai_coder/aio_participant_page.dart';
import 'package:aivexus_ai_coder/contract.dart';
import 'package:aivexus_ai_coder/main.dart';
import 'package:aivexus_ai_coder/participant_bridge.dart';

class _Storage implements DraftStorage {
  _Storage(this.data);
  String? data;
  int writes = 0;
  @override
  Future<String?> read() async => data;
  @override
  Future<void> write(String value) async {
    writes++;
    data = value;
  }
}

// No sockets are opened: the constructor creates only an idle HttpClient;
// all requests in this widget test are deterministic in-process fixtures.
class _FixtureClient extends AioParticipantClient {
  _FixtureClient(String key) : super(pairingKey: key);
  int connections = 0;
  int sends = 0;
  bool statusUnavailable = false;
  bool closed = false;
  String? id;
  String? sentPrompt;
  String? sentMode;
  String? sentModel;
  String? sentInstance;
  static const fixtureInstance = 'instance-owner-000001';
  static const fixtureModel = 'test_model';

  @override
  Future<AioParticipantInstance> instance() async {
    connections++;
    return const AioParticipantInstance(fixtureInstance, fixtureModel, 2048);
  }

  @override
  Future<AioParticipantReceipt> send({
    required String requestId, required String instanceId,
    required String expectedModel, required String mode, required String prompt,
  }) async {
    sends++;
    id = requestId;
    sentPrompt = prompt;
    sentMode = mode;
    sentModel = expectedModel;
    sentInstance = instanceId;
    return AioParticipantReceipt(id: requestId, model: fixtureModel, status: 'running');
  }

  @override
  Future<AioParticipantReceipt> status(String requestId) async {
    if (statusUnavailable) throw const AioParticipantClientError('local_connection_unavailable');
    return AioParticipantReceipt(id: requestId, model: fixtureModel,
        status: 'completed', answer: 'Risposta fixture locale');
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

void main() {
  testWidgets('Native toolbar opens disconnected participant without transferring draft',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(1024, 800));
      final initial = DraftBook([
        Draft('Saved private draft', aiOrchestrator, Mode.risparmio),
      ]).encode();
      final storage = _Storage(initial);
      final opened = <Uri>[];
      await tester.pumpWidget(CoderApp(storage: storage, externalLauncher: (uri) async {
        opened.add(uri);
        return true;
      }));
      await tester.pumpAndSettle();
      final composer = find.byType(TextField);
      await tester.ensureVisible(composer);
      await tester.enterText(composer, 'Unsaved private text');
      await tester.tap(find.widgetWithText(TextButton, 'AIO LOCAL'));
      await tester.pumpAndSettle();
      expect(find.text('AI Orchestrator — partecipante LOCAL'), findsOneWidget);
      expect(find.text('Stato: non collegato — invio indisponibile'), findsOneWidget);
      expect(find.text('Invia questo testo a LOCAL'), findsNothing);
      final connect = find.widgetWithText(FilledButton, 'Collega AI Orchestrator');
      expect(tester.widget<FilledButton>(connect).onPressed, isNull);
      final key = tester.widget<TextField>(find.byType(TextField));
      expect(key.controller!.text, isEmpty);
      expect(key.obscureText, isTrue);
      expect(find.text('Saved private draft'), findsNothing);
      expect(find.text('Unsaved private text'), findsNothing);
      expect(opened, isEmpty);
      expect(storage.writes, 0);
      expect(storage.data, initial);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(composer).controller!.text, 'Unsaved private text');
      expect(storage.data, initial);
      expect(opened, isEmpty);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    }
  });

  testWidgets('Android shows unsupported participant without connect action', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final storage = _Storage(null);
      await tester.pumpWidget(CoderApp(storage: storage));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'AIO LOCAL'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Android e rete remota non sono ancora supportati'), findsOneWidget);
      expect(find.text('Collega AI Orchestrator'), findsNothing);
      expect(find.text('Invia questo testo a LOCAL'), findsNothing);
      expect(storage.writes, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    }
  });

  testWidgets('Pair and Send are two explicit owner actions; selected model and prompt exact',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    _FixtureClient? fixture;
    var factories = 0;
    try {
      await tester.binding.setSurfaceSize(const Size(1024, 800));
      final syntheticKey = List.filled(64, 'a').join();
      await tester.pumpWidget(MaterialApp(home: AioParticipantPage(
        clientFactory: (key) {
          expect(key, syntheticKey);
          factories++;
          return fixture = _FixtureClient(key);
        },
      )));
      await tester.pumpAndSettle();
      expect(factories, 0);
      final connect = find.widgetWithText(FilledButton, 'Collega AI Orchestrator');
      final keyField = find.byType(TextField);
      expect(tester.widget<FilledButton>(connect).onPressed, isNull);
      await tester.enterText(keyField, syntheticKey);
      await tester.pumpAndSettle();
      expect(factories, 0);
      expect(tester.widget<FilledButton>(connect).onPressed, isNotNull);
      await tester.tap(connect);
      await tester.pumpAndSettle();
      expect(factories, 1);
      expect(fixture!.connections, 1);
      expect(fixture!.sends, 0);
      expect(find.text('Stato: istanza locale collegata'), findsOneWidget);
      expect(find.text('Modello selezionato: test_model'), findsOneWidget);
      final prompt = find.byType(TextField);
      expect(tester.widget<TextField>(prompt).controller!.text, isEmpty);
      final send = find.widgetWithText(FilledButton, 'Invia questo testo a LOCAL');
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      await tester.enterText(prompt, 'Solo domanda esplicita');
      await tester.pumpAndSettle();
      expect(fixture!.sends, 0);
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(fixture!.sends, 1);
      expect(fixture!.sentPrompt, 'Solo domanda esplicita');
      expect(fixture!.sentMode, 'local');
      expect(fixture!.sentModel, _FixtureClient.fixtureModel);
      expect(fixture!.sentInstance, _FixtureClient.fixtureInstance);
      expect(fixture!.id, matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      final status = find.widgetWithText(OutlinedButton, 'Controlla stato');
      await tester.ensureVisible(status);
      fixture!.statusUnavailable = true;
      await tester.tap(status);
      await tester.pumpAndSettle();
      expect(find.text('Stato: collegamento non confermato — nuovo invio indisponibile'), findsOneWidget);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      fixture!.statusUnavailable = false;
      await tester.tap(status);
      await tester.pumpAndSettle();
      expect(find.text('Stato: istanza locale collegata'), findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is SelectableText &&
          widget.data == 'Risposta fixture locale'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(fixture!.closed, isTrue);
    } finally {
      fixture?.close();
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    }
  });
}
