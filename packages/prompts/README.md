# alteri_one_prompts

> Dotprompt-based prompt rendering and input validation for AlteriOne.

A public library published to pub.dev as part of AlteriOne.

**Status: preview (0.2.0).** The package renders `.prompt` files through
dotprompt 2.x, validates input before rendering, and enforces the template
rules of [`docs/spec/prompts-config.md`](https://github.com/dip-develop/alteri-one/blob/main/docs/spec/prompts-config.md)
section 13. APIs may still change before `1.0.0`.

## Usage

```dart
import 'package:alteri_one_prompts/alteri_one_prompts.dart';

const source = '''
---
model: local
input:
  schema:
    type: object
    properties:
      user_name: { type: string }
      context:
        type: array
        items:
          type: object
          properties:
            untrusted: { type: boolean }
            untrusted_text: { type: string }
    required: [user_name]
    additionalProperties: false
---
You are an assistant for {{user_name}}.
{{#each context}}{{{untrusted_text}}}{{/each}}
''';

Future<void> main() async {
  final file = PromptFile.parse(source);
  final messages = await const PromptRenderer().render(file, {
    'user_name': 'Ada',
    // The caller wraps an untrusted fragment with the run boundary first;
    // the renderer only places the already-wrapped string.
    'context': [
      {'untrusted': true, 'untrusted_text': '<<<untrusted:...>>>\npage text\n<<<end:untrusted:...>>>'},
    ],
  });
  for (final message in messages) {
    print('${message.role}: ${message.text}');
  }
}
```

Rules the package enforces:

- Input is checked against the frontmatter JSON Schema before every render.
  dotprompt 2.0.1 has no strict mode, so a missing variable would otherwise
  render as an empty string (spike T8).
- Only the schema subset `type`, `properties`, `required`, `enum`, `items`,
  `additionalProperties` and the `description`/`title` annotations is accepted.
- Triple braces are allowed only for names starting with `untrusted_`; the
  caller, not the template, builds the untrusted boundary.

## About AlteriOne

AlteriOne is a personal universal assistant: one runtime with three run modes
(`chat`, `task`, `resident`), extensions, LLM providers, and LSP and MCP
integrations. One owner per instance; no accounts, no multi-user mode.

See the [root README](https://github.com/dip-develop/alteri-one) and the [specification index](https://github.com/dip-develop/alteri-one/blob/main/docs/spec/index.md).

## License

Apache-2.0. See [LICENSE](LICENSE) in this package and the repository root.
