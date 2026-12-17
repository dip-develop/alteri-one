// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The server entry point of the site: renders [SiteApp] with SSR.
///
/// The site is static (no `@client` components), so there is no client
/// entry point. Jaspr is initialized with the site's own style rules instead
/// of the `jaspr_builder`-generated options file: `jaspr_builder` 0.23.5
/// requires analyzer 12 while the workspace pins analyzer 14.
library;

import 'package:jaspr/server.dart';

import 'alteri_one_site.dart';

Future<void> main() async {
  final SiteBundle bundle = await SiteBundle.load();
  Jaspr.initializeApp(options: ServerOptions(styles: () => bundle.styles));
  runApp(SiteApp(content: bundle.content, styles: bundle.styles));
}
