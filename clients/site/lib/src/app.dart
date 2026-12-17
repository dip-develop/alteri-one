// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:jaspr/dom.dart';
import 'package:jaspr/server.dart';

import 'content.dart';

/// The alteri.one home page.
///
/// Rendered on the server only: the page has no client-side state, so no
/// `@client` component and no client entrypoint are needed.
final class SiteApp extends StatelessComponent {
  const new({required this.content, required this.styles, super.key});

  /// The YAML content shown on the page.
  final SiteContent content;

  /// The global style rules of the site.
  final List<StyleRule> styles;

  @override
  Component build(BuildContext context) {
    return Document(
      title: 'AlteriOne — a personal universal assistant',
      lang: 'en',
      meta: const <String, String>{
        'description':
            'AlteriOne: one runtime with chat, task, and resident modes, '
            'one journal, one permission model, and one set of extensions. '
            'A personal assistant for one owner.',
      },
      styles: styles,
      head: <Component>[
        const link(rel: 'icon', type: 'image/svg+xml', href: '/favicon.svg'),
      ],
      body: div(classes: 'ao-shell', <Component>[
        _SiteHeader(content.links),
        Component.element(
          tag: 'main',
          classes: 'ao-main',
          children: <Component>[
            div(classes: 'ao-container', <Component>[
              const _Hero(),
              _Features(content.features),
              _Installation(content.installation),
              _Faq(content.faq),
            ]),
          ],
        ),
        _SiteFooter(content.links),
      ]),
    );
  }
}

final class _SiteHeader extends StatelessComponent {
  const new(this.links);

  final List<SiteLink> links;

  @override
  Component build(BuildContext context) {
    return header(classes: 'ao-header', <Component>[
      div(classes: 'ao-container', <Component>[
        const a(classes: 'ao-brand', href: '/', <Component>[
          .text('AlteriOne'),
        ]),
        nav(classes: 'ao-nav', <Component>[
          for (final SiteLink link in links)
            a(href: link.href, <Component>[.text(link.label)]),
        ]),
      ]),
    ]);
  }
}

final class _Hero extends StatelessComponent {
  const new();

  @override
  Component build(BuildContext context) {
    return const section(classes: 'ao-hero', <Component>[
      h1(<Component>[.text('One runtime. Chat, task, and resident.')]),
      p(<Component>[
        .text(
          'A personal universal assistant that runs on your own machine: '
          'one journal, one memory, one permission model, and one set of '
          'extensions. One owner, no accounts.',
        ),
      ]),
    ]);
  }
}

final class _Features extends StatelessComponent {
  const new(this.features);

  final List<Feature> features;

  @override
  Component build(BuildContext context) {
    return section(classes: 'ao-section', <Component>[
      const h2(<Component>[.text('What it does')]),
      div(classes: 'ao-grid', <Component>[
        for (final Feature feature in features)
          article(classes: 'ao-card', <Component>[
            h3(<Component>[.text(feature.title)]),
            p(<Component>[.text(feature.body)]),
          ]),
      ]),
    ]);
  }
}

final class _Installation extends StatelessComponent {
  const new(this.steps);

  final List<InstallStep> steps;

  @override
  Component build(BuildContext context) {
    return section(classes: 'ao-section', <Component>[
      const h2(<Component>[.text('Get started')]),
      ul(classes: 'ao-steps', <Component>[
        for (final InstallStep step in steps)
          li(<Component>[
            span(classes: 'ao-label', <Component>[.text(step.label)]),
            code(<Component>[.text(step.command)]),
          ]),
      ]),
    ]);
  }
}

final class _Faq extends StatelessComponent {
  const new(this.entries);

  final List<FaqEntry> entries;

  @override
  Component build(BuildContext context) {
    return section(classes: 'ao-section', <Component>[
      const h2(<Component>[.text('Questions')]),
      dl(classes: 'ao-faq', <Component>[
        for (final FaqEntry entry in entries) ...<Component>[
          dt(<Component>[.text(entry.question)]),
          dd(<Component>[.text(entry.answer)]),
        ],
      ]),
    ]);
  }
}

final class _SiteFooter extends StatelessComponent {
  const new(this.links);

  final List<SiteLink> links;

  @override
  Component build(BuildContext context) {
    return footer(classes: 'ao-footer', <Component>[
      div(classes: 'ao-container', <Component>[
        const span(<Component>[.text('AlteriOne — Apache-2.0')]),
        div(classes: 'ao-links', <Component>[
          for (final SiteLink link in links)
            a(href: link.href, <Component>[.text(link.label)]),
        ]),
      ]),
    ]);
  }
}
