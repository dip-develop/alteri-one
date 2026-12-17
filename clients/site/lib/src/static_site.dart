// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'site_bundle.dart';
import 'ssr.dart';

/// Renders [bundle] to static files in [outDir] for GitHub Pages.
///
/// Writes `index.html` from the SSR page and copies [webDir] (the `CNAME`,
/// favicon, and robots file) beside it. The site has no client bundle, so
/// this is the whole build. Throws a [StateError] when the SSR render does
/// not return 200.
Future<void> buildStaticSite(
  SiteBundle bundle,
  Directory outDir, {
  required Directory webDir,
}) async {
  final String html = await renderSiteHtml(bundle);
  if (html.isEmpty) {
    throw StateError('build_static: SSR returned an empty page');
  }
  outDir.createSync(recursive: true);
  File('${outDir.path}/index.html').writeAsStringSync(html);
  for (final FileSystemEntity entity in webDir.listSync(recursive: true)) {
    if (entity is! File) continue;
    final String relative = entity.path.substring(webDir.path.length + 1);
    final File target = File('${outDir.path}/$relative');
    target.parent.createSync(recursive: true);
    entity.copySync(target.path);
  }
}
