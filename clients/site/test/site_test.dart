// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_site/alteri_one_site.dart';
import 'package:jaspr/dom.dart';
import 'package:jaspr_test/server_test.dart';

late SiteBundle bundle;

void main() {
  setUpAll(() async {
    bundle = await SiteBundle.load();
    initializeSite(bundle);
  });

  group('content', () {
    test('loads the YAML content files', () {
      expect(bundle.content.features, isNotEmpty);
      expect(bundle.content.installation, isNotEmpty);
      expect(bundle.content.links, isNotEmpty);
      expect(bundle.content.faq, isNotEmpty);
    });

    test('a missing content file is a FormatException naming the file', () {
      final Directory empty = Directory.systemTemp.createTempSync(
        'site_empty_',
      );
      addTearDown(() => empty.deleteSync(recursive: true));
      expect(
        () => SiteContent.load(empty),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('features.yaml'),
          ),
        ),
      );
    });

    test('a malformed YAML document is a FormatException naming the file', () {
      final Directory dir = Directory.systemTemp.createTempSync('site_bad_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/features.yaml').writeAsStringSync('- title: [unclosed');
      File('${dir.path}/installation.yaml').writeAsStringSync('[]');
      File('${dir.path}/links.yaml').writeAsStringSync('[]');
      File('${dir.path}/faq.yaml').writeAsStringSync('[]');
      expect(
        () => SiteContent.load(dir),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('features.yaml'),
          ),
        ),
      );
    });

    test(
      'a link without an absolute URL, root path, or anchor is rejected',
      () {
        final Directory dir = Directory.systemTemp.createTempSync('site_href_');
        addTearDown(() => dir.deleteSync(recursive: true));
        File('${dir.path}/features.yaml').writeAsStringSync('[]');
        File('${dir.path}/installation.yaml').writeAsStringSync('[]');
        File('${dir.path}/links.yaml')
            .writeAsStringSync('- label: Docs\n  href: docs/spec\n');
        File('${dir.path}/faq.yaml').writeAsStringSync('[]');
        expect(
          () => SiteContent.load(dir),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              contains('links.yaml'),
            ),
          ),
        );
      },
    );
  });

  group('tokens', () {
    test('renders every colour role and scale as a CSS variable', () {
      final String css = bundle.tokensCss;
      expect(css, contains(':root {'));
      expect(css, contains('${cssColorVar('background')}: #0F1115;'));
      expect(css, contains('${cssSpacingVar('md')}: 16px;'));
      expect(css, contains('${cssRadiusVar('lg')}: 16px;'));
      expect(css, contains('${cssFontSizeVar('heading')}: 28px;'));
      expect(css, contains('${cssFontWeightVar('bold')}: 700;'));
    });

    test('the site styles contain no hard-coded colours', () {
      final String css = bundle.styles
          .map((StyleRule r) => r.toCss())
          .join('\n');
      // Only the token block itself may carry hex values.
      final String withoutTokens = css.replaceFirst(
        RegExp(r':root \{[^}]*\}'),
        '',
      );
      expect(withoutTokens, isNot(matches(RegExp(r'#[0-9A-Fa-f]{3,8}\b'))));
    });
  });

  group('static site', () {
    test('writes index.html and copies web assets', () async {
      final Directory out = Directory.systemTemp.createTempSync('site_out_');
      addTearDown(() => out.deleteSync(recursive: true));
      await buildStaticSite(bundle, out, webDir: Directory('web'));
      final String html = File('${out.path}/index.html').readAsStringSync();
      expect(html, contains('AlteriOne'));
      expect(html, contains('--alteri-color-background'));
      expect(File('${out.path}/CNAME').readAsStringSync().trim(), 'alteri.one');
      expect(File('${out.path}/favicon.svg').existsSync(), isTrue);
      expect(File('${out.path}/robots.txt').existsSync(), isTrue);
    });
  });

  group('SSR', () {
    testServer('renders the home page with content and token CSS', (
      ServerTester tester,
    ) async {
      tester.pumpComponent(
        SiteApp(content: bundle.content, styles: bundle.styles),
      );
      final DocumentResponse response = await tester.request('/');

      expect(response.statusCode, 200);
      expect(response.body, contains('AlteriOne'));
      expect(response.body, contains(bundle.content.features.first.title));
      expect(
        response.body,
        contains(bundle.content.installation.first.command),
      );
      expect(response.body, contains(bundle.content.faq.first.question));
      expect(response.body, contains('--alteri-color-background'));
      expect(response.body, contains('<main'));
    });
  });
}
