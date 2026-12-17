// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:jaspr/server.dart';

import 'app.dart';
import 'site_bundle.dart';

/// Initializes Jaspr with the style rules of [bundle].
///
/// The site passes its styles directly instead of using the
/// `jaspr_builder`-generated options file (section 21); this call must happen
/// once before any SSR render.
void initializeSite(SiteBundle bundle) {
  Jaspr.initializeApp(options: ServerOptions(styles: () => bundle.styles));
}

/// Renders the home page of [bundle] to a complete HTML document.
///
/// Throws a [StateError] when the SSR response is not 200.
Future<String> renderSiteHtml(SiteBundle bundle) async {
  final ResponseLike response = await renderComponent(
    SiteApp(content: bundle.content, styles: bundle.styles),
    request: Request('GET', Uri.parse('https://alteri.one/')),
  );
  if (response.statusCode != 200) {
    throw StateError('SSR returned ${response.statusCode}');
  }
  return utf8.decode(response.body);
}
