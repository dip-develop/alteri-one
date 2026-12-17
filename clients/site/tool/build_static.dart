// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Renders the site to static files for GitHub Pages.
///
/// The page is rendered once by the SSR component and written as
/// `index.html`; the `web/` directory (favicon, robots, CNAME) is copied
/// next to it. There is no client bundle: the site is static.
library;

import 'dart:io';

import 'package:alteri_one_site/alteri_one_site.dart';

Future<void> main(List<String> args) async {
  final String outputDir = args.isEmpty ? 'build/site' : args.first;
  final SiteBundle bundle = await SiteBundle.load();
  initializeSite(bundle);
  await buildStaticSite(bundle, Directory(outputDir), webDir: Directory('web'));
  if (!File('$outputDir/index.html').existsSync()) {
    stderr.writeln('build_static: index.html was not written');
    exitCode = 1;
  }
}
