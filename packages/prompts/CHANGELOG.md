# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.2.0

- **Breaking change (pre-1.0 minor)**: the package now renders prompts instead of
  being a scaffold.
- `PromptFile.parse` reads the model, the input JSON Schema and the template
  from a `.prompt` file, and rejects missing or non-map frontmatter, an empty
  template, and any JSON Schema keyword outside the supported subset.
- `InputValidator` checks input against the schema before rendering; errors name
  the field path and never repeat a value.
- `PromptRenderer` renders `{{ }}`, `{{{ }}}`, `{{#each}}`, `{{#if}}` and role
  sections through dotprompt 2.x and returns `RenderedMessage`s. Untrusted
  fragments must arrive already wrapped by the caller; the renderer does not
  build or re-implement the boundary.
- `TemplateLinter` rejects triple braces for any variable that does not start
  with `untrusted_`.
- Spike T8: dotprompt 2.0.1 has no strict mode, so a missing variable renders as
  an empty string; the explicit pre-render schema check is the guard.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.
