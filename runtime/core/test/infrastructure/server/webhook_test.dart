// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `POST /v1/triggers/{id}/webhook` (docs/spec/api.md, section 16.3;
/// docs/plan/M9.md Step 5): the HMAC-SHA256 signature over the raw body is the
/// authentication. A valid signature starts a run through the real
/// [TriggersCubit] (with a fake starter and an injected clock); a bad or
/// missing signature is a 401 with no run; an unknown trigger id is a 404; the
/// per-trigger rate limit drops the excess.
library;

import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// A [TriggerRunStarterPort] that records each start.
final class _RecordingStarter implements TriggerRunStarterPort {
  final List<({String profile, String input, RunMode mode})> starts = [];

  @override
  Future<void> start({
    required String profile,
    required String input,
    required RunMode mode,
  }) async {
    starts.add((profile: profile, input: input, mode: mode));
  }
}

/// A [WebhookResourcePort] over a real [TriggersCubit] and fixed specs, the
/// same shape the daemon wires (M9 Step 5).
final class _WebhookResource implements WebhookResourcePort {
  new(this._cubit, this._specs);
  final TriggersCubit _cubit;
  final List<TriggerSpec> _specs;

  @override
  List<int>? webhookSecret(String id) {
    for (final spec in _specs) {
      if (spec.id == id && spec.webhookSecret != null) {
        return utf8.encode(spec.webhookSecret!);
      }
    }
    return null;
  }

  @override
  Future<bool> deliver(String id, List<int> body) async {
    String? profile;
    for (final spec in _specs) {
      if (spec.id == id) {
        profile = spec.profile;
        break;
      }
    }
    final next = await _cubit.handle(
      TriggerEvent('wh:$id', 0),
      triggerId: id,
      profile: profile ?? 'assistant',
      input: utf8.decode(body, allowMalformed: true),
    );
    return next != null;
  }
}

/// The `X-AlteriOne-Signature` header value for [body] under [secret].
String _sign(List<int> body, List<int> secret) {
  final digest = Hmac(sha256, secret).convert(body);
  return 'sha256=${digest.toString()}';
}

void main() {
  setUp(applyBlocDefaults);

  // A fixed clock: 2026-03-10 10:15.
  final now = DateTime(2026, 3, 10, 10, 15);
  final secret = 'whsec_test_secret';

  TriggerSpec webhookSpec(String id, {int? maxPerHour}) => TriggerSpec(
    id: id,
    profile: 'assistant',
    webhookSecret: secret,
    maxPerHour: maxPerHour,
  );

  HttpApi newApi(TriggersCubit cubit, List<TriggerSpec> specs) => HttpApi(
    serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const []),
    webhook: _WebhookResource(cubit, specs),
  );

  Request post(String path, List<int> body, {String? signature}) {
    final headers = <String, String>{
      'host': 'localhost',
      'content-length': body.length.toString(),
    };
    if (signature != null) headers['x-alterione-signature'] = signature;
    return Request(
      'POST',
      Uri.parse('http://localhost/$path'),
      headers: headers,
      body: body,
    );
  }

  group('POST /v1/triggers/{id}/webhook', () {
    test('a valid signature starts a run (202)', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      addTearDown(cubit.close);
      final api = newApi(cubit, [webhookSpec('hook')]);
      final body = utf8.encode('{"event":"ping"}');

      final response = await api.handler(
        post(
          'v1/triggers/hook/webhook',
          body,
          signature: _sign(body, utf8.encode(secret)),
        ),
      );

      expect(response.statusCode, 202);
      expect(starter.starts, hasLength(1));
      expect(starter.starts.single.profile, 'assistant');
      expect(starter.starts.single.mode, RunMode.resident);
    });

    test('a bad signature is 401 and starts no run', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      addTearDown(cubit.close);
      final api = newApi(cubit, [webhookSpec('hook')]);
      final body = utf8.encode('{"event":"ping"}');

      final response = await api.handler(
        post(
          'v1/triggers/hook/webhook',
          body,
          signature: _sign(body, utf8.encode('wrong')),
        ),
      );

      expect(response.statusCode, 401);
      expect(starter.starts, isEmpty);
    });

    test('a missing signature is 401', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      addTearDown(cubit.close);
      final api = newApi(cubit, [webhookSpec('hook')]);
      final body = utf8.encode('{"event":"ping"}');

      final response = await api.handler(
        post('v1/triggers/hook/webhook', body),
      );

      expect(response.statusCode, 401);
      expect(starter.starts, isEmpty);
    });

    test('an unknown trigger id is 404', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      addTearDown(cubit.close);
      final api = newApi(cubit, [webhookSpec('hook')]);
      final body = utf8.encode('{"event":"ping"}');

      final response = await api.handler(
        post(
          'v1/triggers/ghost/webhook',
          body,
          signature: _sign(body, utf8.encode(secret)),
        ),
      );

      expect(response.statusCode, 404);
      expect(starter.starts, isEmpty);
    });

    test('the rate limit drops the excess (2 allowed, 3rd is 429)', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)
        ..useClock(() => now)
        ..useTriggers([webhookSpec('hook', maxPerHour: 2)]);
      addTearDown(cubit.close);
      final api = newApi(cubit, [webhookSpec('hook', maxPerHour: 2)]);
      final body = utf8.encode('{"event":"ping"}');
      final signature = _sign(body, utf8.encode(secret));

      final first = await api.handler(
        post('v1/triggers/hook/webhook', body, signature: signature),
      );
      final second = await api.handler(
        post('v1/triggers/hook/webhook', body, signature: signature),
      );
      final third = await api.handler(
        post('v1/triggers/hook/webhook', body, signature: signature),
      );

      expect(first.statusCode, 202);
      expect(second.statusCode, 202);
      expect(third.statusCode, 429);
      expect(starter.starts, hasLength(2));
      expect(cubit.state.rejections, hasLength(1));
      expect(
        cubit.state.rejections.single.reason,
        TriggerRejectionReason.rateLimited,
      );
    });
  });
}
