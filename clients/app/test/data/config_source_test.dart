// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_app/data/config_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('resolveAppConfig', () {
    test('defaults the base URL and reports no token', () {
      final config = resolveAppConfig(baseUrl: '');
      expect(config.baseUrl.toString(), defaultBaseUrl);
      expect(config.token, isNull);
      expect(config.hasToken, isFalse);
    });

    test('trims whitespace and removes a trailing slash', () {
      final config = resolveAppConfig(baseUrl: '  http://127.0.0.1:8080/  ');
      expect(config.baseUrl.toString(), 'http://127.0.0.1:8080');
    });

    test('the token file wins over the fallback token', () {
      final config = resolveAppConfig(
        baseUrl: 'http://127.0.0.1:4242',
        token: 'fallback-token',
        tokenFile: '/home/owner/.config/alterione/token',
        readFile: (String path) => 'file-token\n',
      );
      expect(config.token, 'file-token');
    });

    test('falls back to the token when the token file is missing', () {
      final config = resolveAppConfig(
        baseUrl: 'http://127.0.0.1:4242',
        token: 'fallback-token',
        tokenFile: '/missing/token',
        readFile: (String path) => '',
      );
      expect(config.token, 'fallback-token');
    });

    test('a missing token file path is an explicit null-token state', () {
      final config = resolveAppConfig(
        baseUrl: 'http://127.0.0.1:4242',
        tokenFile: '/missing/token',
        readFile: (String path) => '',
      );
      expect(config.token, isNull);
      expect(config.diagnostics, isNot(contains('token')));
    });

    test('an unreadable token file does not crash and yields no token', () {
      final config = resolveAppConfig(
        baseUrl: 'http://127.0.0.1:4242',
        tokenFile: '/unreadable/token',
        readFile: (String path) => throw const FileSystemException(
          'permission denied',
          '/unreadable/token',
        ),
      );
      expect(config.token, isNull);
    });

    test('an unreadable token file falls back to the supplied token', () {
      final config = resolveAppConfig(
        baseUrl: 'http://127.0.0.1:4242',
        token: 'fallback-token',
        tokenFile: '/unreadable/token',
        readFile: (String path) => throw const FileSystemException(
          'permission denied',
          '/unreadable/token',
        ),
      );
      expect(config.token, 'fallback-token');
    });

    test('isMobile defaults to false when omitted', () {
      final config = resolveAppConfig(baseUrl: 'http://127.0.0.1:4242');
      expect(config.isMobile, isFalse);
    });

    test('isMobile is preserved when supplied', () {
      final config = resolveAppConfig(
        baseUrl: 'http://127.0.0.1:4242',
        isMobile: true,
      );
      expect(config.isMobile, isTrue);
    });
  });

  test('AppConfig.toString never prints the token', () {
    final config = resolveAppConfig(
      baseUrl: 'http://127.0.0.1:4242',
      token: 'super-secret',
    );
    expect(config.toString(), isNot(contains('super-secret')));
    expect(config.diagnostics, 'base_url: http://127.0.0.1:4242');
  });
}
