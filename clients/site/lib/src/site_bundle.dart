// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';
import 'dart:isolate';

import 'package:alteri_one_design/tokens.dart';
import 'package:jaspr/dom.dart';

import 'content.dart';
import 'styles.dart';
import 'tokens_css.dart';

/// Everything the site renders: the YAML content and the style rules built
/// from the design tokens.
final class SiteBundle {
  new({required this.content, required this.styles, required this.tokensCss});

  /// Loads the site from the package's `content/` directory and the
  /// `packages/design/tokens.yaml` of the same checkout.
  ///
  /// The token file is found through the `package:alteri_one_design` URI so
  /// the site does not depend on the working directory.
  static Future<SiteBundle> load({Directory? contentDir}) async {
    final Directory content =
        contentDir ?? Directory(_join(await _packageRoot(), 'content'));
    final String tokensSource = File(
      _join(await _designPackageRoot(), 'tokens.yaml'),
    ).readAsStringSync();
    final TokenSpec spec = TokenSpec.parse(tokensSource);
    final String css = renderTokensCss(spec);
    return SiteBundle(
      content: SiteContent.load(content),
      styles: siteStyles(css),
      tokensCss: css,
    );
  }

  final SiteContent content;
  final List<StyleRule> styles;
  final String tokensCss;
}

String _join(String root, String child) =>
    root.endsWith('/') ? '$root$child' : '$root/$child';

String _parent(String path) {
  final int slash = path.lastIndexOf('/');
  return slash < 0 ? path : path.substring(0, slash);
}

/// The root of the `alteri_one_site` package, found through its own library.
Future<String> _packageRoot() async {
  final String library = await _libraryFile(
    'package:alteri_one_site/alteri_one_site.dart',
  );
  // lib/alteri_one_site.dart -> the package root is the parent of lib/.
  return _parent(_parent(library));
}

Future<String> _designPackageRoot() async {
  final String library = await _libraryFile(
    'package:alteri_one_design/tokens.dart',
  );
  // lib/tokens.dart -> the package root is the parent of lib/.
  return _parent(_parent(library));
}

Future<String> _libraryFile(String uri) async {
  final Uri? resolved = await Isolate.resolvePackageUri(Uri.parse(uri));
  if (resolved == null || resolved.scheme != 'file') {
    throw StateError('cannot resolve $uri to a file');
  }
  return resolved.toFilePath();
}
