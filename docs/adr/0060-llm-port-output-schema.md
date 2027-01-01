# 0060. LlmPort carries an optional JSON output schema

- Status: Accepted
- Date: 2027-01-01

## Context

The `llama_cpp` provider declared `LlmCapabilities.constrainedOutput: false` and
never sent `response_format`, so structured output could not be used or verified
(issue #256). `LlmPort.complete` crossed the provider boundary with messages,
tools and an output token cap, but had no way to pass a JSON Schema to a
provider that constrains its reply. `LlmCapabilities.constrainedOutput` existed
with nothing behind it.

`llama-server` accepts the schema in the OpenAI shape
`response_format.json_schema.schema` and rejects a request that carries both
`json_schema` and `grammar` (docs/spec/providers.md section 12.3).

## Decision

`LlmPort.complete` takes an optional `Map<String, Object?>? outputSchema`
(`alteri_one_provider_api` 0.4.0). When it is non-null, a provider that supports
constrained output sends it as `response_format` with `type: json_schema` and
omits the key when the schema is null. `llama_cpp` sends the schema under
`response_format.json_schema.schema` and never sends `grammar`. Its `probe`
reports `constrainedOutput` by sending a short `response_format` request and
requiring a `200` reply whose content parses as JSON. `alteri_one_testkit`
scenario 8 passes an `outputSchema` and asserts the reply text parses as JSON
matching the schema.

## Alternatives

- **Provider-specific `constrainedOutput` method or option.** Rejected: an
  OpenAI-compatible server already uses `response_format`, and a separate method
  would split the port by capability instead of keeping one contract.
- **Send `grammar` (GBNF) instead of `response_format`.** Rejected: the server
  rejects `grammar` combined with `json_schema`, and the JSON Schema form is the
  portable OpenAI-compatible one.
- **Constrain through the prompt only.** Rejected: it is not enforcement; the
  schema must reach the server.

## Consequences

- `alteri_one_provider_api` moves to 0.4.0; every `LlmPort` implementer accepts
  the optional parameter and decorators forward it unchanged.
- A provider that cannot constrain output ignores `outputSchema`.
- The fake-server path is covered by conformance scenario 8; verifying
  `response_format` against a real `llama-server` build remains the manual
  release gate (T5, docs/spikes/m3-llamapulse-conformance.md).
