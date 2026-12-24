import 'dart:convert';
import 'dart:io';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';
import 'package:aivexus_ai_coder_maintenance/coder_local_diagnostics.dart';
import 'package:aivexus_ai_coder_maintenance/coder_maintenance_page.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'package:aivexus_original_diagnostics/core/runtime/inference/runtime_event_log.dart';
import 'package:aivexus_original_updater/aivexus_original_updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _root = 'https://github.com/pilialvu75-hue/AIVEXUS-AI-Coder-Pilot/releases/download/';
String fixture(CoderPlatform platform, {String version = '0.1.1', int build = 2,
    Map<String, Object?> overrides = const {}}) {
  final name = platform == CoderPlatform.android ? 'apk' : 'windows';
  final file = platform == CoderPlatform.android ? 'app-release.apk'
      : 'AIVEXUS-AI-Coder-$version-x64-Setup.exe';
  return jsonEncode({
    'version': version, 'versionCode': build,
    'channel': version.contains('-beta.') ? 'beta' : 'stable',
    'min_supported': '0.0.0',
    '${name}_url': '${_root}v$version+$build/$file',
    '${name}_file_name': file, '${name}_size_bytes': 100000,
    '${name}_sha256': List.filled(64, 'a').join(),
    ...overrides,
  });
}
CoderReleasePolicy policy(CoderPlatform platform, {ReleaseChannel channel = ReleaseChannel.beta}) =>
    CoderReleasePolicy(platform: platform, channel: channel,
      installedVersion: '0.1.0', installedBuild: 1);

