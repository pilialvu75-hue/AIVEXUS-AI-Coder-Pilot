import 'package:aivexus_original_diagnostics/aivexus_original_diagnostics.dart';

/// Reuse the original capped local log and its closed, privacy-projected
/// report. No API accepts prompts, answers, tokens, paths, exception text or
/// a user-supplied recipient. No receiver, sender, upload or background timer.
class CoderLocalDiagnostics {
  CoderLocalDiagnostics() : _original = AivexusDiagnostics.instance;
  final AivexusDiagnostics _original;
  Future<void>? _ready;

  Future<void> start() => _ready ??= _start();

  Future<void> _start() async {
    await _original.initialize();
    _original.record(DiagnosticComponent.application, DiagnosticEvent.started);
  }

  /// Diagnostic capture is opt-in at the host; failures cannot leak details.
  Future<void> recordCheck({required bool successful, int? elapsedMs}) async {
    await start();
    _original.record(DiagnosticComponent.updater,
        successful ? DiagnosticEvent.completed : DiagnosticEvent.failed,
        elapsedMs: elapsedMs);
  }

  Future<String> localPreview() async {
    await start();
    final history = await _original.readSafeHistory();
    final report = DiagnosticReport.fromSafeHistory(history);
    return report.json;
  }

  /// Call only after explicit user confirmation. Unlike the public sink,
  /// clearing this local history cannot affect other app installations.
  Future<bool> clear({required bool confirmed}) async {
    if (!confirmed) return false;
    await start();
    await _original.clear();
    return true;
  }
}
