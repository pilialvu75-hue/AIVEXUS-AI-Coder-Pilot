import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Native-only transport for one deliberately paired AI Orchestrator process.
/// The caller must expose a user-initiated Send action for the exact prompt
/// and expected model. This transport never reads repositories, chat history
/// or files, never retries prompts automatically and never selects Cloud.
class AioParticipantClientError implements Exception {
  const AioParticipantClientError(this.code);
  final String code;
  @override
  String toString() => 'AIO participant: $code';
}

class AioParticipantInstance {
  const AioParticipantInstance(this.id, this.model, this.maxPromptChars);
  final String id;
  final String? model;
  final int maxPromptChars;
  List<String> get enabledModes => const ['local'];
  List<String> get unsupportedModes => const ['cloud', 'hybrid'];
}

class AioParticipantReceipt {
  const AioParticipantReceipt({
    required this.id,
    required this.model,
    required this.status,
    this.answer,
    this.error,
    this.elapsedMs,
  });
  final String id;
  final String model;
  final String status;
  final String? answer;
  final String? error;
  final int? elapsedMs;
}

class AioParticipantClient {
  AioParticipantClient({required String pairingKey, int localPort = 47942})
      : _pairingKey = pairingKey,
        _port = localPort,
        _http = HttpClient() {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(pairingKey) ||
        localPort < 1 || localPort > 65535) {
      _http.close(force: true);
      throw const AioParticipantClientError('invalid_pairing');
    }
    _http.connectionTimeout = const Duration(seconds: 5);
    _http.findProxy = (_) => 'DIRECT';
    _http.autoUncompress = false;
  }

  static const _protocol = 'aio-participant-v1';
  static final _idPattern = RegExp(r'^[a-zA-Z0-9_-]{16,80}$');
  static final _modelPattern = RegExp(r'^[a-zA-Z0-9_.-]{1,80}$');
  static const _statuses = {
    'queued', 'running', 'cancel_requested', 'cancelled', 'failed', 'completed',
  };
  static const _errorCodes = {
    'unauthorized', 'native_loopback_only', 'invalid_request', 'mode_not_enabled',
    'request_identity_conflict', 'participant_busy', 'pairing_capacity_exhausted',
    'unsupported_operation', 'participant_unavailable',
    'selected_model_changed_or_unavailable', 'local_inference_failed',
    'response_limit_or_model_mismatch', 'ambiguous_terminal', 'cancelled',
  };

  final HttpClient _http;
  final int _port;
  String? _pairingKey;
  AioParticipantInstance? _paired;
  final Map<String, String> _requests = {};

  Future<AioParticipantInstance> instance() async {
    final body = await _request('GET', '/instance');
    final id = body['instance_id'], model = body['selected_model_id'];
    final max = body['max_prompt_chars'], enabled = body['enabled_modes'];
    final disabled = body['unsupported_modes'];
    if (body['protocol'] != _protocol || id is! String || !_idPattern.hasMatch(id) ||
        body['transport'] != 'authenticated_loopback' ||
        body['participant'] != 'AI Orchestrator' ||
        (model != null && (model is! String || !_modelPattern.hasMatch(model))) ||
        max is! int || max < 1 || max > 2048 ||
        enabled is! List || enabled.length != 1 || enabled.single != 'local' ||
        disabled is! List || disabled.length != 2 ||
        !disabled.contains('cloud') || !disabled.contains('hybrid')) {
      throw const AioParticipantClientError('invalid_instance');
    }
    if (_paired != null && _paired!.id != id) {
      close();
      throw const AioParticipantClientError('instance_changed');
    }
    return _paired = AioParticipantInstance(id, model as String?, max);
  }

  /// Invoke only in response to an explicit native Send action for this exact
  /// user-edited prompt, instance and model. No implicit instance/model switch.
  Future<AioParticipantReceipt> send({
    required String requestId,
    required String instanceId,
    required String expectedModel,
    required String mode,
    required String prompt,
  }) async {
    final paired = _paired;
    if (mode != 'local') throw const AioParticipantClientError('mode_not_enabled');
    if (paired == null || paired.id != instanceId ||
        paired.model != expectedModel ||
        !_idPattern.hasMatch(requestId) || !_modelPattern.hasMatch(expectedModel) ||
        prompt.trim().isEmpty || prompt.length > paired.maxPromptChars) {
      throw const AioParticipantClientError('invalid_request');
    }
    final old = _requests[requestId];
    if (old != null) {
      throw const AioParticipantClientError('request_already_dispatched_check_status');
    }
    if (_requests.length >= 32) {
      throw const AioParticipantClientError('pairing_capacity_exhausted');
    }
    // Reserve identity before dispatch. A lost HTTP response is not proof the
    // request did not execute: the caller may check status, never auto-retry.
    _requests[requestId] = expectedModel;
    final value = await _request('POST', '/requests', body: {
      'request_id': requestId,
      'mode': mode,
      'expected_model_id': expectedModel,
      'prompt': prompt,
    });
    return _receipt(requestId, value);
  }

  Future<AioParticipantReceipt> status(String requestId) async {
    _requireKnown(requestId);
    return _receipt(requestId, await _request('GET', '/requests/$requestId'));
  }

  Future<AioParticipantReceipt> cancel(String requestId) async {
    _requireKnown(requestId);
    return _receipt(requestId, await _request('POST', '/requests/$requestId/cancel'));
  }

  void _requireKnown(String id) {
    if (!_requests.containsKey(id) || !_idPattern.hasMatch(id)) {
      throw const AioParticipantClientError('invalid_request_identity');
    }
  }

  AioParticipantReceipt _receipt(String id, Map<String, dynamic> body) {
    final status = body['status'];
    final answer = body['answer'];
    final error = body['error'];
    final elapsed = body['elapsed_ms'];
    final model = _requests[id];
    if (model == null || body['protocol'] != _protocol ||
        body['instance_id'] != _paired?.id || body['request_id'] != id ||
        body['mode'] != 'local' || body['model_id'] != model ||
        status is! String || !_statuses.contains(status) ||
        (status == 'completed' ? answer is! String || answer.trim().isEmpty ||
            answer.length > 12000 : answer != null) ||
        (error != null && (error is! String || !_errorCodes.contains(error))) ||
        (elapsed != null && (elapsed is! int || elapsed < 0))) {
      throw const AioParticipantClientError('invalid_receipt');
    }
    return AioParticipantReceipt(id: id, model: model, status: status,
        answer: answer as String?, error: error as String?, elapsedMs: elapsed as int?);
  }

  Future<Map<String, dynamic>> _request(String method, String path,
      {Map<String, dynamic>? body}) async {
    final key = _pairingKey;
    if (key == null) throw const AioParticipantClientError('pairing_closed');
    try {
      final request = await _http.openUrl(method,
          Uri.parse('http://127.0.0.1:$_port/v1/participant$path'))
          .timeout(const Duration(seconds: 5));
      request.followRedirects = false;
      request.headers.set('Authorization', 'Bearer $key');
      request.headers.set('Accept', 'application/json');
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        if (bytes.length > 8192) {
          request.abort();
          throw const AioParticipantClientError('invalid_request');
        }
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      } else if (method == 'POST') {
        request.contentLength = 0;
      }
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode >= 300 && response.statusCode < 400) {
        request.abort();
        throw const AioParticipantClientError('redirect_blocked');
      }
      if (response.headers.contentType?.mimeType != 'application/json' ||
          response.headers.contentLength > 65536) {
        request.abort();
        throw const AioParticipantClientError('invalid_response');
      }
      final bytes = <int>[];
      final watch = Stopwatch()..start();
      await for (final chunk in response.timeout(const Duration(seconds: 5))) {
        if (watch.elapsed > const Duration(seconds: 10) ||
            bytes.length + chunk.length > 65536) {
          throw const AioParticipantClientError('invalid_response');
        }
        bytes.addAll(chunk);
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const AioParticipantClientError('invalid_response');
      }
      if (response.statusCode != 200 && response.statusCode != 202) {
        final code = decoded['error'];
        throw AioParticipantClientError(code is String && _errorCodes.contains(code)
            ? code : 'http_${response.statusCode}');
      }
      return decoded;
    } on AioParticipantClientError {
      rethrow;
    } catch (_) {
      // No raw exceptions, prompts, addresses or credentials in logs/UI.
      throw const AioParticipantClientError('local_connection_unavailable');
    }
  }

  /// Discard the ephemeral key; this does not assert remote cancellation.
  /// Owner must revoke the pairing inside AI Orchestrator to stop active work.
  void close() {
    _pairingKey = null;
    _paired = null;
    _requests.clear();
    _http.close(force: true);
  }
}
