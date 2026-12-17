// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:jaspr/dom.dart';

import 'tokens_css.dart';

/// Colour helper that reads a CSS variable rendered from `tokens.yaml`.
///
/// Using variables instead of literals keeps the site in step with the app:
/// a colour changes in `packages/design/tokens.yaml` and nowhere else.
Color color(String role) => Color.variable(cssColorVar(role));

/// Spacing helper in the token scale (`xs`, `sm`, `md`, `lg`, `xl`).
Unit space(String step) => Unit.variable(cssSpacingVar(step));

/// Radius helper in the token scale (`sm`, `md`, `lg`).
Unit radius(String size) => Unit.variable(cssRadiusVar(size));

/// Font size helper in the token scale (`caption`, `body`, `title`,
/// `heading`).
Unit fontSize(String name) => Unit.variable(cssFontSizeVar(name));

/// Font weight value in the token scale (`regular`, `medium`, `bold`).
///
/// The CSS `font-weight` property takes a number, so this returns the
/// `var()` expression for the `raw` map rather than a [FontWeight] enum.
String fontWeightCss(String name) => 'var(${cssFontWeightVar(name)})';

/// The global style sheet of the site.
///
/// The first rule is the `:root` block of CSS custom properties rendered from
/// `tokens.yaml`; the rest refer only to those variables.
List<StyleRule> siteStyles(String tokensCss) => <StyleRule>[
  _RawCssRule(tokensCss),
  css('*').styles(boxSizing: .borderBox),
  css('html').styles(raw: {'scroll-behavior': 'smooth'}),
  css('body').styles(
    margin: .zero,
    padding: .zero,
    color: color('textPrimary'),
    backgroundColor: color('background'),
    fontFamily: const .list(<FontFamily>[
      FontFamily('system-ui'),
      FontFamilies.sansSerif,
    ]),
    fontSize: fontSize('body'),
    lineHeight: 1.6.em,
  ),
  css('.ao-shell')
      .styles(display: .flex, flexDirection: .column, minHeight: 100.vh),
  css('.ao-container').styles(
    width: 100.percent,
    maxWidth: 960.px,
    margin: const .symmetric(horizontal: Unit.auto),
    padding: .symmetric(horizontal: space('lg')),
    boxSizing: .borderBox,
  ),
  css('.ao-header').styles(
    border: Border.only(
      bottom: BorderSide(color: color('border'), width: 1.px),
    ),
  ),
  css('.ao-header .ao-container').styles(
    display: .flex,
    flexDirection: .row,
    alignItems: .center,
    justifyContent: .spaceBetween,
    gap: .all(space('lg')),
    padding: .symmetric(vertical: space('md')),
  ),
  css('.ao-brand').styles(
    color: color('textPrimary'),
    fontSize: fontSize('title'),
    raw: {'font-weight': fontWeightCss('bold')},
    textDecoration: const TextDecoration(line: TextDecorationLine.none),
  ),
  css('.ao-nav').styles(
    display: .flex,
    flexDirection: .row,
    gap: .all(space('md')),
    flexWrap: .wrap,
  ),
  css('.ao-nav a').styles(
    color: color('textSecondary'),
    textDecoration: const TextDecoration(line: TextDecorationLine.none),
  ),
  css('.ao-main').styles(
    flex: const .grow(1),
    padding: .symmetric(vertical: space('xl')),
  ),
  css('.ao-hero').styles(padding: .only(bottom: space('xl'))),
  css('.ao-hero h1').styles(
    fontSize: fontSize('heading'),
    lineHeight: 1.2.em,
    margin: .only(bottom: space('md')),
  ),
  css('.ao-hero p').styles(
    color: color('textSecondary'),
    fontSize: fontSize('title'),
    maxWidth: 640.px,
  ),
  css('.ao-section').styles(padding: .only(bottom: space('xl'))),
  css('.ao-section h2').styles(
    fontSize: fontSize('title'),
    margin: .only(bottom: space('md')),
  ),
  css('.ao-grid').styles(
    display: .grid,
    gridTemplate: GridTemplate(
      columns: GridTracks(<GridTrack>[
        GridTrack.repeat(TrackRepeat.autoFit, <GridTrack>[
          GridTrack(TrackSize.minmax(TrackSize(240.px), const TrackSize.fr(1))),
        ]),
      ]),
    ),
    gap: .all(space('md')),
  ),
  css('.ao-card').styles(
    padding: .all(space('lg')),
    backgroundColor: color('surface'),
    border: Border.all(color: color('border'), width: 1.px),
    radius: .all(.circular(radius('md'))),
  ),
  css('.ao-card h3').styles(
    margin: .only(top: Unit.zero, bottom: space('sm')),
    color: color('textPrimary'),
  ),
  css('.ao-card p').styles(margin: .zero, color: color('textSecondary')),
  css('.ao-steps').styles(margin: .zero, padding: .zero, listStyle: .none),
  css('.ao-steps li').styles(
    display: .flex,
    flexDirection: .row,
    alignItems: .center,
    gap: .all(space('md')),
    padding: .symmetric(vertical: space('sm')),
    border: Border.only(
      bottom: BorderSide(color: color('border'), width: 1.px),
    ),
  ),
  css('.ao-label').styles(minWidth: 220.px, color: color('textSecondary')),
  css('code').styles(
    fontFamily: const .list(<FontFamily>[
      FontFamily('ui-monospace'),
      FontFamilies.monospace,
    ]),
    backgroundColor: color('surfaceAlt'),
    padding: .symmetric(horizontal: space('xs'), vertical: 2.px),
    radius: .all(.circular(radius('sm'))),
    fontSize: fontSize('body'),
  ),
  css('.ao-faq dt').styles(
    margin: .only(top: space('md')),
    raw: {'font-weight': fontWeightCss('bold')},
    color: color('textPrimary'),
  ),
  css('.ao-faq dd').styles(
    margin: .only(left: Unit.zero, bottom: space('md')),
    color: color('textSecondary'),
  ),
  css('.ao-footer').styles(
    border: Border.only(
      top: BorderSide(color: color('border'), width: 1.px),
    ),
    padding: .symmetric(vertical: space('lg')),
    color: color('textSecondary'),
  ),
  css('.ao-footer .ao-container').styles(
    display: .flex,
    flexDirection: .row,
    justifyContent: .spaceBetween,
    gap: .all(space('md')),
    flexWrap: .wrap,
  ),
  css('.ao-footer .ao-links').styles(
    display: .flex,
    flexDirection: .row,
    gap: .all(space('md')),
    flexWrap: .wrap,
  ),
  css('.ao-footer a').styles(color: color('textSecondary')),
  css.media(MediaQuery.screen(maxWidth: 640.px), <StyleRule>[
    css('.ao-header .ao-container')
        .styles(flexDirection: .column, alignItems: .start),
    css('.ao-steps li').styles(flexDirection: .column, alignItems: .start),
  ]),
];

/// A style rule whose CSS has already been rendered elsewhere.
final class _RawCssRule implements StyleRule {
  const new(this.css);

  final String css;

  @override
  String toCss([String indent = '']) => css;
}
