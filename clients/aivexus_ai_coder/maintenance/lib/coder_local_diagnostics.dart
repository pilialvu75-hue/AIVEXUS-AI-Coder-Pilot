import 'package:aivexus_original_diagnostics/aivexus_original_diagnostics.dart';

/// Reuse original capped local persistence and the privacy projection in a
/// fixed app namespace; never touch another app's legacy Documents history.
/// Capture is explicitly enabled for the current process only.
class CoderLocalDiagnostics {
  CoderLocalDiagnostics() : _original = AivexusDiagnostics.instance;
  final AivexusDiagnostics _original;
  static const applicationNamespace = 'aivexus-ai-coder';
  Future<void>? _initialization;
  bool _enabled = false;
  bool _scopeEstablished = false;
  bool get captureEnabled => _enabled;

  Future<void> _ensureReady() async {
    if (_scopeEstablished && _original.persistenceReady) return;
    final pending = _initialization ??=
        _original.initialize(applicationNamespace: applicationNamespace);
    try {
      await pending;
      if (!_original.persistenceReady) {
        throw StateError('Local diagnostic storage unavailable');
      }
      _scopeEstablished = true;
    } finally {
      if (identical(_initialization, pending)) _initialization = null;
    }
  }

  /// The startup duration is optional Dart-entry-to-first-frame observation,
  /// not a physical cold-start measurement or any remote diagnostic upload.
  Future<bool> enableCapture({required bool confirmed, int? startupElapsedMs}) async {
    if (!confirmed) return false;
    if (_enabled && _original.persistenceReady) return true;
    _enabled = false;
    await _ensureReady();
    _enabled = true;
    _original.record(DiagnosticComponent.application, DiagnosticEvent.started,
        elapsedMs: startupElapsedMs);
    return true;
  }

  void disableCapture() => _enabled = false;

  /// No work or persistence before consent. Only typed closed-vocabulary
  /// events; never a free-form exception, prompt, URL or account field.
  void recordForeground() {
    if (!_enabled) return;
    if (!_original.persistenceReady) { _enabled = false; return; }
    _original.record(DiagnosticComponent.application, DiagnosticEvent.started);
  }

  /// Wire only to an actual completed update check after the live feed is
  /// commissioned. The disabled update button must never call this method.
  Future<void> recordCheck({required bool successful, int? elapsedMs}) async {
    if (!_enabled) return;
    if (!_original.persistenceReady) { _enabled = false; return; }
    _original.record(DiagnosticComponent.updater,
        successful ? DiagnosticEvent.completed : DiagnosticEvent.failed,
        elapsedMs: elapsedMs);
  }

  /// Preview is an explicit read, not consent to start recording future events.
  Future<String> localPreview() async {
    await _ensureReady();
    final history = await _original.readSafeHistory();
    final report = DiagnosticReport.fromSafeHistory(history);
    return report.json;
  }

  /// App-scoped clear; separate explicit confirmation, no upload or legacy log.
  Future<bool> clear({required bool confirmed}) async {
    if (!confirmed) return false;
    await _ensureReady();
    await _original.clear();
    return true;
  }
}
