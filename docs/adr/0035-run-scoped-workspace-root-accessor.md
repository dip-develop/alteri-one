# 0035. Run-scoped workspace root accessor

- Status: Accepted; refined by 0054 (loaded-extension `workspaceRoot()` stays null)
- Date: 2026-12-03

## Context

M6 gave a built-in extension a run-scoped host through the ambient
`RunHostScope` zone ([ADR-0030](0030-host-call-channel.md)), but the
`ExtensionContext` surface ([ADR-0024](0024-extension-sdk-public-api.md))
carried no way to read the current run's workspace root. M7's `lsp` extension
needs the root to build `rootUri` for `initialize`, to confine `lsp__apply_edit`
to the workspace, and to resolve relative document paths; the same extension
source must run built-in and loaded (section 11.6 of
`docs/spec/extensions.md`). The M7 Step 8 design asked how the root reaches the
extension: a constructor argument fixed at load time, or a run-scoped accessor.

A constructor argument is wrong for a built-in extension: one instance is
registered once at build composition and serves every run, so a root captured at
construction would be stale or absent for later runs. The root is a property of
the run, not of the extension instance.

A second, latent problem surfaced while wiring the official build. The generated
`bin/main.dart` registered every built-in extension with
`const ${ExtensionClass}().register(ctx)`. `McpExtension` (enabled in
`official`, M8 Step 12) and `LspExtension` (M7 Step 8) both have non-const
constructors because they hold a mutable engine as a `final` field, so the
generated official `main.dart` would not compile. No test or spec requires the
`const`.

## Decision

`ExtensionContext` gains `String? workspaceRoot()`: it returns the current run's
workspace root, or `null` outside a task run (a chat run, or before any run
exists). The accessor is additive; a default is not possible on an interface, so
external `ExtensionContext` implementers must add it (packages/sdk minor).

The two modes differ only in transport, never in shape:

- **Built-in mode** — `BuiltInExtensionContext.workspaceRoot()` reads
  `RunHostScope.current?.root` (the ADR-0030 zone the daemon publishes around
  each run). A run outside a task workspace leaves the scope absent and the
  accessor returns `null` (fail-closed).
- **Loaded mode** — the `_Context` returns `null`: the AOT module is registered
  before any run and the frame protocol carries no root, so a loaded `lsp`
  extension refuses rather than guessing one (fail-closed).

`LspExtension` reads the root lazily per call through `ctx.workspaceRoot()`, so a
single instance serves every run and each tool call resolves the root of the run
it executes in. Its constructor is a non-const no-arg constructor: the mutable
per-registration engine is a `final` field, and Dart forbids a `const`
constructor on a class with a non-const-initialized field. The `lsp` configuration
block the extension reads at registration is delivered by the host through
`ctx.config('lsp')` as described in
[ADR-0034](0034-extension-configuration-delivery.md).

The build code generator no longer emits `const` before a built-in extension's
constructor: it emits `${ExtensionClass}().register(ctx)`. This fixes the latent
compile error for `McpExtension` and `LspExtension` and is required by no test
or spec.

## Alternatives

- **A constructor-supplied root.** Rejected: a built-in extension is registered
  once and serves every run, so a root fixed at construction is stale or absent
  for later runs; the root is run-scoped, not instance-scoped.
- **A `const` built-in extension (the previous codegen).** Rejected: it cannot
  hold the mutable engine `McpExtension` and `LspExtension` need, and the
  generated official `main.dart` would not compile. Nothing requires the
  `const`.
- **Deliver the root in a frame (loaded mode).** Rejected for the MVP: the frame
  protocol carries no root and the loaded module registers before any run; the
  loaded path stays fail-closed until a per-run host for loaded extensions lands
  (the residual already noted in ADR-0030).

## Consequences

- `packages/sdk` (minor) gains `ExtensionContext.workspaceRoot()`; the built-in
  `BuiltInExtensionContext` resolves it from `RunHostScope.current?.root` and the
  loaded `_Context` returns `null`.
- `extensions/lsp` (minor) reads the root lazily per call and has a non-const
  no-arg constructor; a tool call outside a run with a root throws rather than
  guessing one.
- `runtime/bin` codegen emits a non-`const` registration, so a built-in
  extension with a non-const constructor (`McpExtension`, `LspExtension`)
  compiles in the generated `main.dart`; the official build now ships `lsp` and
  `mcp`, verified by the updated `build_smoke_test.dart` (string assertions and,
  under `ALTERIONE_BUILD_COMPILE=1`, a full official compile).
- Backward compatible: an older extension that never calls `workspaceRoot()` is
  unaffected; the accessor is additive.
- Residual: the loaded path returns `null` (fail-closed); a per-run host for
  loaded extensions remains open, as recorded in
  [ADR-0030](0030-host-call-channel.md). The `lsp__apply_edit` plan/checkpoint
  semantics are specified in section 28.2 and task-mode section 29.2, not here.