class TestPaths extends PathProviderPlatform {
  TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => '$path/Documents';
  @override
  Future<String?> getApplicationSupportPath() async => '$path/Support';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in CoderPlatform.values) {
    final name = platform == CoderPlatform.android ? 'apk' : 'windows';
    test('$platform candidate only on explicit commissioning', () {
      final p = policy(platform);
      expect(p.check(fixture(platform)).state, CoderUpdateState.notCommissioned);
      final verified = p.check(fixture(platform), commissioned: true);
      expect(verified.state, CoderUpdateState.candidate);
      expect(verified.manifest!.versionCode, 2);
    });
    test('$platform version and build downgrade/replay', () {
      final p = policy(platform);
      expect(p.check(fixture(platform, version: '0.1.0', build: 1), commissioned: true).state,
        CoderUpdateState.current);
      expect(p.check(fixture(platform, version: '0.0.9', build: 3), commissioned: true).state,
        CoderUpdateState.stale);
      expect(p.check(fixture(platform, version: '0.1.1', build: 1), commissioned: true).state,
        CoderUpdateState.stale);
    });
    test('$platform wrong source, asset, digest and untrusted fields rejected', () {
      final p = policy(platform);
      for (final override in [
        {'${name}_url': 'https://evil.example/asset.exe'},
        {'${name}_file_name': '../installer.exe'},
        {'${name}_sha256': 'wrong'},
        {'${name}_size_bytes': 0},
        {'${name}_size_bytes': 1},
        {'channel': 'nightly'},
        {'unreviewed_field': 'NO_SECRET_RETAINED'},
        {'min_supported': '9.0.0'},
      ]) {
        final result = p.check(fixture(platform, overrides: override), commissioned: true);
        expect(result.state, CoderUpdateState.invalid);
        expect(result.manifest, isNull);
      }
    });
    test('$platform stable does not accept beta', () {
      final source = fixture(platform, version: '0.2.0-beta.1');
      expect(policy(platform, channel: ReleaseChannel.stable)
          .check(source, commissioned: true).state, CoderUpdateState.invalid);
      expect(policy(platform).check(source, commissioned: true).state, CoderUpdateState.candidate);
    });
  }
  test('wrong platform rejected and untrusted manifest never yields fake current', () {
    expect(policy(CoderPlatform.windows).check(fixture(CoderPlatform.android), commissioned: true).state,
        CoderUpdateState.invalid);
    expect(policy(CoderPlatform.android).check('<html/>', commissioned: true).state,
        CoderUpdateState.invalid);
  });

  test('real original persistence and projection remains local, clear requires consent', () async {
    final directory = await Directory.systemTemp.createTemp('coder-diag-test-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestPaths(directory.path);
    try {
      final diagnostic = CoderLocalDiagnostics();
      final legacy=File('${directory.path}/Documents/runtime_crash_log.txt');
      await legacy.create(recursive: true);
      await legacy.writeAsString('SYNTHETIC_LEGACY_LOG');
      final scoped=File('${directory.path}/Support/diagnostics/aivexus-ai-coder/runtime_crash_log.txt');
      expect(diagnostic.captureEnabled,isFalse);
      // Startup/foreground operations before opt-in cannot touch persistence.
      diagnostic.recordForeground();
      await diagnostic.recordCheck(successful: false, elapsedMs: 999);
      expect(scoped.existsSync(),isFalse);
      expect(await diagnostic.enableCapture(confirmed: false),isFalse);
      expect(scoped.existsSync(),isFalse);
      expect(jsonDecode(await diagnostic.localPreview())['events'],isEmpty);
      expect(diagnostic.captureEnabled,isFalse);
      expect(await diagnostic.enableCapture(confirmed: true,startupElapsedMs: 12),isTrue);
      diagnostic.recordForeground();
      await diagnostic.recordCheck(successful: false, elapsedMs: 42);
      diagnostic.disableCapture();
      await diagnostic.recordCheck(successful: false, elapsedMs: 999);
      // Original raw legacy API is deliberately not exposed by the adapter.
      // Inject synthetic malformed fixture to prove export projection filters it.
      RuntimeEventLog.instance.emit('[SECRET] SYNTHETIC_PRIVATE_TEXT');
      RuntimeEventLog.instance.emit('[AIVEXUS_DIAGNOSTIC] component=updater event=failed payload=SYNTHETIC_PRIVATE_TEXT');
      final preview = await diagnostic.localPreview();
      expect(preview, contains('"elapsed_ms":42'));
      expect(preview, contains('"elapsed_ms":12'));
      expect(preview, isNot(contains('"elapsed_ms":999')));
      expect(preview, isNot(contains('SYNTHETIC_LEGACY_LOG')));
      expect(preview, contains('"event":"failed"'));
      expect(preview, isNot(contains('SYNTHETIC_PRIVATE_TEXT')));
      expect(await diagnostic.clear(confirmed: false), isFalse);
      expect(await diagnostic.localPreview(), contains('"elapsed_ms":42'));
      // Reusing the actual original storage, not a second diagnostics engine.
      final reopened = CoderLocalDiagnostics();
      expect(await reopened.localPreview(), contains('"elapsed_ms":42'));
      expect(await diagnostic.clear(confirmed: true), isTrue);
      expect(jsonDecode(await diagnostic.localPreview())['events'], isEmpty);
      expect(await legacy.readAsString(),'SYNTHETIC_LEGACY_LOG');
    } finally {
      PathProviderPlatform.instance = previous;
      await directory.delete(recursive: true);
    }
  });

  testWidgets('shows only installed native version metadata, no online check', (tester) async {
    var nativeReads = 0;
    await tester.pumpWidget(MaterialApp(home: CoderMaintenancePage(
      diagnostics: CoderLocalDiagnostics(),
      readInstalledVersion: () async {
        nativeReads++;
        return const CoderInstalledVersion('0.1.0', '1');
      },
    )));
    await tester.pumpAndSettle();
    expect(nativeReads, 1);
    expect(find.text('Versione installata: 0.1.0+1'), findsOneWidget);
    expect(find.textContaining('Nessuna verifica online effettuata'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,
      'Controlla aggiornamenti')).onPressed, isNull);
  });

  testWidgets('unknown installed metadata is shown honestly, not a fake version',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: CoderMaintenancePage(
      diagnostics: CoderLocalDiagnostics(),
      readInstalledVersion: () async => throw StateError('unavailable'),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Versione installata non disponibile'), findsOneWidget);
    expect(find.textContaining('Nessuna verifica online effettuata'), findsOneWidget);
  });

  testWidgets('maintenance route does not fake an online update', (tester) async {
    await tester.pumpWidget(MaterialApp(home: CoderMaintenancePage(
        diagnostics: CoderLocalDiagnostics())));
    expect(find.text('Aggiorna e diagnostica'), findsOneWidget);
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Controlla aggiornamenti'));
    expect(button.onPressed, isNull);
    expect(find.textContaining('Nessuna verifica online effettuata'), findsOneWidget);
    expect(find.text('Mostra registro locale'), findsOneWidget);
  });
}
