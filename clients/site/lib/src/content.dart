// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:yaml/yaml.dart';

/// A feature shown on the site: a title and one sentence of what it does.
final class Feature {
  new({required this.title, required this.body});

  final String title;
  final String body;
}

/// One installation target: a label and the command or path it uses.
final class InstallStep {
  new({required this.label, required this.command});

  final String label;
  final String command;
}

/// A link in the header or footer.
final class SiteLink {
  new({required this.label, required this.href});

  final String label;
  final String href;
}

/// A frequently asked question and its answer.
final class FaqEntry {
  new({required this.question, required this.answer});

  final String question;
  final String answer;
}

/// The YAML content of the site.
///
/// The content lives in `content/*.yaml` under the package root. The model
/// is plain Dart so the components stay free of YAML details.
final class SiteContent {
  new({
    required this.features,
    required this.installation,
    required this.links,
    required this.faq,
  });

  /// Loads `features.yaml`, `installation.yaml`, `links.yaml`, and
  /// `faq.yaml` from [contentDir].
  ///
  /// Throws a [FormatException] naming the file when a document is missing,
  /// malformed, or lacks a required field.
  factory load(Directory contentDir) {
    return SiteContent(
      features: _parseList(
        _read(contentDir, 'features.yaml'),
        'features.yaml',
        (Map<Object?, Object?> map, String origin) {
          return Feature(
            title: _string(map, 'title', origin),
            body: _string(map, 'body', origin),
          );
        },
      ),
      installation: _parseList(
        _read(contentDir, 'installation.yaml'),
        'installation.yaml',
        (Map<Object?, Object?> map, String origin) {
          return InstallStep(
            label: _string(map, 'label', origin),
            command: _string(map, 'command', origin),
          );
        },
      ),
      links: _parseList(_read(contentDir, 'links.yaml'), 'links.yaml', (
        Map<Object?, Object?> map,
        String origin,
      ) {
        return SiteLink(
          label: _string(map, 'label', origin),
          href: _href(map, origin),
        );
      }),
      faq: _parseList(_read(contentDir, 'faq.yaml'), 'faq.yaml', (
        Map<Object?, Object?> map,
        String origin,
      ) {
        return FaqEntry(
          question: _string(map, 'question', origin),
          answer: _string(map, 'answer', origin),
        );
      }),
    );
  }

  /// The package root: the directory holding `pubspec.yaml` and `content/`.
  static Directory get categoryRoot => Directory.current;

  final List<Feature> features;
  final List<InstallStep> installation;
  final List<SiteLink> links;
  final List<FaqEntry> faq;
}

String _read(Directory dir, String name) {
  final File file = File('${dir.path}/$name');
  if (!file.existsSync()) {
    throw FormatException('$name: missing content file');
  }
  return file.readAsStringSync();
}

List<T> _parseList<T>(
  String source,
  String origin,
  T Function(Map<Object?, Object?> map, String origin) parse,
) {
  final Object? document;
  try {
    document = loadYaml(source);
  } on YamlException catch (error) {
    throw FormatException('$origin: invalid YAML: ${error.message}');
  }
  if (document is! YamlList) {
    throw FormatException('$origin: the document must be a list');
  }
  return document
      .map<T>((Object? item) {
        if (item is! YamlMap) {
          throw FormatException('$origin: every entry must be a mapping');
        }
        return parse(item, origin);
      })
      .toList(growable: false);
}

String _string(Map<Object?, Object?> map, String key, String origin) {
  final Object? value = map[key];
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$origin: "$key" must be a non-empty string');
  }
  return value;
}

String _href(Map<Object?, Object?> map, String origin) {
  final String value = _string(map, 'href', origin);
  final Uri? uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme.isEmpty &&
              !value.startsWith('/') &&
              !value.startsWith('#')) &&
          !value.startsWith('https://') &&
          !value.startsWith('http://')) {
    throw FormatException(
      '$origin: "href" must be an absolute URL, a root path, or an anchor',
    );
  }
  return value;
}
