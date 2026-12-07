# 10. Contracts and schemas

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 10.1 Principles

- Everything that crosses a process boundary is JSON. Inside a process, the domain works with Dart types.
- Schemas are described once as Dart classes, and schemantic generates the JSON Schema.
- Picoschema is not used anywhere: not for configuration, manifests, the protocol, or prompts.
- DTOs and domain entities are separate. Mapping happens at the boundary in `interface/`.
- The exception is `ToolSpec` and `Risk`. They form the public language of extensions and are used directly.

## 10.2 schemantic

A model is described by an abstract class with a `$` prefix. schemantic generates the class, `toJson`, `fromJson`, `jsonSchema()`, and an asynchronous `validate`.

```dart
// alteri_one_contracts/lib/src/run.dart
@Schema()
abstract class $Run {
  String get id;
  String get profile;
  RunState get state;
  @Field(name: 'session_id')
  String? get sessionId;
  String? get result;
  DateTime get createdAt;
}
```

[VERIFY: exact annotation syntax (`@Schema`, `@Field`, `defaultValue`, `enumValues`) and support for the `@AnyOf` discriminator, checked against the schemantic `^1.0.0` documentation in spike T2.]

Known limitations:
- `@Field(name:)` is set on every field. There is no automatic snake_case conversion, so field names are written explicitly.
- Sealed hierarchies with a `type` discriminator are not described by schemantic. `AgentEvent` is written by hand.
- For `Map<String, Object?>` without a fixed schema (for example, a tool's `inputSchema`), a raw JSON Schema is used as a `Map`.
- `additionalProperties: false` is not documented for generated classes. The configuration loader rejects unknown keys (section 14).
- Dart enums: use `enumValues` on a string field, or a custom serializer. Verified in spike T2.
- `validate` is asynchronous and is called with `await`.

## 10.3 Protocol DTOs

Generated with schemantic today:
- `ServerInfo`.
- `ExtensionManifest`, `ExtensionProvides` (with the additive `observes` field, ADR-0027).
- The extension message frames `HelloFrame`, `CallFrame`, `CallResultFrame`, `CallErrorFrame`, `CancelFrame`, `EventFrame` (schemantic models, ADR-0022).

Interim hand-written, not schemantic-generated; the DTOs here become schemantic in T2 ([ADR-0027](../adr/0027-contracts-observes-state-topic-manifest-schema.md) defers `ToolSpec` to its own task):
- `RunCreateRequest` (a local wire DTO in `runtime/core`, carrying the additive `mode` field, default `task`; a triggered run sets the profile's mode, [ADR-0037](../adr/0037-triggered-run-creation-and-service-install.md)). `PairRequest` and `PairResponse` are the same local seam in `runtime/core`; the approval request and decision views are `ApprovalRequestView` and `ApprovalDecisionView` there too.
- `ApiError { code, message, details }`.
- `ToolSpec` (with the `untrustedOutput` field, default `true`).
- `StateTopic` (a plain enum, promoted into contracts so the host and the SDK share one definition, ADR-0027).

These are core domain classes, not contracts DTOs:
- `Run`, `Invocation` (without tool input and output).
- `MemoryEntry`, `MemoryDraft`, `MemoryQuery`.

Error codes are constants in `alteri_one_contracts`. A client must treat an unknown code as a generic error. Error messages never contain secrets or fragments of prompts.

| Code | HTTP status | Meaning |
|---|---|---|
| `run_not_found` | 404 | run not found |
| `trigger_not_found` | 404 | trigger not found |
| `approval_conflict` | 409 | a decision has already been made |
| `forbidden` | 403 | insufficient scope |
| `unauthorized` | 401 | missing or invalid token |
| `shutting_down` | 503 | the daemon is stopping |
| `invalid_request` | 400 | validation failed |
| `invalid_path` | 400 | a host file-system path escaped the run's roots or contained `..` |
| `extension_unavailable` | 503 | the extension is unloaded or has crashed |
| `budget_exceeded` | — | reserved for the `budgetExceeded` run state; budget exhaustion is not an HTTP status and is never `429` |

## 10.4 Protocol events (hand-written)

```dart
sealed class AgentEvent {
  const AgentEvent({required this.at, this.seq});
  final DateTime at;
  final int? seq;   // null for ephemeral events

  factory AgentEvent.fromJson(Map<String, Object?> json) => switch (json['type']) {
        'run.started' => RunStarted.fromJson(json),
        'run.delta' => RunDelta.fromJson(json),
        'run.finished' => RunFinished.fromJson(json),
        'approval.requested' => ApprovalRequested.fromJson(json),
        'approval.resolved' => ApprovalResolved.fromJson(json),
        'extension.state' => ExtensionStateChanged.fromJson(json),
        'trigger.state' => TriggerStateChanged.fromJson(json),
        'trigger.fired' => TriggerFired.fromJson(json),
        'server.shutdown' => ServerShutdown(at: DateTime.parse(json['at']! as String)),
        _ => UnknownEvent.fromJson(json),   // a new type does not break an older client
      };
}

final class RunStarted extends AgentEvent {
  const RunStarted({required super.at, super.seq, required this.runId, required this.profile});
  final String runId;
  final String profile;
  factory RunStarted.fromJson(Map<String, Object?> j) => RunStarted(
        at: DateTime.parse(j['at']! as String),
        seq: j['seq'] as int?,
        runId: j['run_id']! as String,
        profile: j['profile']! as String,
      );
}
// The remaining subtypes follow the same pattern.
```

Subtypes are in the same library (a requirement of `sealed`). They use classic constructors.

`trigger.state` (`TriggerStateChanged`) and `trigger.fired` (`TriggerFired`) are part of the switch. An older client that does not know them falls through to `UnknownEvent`, so adding them is additive ([ADR-0036](../adr/0036-trigger-configuration-persistence-webhook.md)).

Rules: `run.delta` is ephemeral (`seq == null`) and is not replayed. Every other event that changes state is written to the journal first and receives a `seq`; for the run-lifecycle and approval events that `seq` is the one the `kind: lifecycle` journal record received, so the "written first, receives a `seq`" rule is literally true (section 15.1 of `storage.md`, [ADR-0021](../adr/0021-run-lifecycle-journal-record.md)).

## 10.5 Extension manifest (YAML)

```yaml
id: weather
version: 1.2.0
contract: 2.0.0          # alteri_one_contracts version the extension was built against
sdk: 3.14.0              # exact Dart SDK version used to build the snapshot
target: linux-x64
observes: [runs]           # StateTopic names the extension observes; additive, also accepted inside `provides` (ADR-0027)
provides:
  tools: [forecast]
  triggers: [daily_digest]
  channels: []
  context: []
  memory_backend: false
  skills: []
  observes: [runs]            # StateTopic names the extension observes (ADR-0027)
permissions:
  - net:api.open-meteo.com
  - host.memory.write    # only if the extension writes memory
sha256: "..."            # illustrative; the real value is the hash of the .aot snapshot
signature: "..."         # illustrative; the real value is Ed25519 over the canonical JSON without the signature field
key_id: owner-2026       # trust-entry identifier that selects the verifying key in trust.yaml
```

The manifest is validated against the JSON Schema generated by schemantic. The signature is computed over the canonical JSON produced from the parsed YAML. The schema keeps `key_id` optional so an older manifest still parses, while the loaded-extension verifier requires it to select the trust entry. The `sdk`, `target`, and `contract` fields are informational: the build records them, but the verifier does not compare them against the host.

The on-disk sidecar is `<module>.json` (the YAML above shows the field shape) and is a build artefact: `alterione build` assembles it from the extension's `extension.yaml` and the recording harness, and `tools/signing build-module` adds `sha256`, `key_id`, and `signature`. An author does not write or sign it ([section 11.7](extensions.md), [ADR-0046](../adr/0046-extension-declaration-and-module-build.md)).
