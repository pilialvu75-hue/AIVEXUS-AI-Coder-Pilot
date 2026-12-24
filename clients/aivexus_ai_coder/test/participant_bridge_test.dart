import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:aivexus_ai_coder/participant_bridge.dart';

void main() {
  test('native participant transport sends only explicit turn; no duplicate or Cloud', () async {
    final key = List.filled(64, 'a').join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = AioParticipantClient(pairingKey: key, localPort: server.port);
    var dispatched = 0;
    var cancelled = 0;
    var redirected = false;
    var corruptReceipt = false;
    Map<String, dynamic>? sent;
    const instanceId = 'instance-owner-000001';
    const id = 'request-owner-000001';
    Map<String, dynamic> receipt(String status) => {
      'protocol': 'aio-participant-v1', 'instance_id': instanceId,
      'request_id': id, 'mode': 'local', 'model_id': 'test_model',
      'status': status, 'answer': status == 'completed' ? 'Risposta locale' : null,
      'error': null, 'elapsed_ms': status == 'completed' ? 100 : null,
    };
    server.listen((request) async {
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (request.headers.value('Authorization') != 'Bearer $key') {
        response.statusCode = 401;
        response.write(jsonEncode({'error': 'unauthorized'}));
      } else if (request.uri.path == '/v1/participant/instance') {
        response.write(jsonEncode({
          'protocol': 'aio-participant-v1', 'instance_id': instanceId,
          'participant': 'AI Orchestrator', 'transport': 'authenticated_loopback',
          'enabled_modes': ['local'], 'unsupported_modes': ['cloud', 'hybrid'],
          'selected_model_id': 'test_model', 'max_prompt_chars': 2048,
        }));
      } else if (request.method == 'POST' && request.uri.path == '/v1/participant/requests') {
        dispatched++;
        sent = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>;
        response.statusCode = 202;
        response.write(jsonEncode(receipt('running')));
      } else if (request.method == 'GET' && request.uri.path == '/v1/participant/requests/$id') {
        response.write(jsonEncode(corruptReceipt
            ? {...receipt('completed'), 'instance_id': 'wrong-instance-000000'}
            : receipt('completed')));
      } else if (request.method == 'POST' &&
          request.uri.path == '/v1/participant/requests/$id/cancel') {
        cancelled++;
        response.write(jsonEncode(receipt('cancel_requested')));
      } else {
        redirected = true;
        response.statusCode = 404;
        response.write(jsonEncode({'error': 'unsupported_operation'}));
      }
      await response.close();
    });
    addTearDown(() async { client.close(); await server.close(force: true); });
    final info = await client.instance();
    expect(info.id, instanceId);
    expect(info.model, 'test_model');
    expect(info.enabledModes, ['local']);
    expect(info.unsupportedModes, ['cloud', 'hybrid']);
    for (final mode in ['cloud', 'hybrid']) {
      await expectLater(client.send(requestId: id, instanceId: instanceId,
          expectedModel: 'test_model', mode: mode, prompt: 'Only this prompt'),
          throwsA(isA<AioParticipantClientError>().having((e) => e.code, 'code', 'mode_not_enabled')));
    }
    expect(dispatched, 0);
    final start = await client.send(requestId: id, instanceId: instanceId,
        expectedModel: 'test_model', mode: 'local', prompt: 'Only this prompt');
    expect(start.status, 'running');
    expect(start.answer, isNull);
    expect(sent, {
      'request_id': id, 'mode': 'local', 'expected_model_id': 'test_model',
      'prompt': 'Only this prompt',
    });
    expect(dispatched, 1);
    await expectLater(client.send(requestId: id, instanceId: instanceId,
        expectedModel: 'test_model', mode: 'local', prompt: 'Changed prompt'),
        throwsA(isA<AioParticipantClientError>().having((e) => e.code, 'code',
          'request_already_dispatched_check_status')));
    expect(dispatched, 1);
    expect((await client.status(id)).answer, 'Risposta locale');
    corruptReceipt = true;
    await expectLater(client.status(id), throwsA(isA<AioParticipantClientError>()
        .having((e) => e.code, 'code', 'invalid_receipt')));
    corruptReceipt = false;
    expect((await client.cancel(id)).status, 'cancel_requested');
    expect(cancelled, 1);
    expect(redirected, false);
  });

  test('redirect never followed and closed pairing rejected', () async {
    final key = List.filled(64, 'b').join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var redirected = 0;
    server.listen((request) async {
      if (request.uri.path == '/v1/participant/instance') {
        request.response.statusCode = 302;
        request.response.headers.set('Location', 'http://127.0.0.1:${server.port}/other');
      } else {
        redirected++;
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    final client = AioParticipantClient(pairingKey: key, localPort: server.port);
    addTearDown(() async { client.close(); await server.close(force: true); });
    await expectLater(client.instance(),
        throwsA(isA<AioParticipantClientError>().having((e) => e.code, 'code', 'redirect_blocked')));
    expect(redirected, 0);
    client.close();
    await expectLater(client.instance(),
        throwsA(isA<AioParticipantClientError>().having((e) => e.code, 'code', 'pairing_closed')));
  });
}
