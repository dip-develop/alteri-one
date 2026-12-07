# 0030. Extension→host call channel and `host.fs` subtree semantics

- Status: Accepted; refined by 0039 (shell allowlist enforcement; risk downgrade deferred); superseded in part by 0048 (run-time grant resolution for loaded extensions)
- Date: 2026-11-29

## Context

M5 gave a loaded extension a host-call surface (`HostApi`, ADR-0023) but no
wire channel: the SDK had no way to call back into the host, and the isolate
transport only routed host→extension frames. M6's `task` mode needs the
built-in `workspace` extension to read, write, create, delete, list, search, and
run commands in the run's workspace, and the same extension source must run
built-in and loaded (section 11.6 of `docs/spec/extensions.md`). Two things were
missing: a frame protocol for the extension→host direction, and a file-system
permission model that can express "this whole subtree" rather than one exact
path.

ADR-0023 fixed `readFile`/`writeFile` at an exact `host.fs:<path>` permission.
That is too fine-grained for a workspace: an extension granted `host.fs:/data`
would need one grant per file. The owner approved refining the grant to a
subtree match, and approved deferring the shell allowlist/risk-downgrade so
`shell` is always destructive in this step.

## Decision

The extension→host direction is a frame channel symmetric with the existing
host→extension frames (ADR-0022). `packages/contracts` gains three additive
schemantic frames — `HostRequestFrame` (`kind`/`id`/`op`/`args`),
`HostResultFrame` (`kind`/`id`/`result`), and `HostErrorFrame`
(`kind`/`id`/`code`/`message`) — with the kind strings `host.request`/
`host.result`/`host.error`. The wire bytes of the existing frames are unchanged.

`packages/sdk` exposes a `HostClient` on `ExtensionContext.host`
(`read`/`write`/`create`/`delete`/`list`/`search`/`shell`/`secret`/`netGet`/
`memoryStore`/`memoryRecall`, JSON-native values only) and a
`HostCallException`. In loaded mode a `_FrameHostClient` sends a
`HostRequestFrame` and completes the pending request when the matching
`host.result`/`host.error` arrives, tracking concurrent calls by correlation
id. In built-in mode a `HostApiClient` calls the core `HostApi` directly and
maps a core exception to the same `HostCallException`, so the two modes are
indistinguishable to the extension.

In `runtime/core`, `HostApi` (the `HostCallPort` application port) gains the
file-system and shell operations and a `dispatch(op, args)` entry point that
returns JSON-native values. The isolate transport routes each `host.request` to
the attached `HostCallPort` and replies `host.result`/`host.error`: an unattached
port answers `forbidden` (fail-closed), an unknown op or a rejected argv answers
`invalid_request`, a path escape answers `invalid_path`. `LoadedExtension`
gains `attachHostApi`, and `ExtensionsBloc` attaches a per-extension `HostApi`
built by a `HostApiFactory` once the owner approval is known.

`host.fs:<root>` is a subtree grant: a path is allowed when it equals the root
or starts with `root + '/'`, so `/data` covers `/data/a/b` but not the sibling
`/data2`. Path-safety lives in the core, never in the extension:
`resolveWorkspacePath` rejects any `..` segment and any path that resolves —
through a symlink — outside the root, throwing `invalid_path`. The `dart:io`
implementation (file system, `Process.start` shell, factory) lives in the
infrastructure layer; the application layer depends only on the seams.

`shell` runs an argument vector with no shell (`Process.start`, never
`sh -c`), rejects shell metacharacters as defense-in-depth, is always
`Risk.destructive` (so it is denied by default and needs `host.shell`), takes no
checkpoint, and is bounded by a timeout. The allowlist and risk-downgrade are
deferred to a later step.

## Alternatives

- **Keep `host.fs:<path>` exact (ADR-0023 unchanged).** Rejected: a workspace
  needs subtree grants; one grant per file does not scale and contradicts the
  run's `fsRoots` capability. This ADR refines ADR-0023 rather than editing it.
- **Reuse the `call`/`call.result` frames for host-calls.** Rejected: those
  frames are host→extension tool calls with a `tool` field; overloading them
  would blur the direction and the correlation model. A dedicated
  `host.request` keeps the two directions independent.
- **Expose the core `HostApi` type on `LoadedExtension`.** Rejected: it would
  make the domain port depend on the application layer. A domain `HostCallPort`
  seam keeps the transport on an abstraction.
- **Run `shell` through a shell with an allowlist.** Rejected for now: the owner
  deferred the allowlist; an argv-only `Process.start` with metacharacter
  rejection is the smaller, safer surface, and `shell` stays destructive.
- **Let the extension resolve its own paths.** Rejected: path-safety must be in
  the core; an extension that resolves paths could escape the root.

## Consequences

- `packages/contracts` (minor bump) gains the three host frames and
  `ApiErrorCode.invalidPath`; `packages/sdk` (minor bump) gains `HostClient`,
  `HostCallException`, and `ExtensionContext.host`.
- `runtime/core` gains `HostCallPort`, the extended `HostApi`, a
  `HostApiFactory` (with a `dart:io` `DaemonHostApiFactory`), the
  `resolveWorkspacePath` guard, and host-request routing in the isolate
  transport; `LoadedExtension.attachHostApi` is fail-closed by default.
- The built-in and loaded paths share one JSON mapping and one error mapping, so
  the parity requirement (section 11.6) holds by construction; this is verified
  by the built-in parity test and the isolate-transport host-channel tests.
- The shell allowlist and risk-downgrade remain open; until they land every
  `shell` call is destructive and denied without `host.shell`.
- The production `HostApiFactory` is wired per run (M6 Step 15): the daemon
  publishes a `RunHostScope` (root, run id, transcript, `HostEffectJournal`,
  `StoreCheckpointRecorder`) as a zone value around each run, and a built-in
  extension's default host client resolves the real `HostApi` from it on the
  first host-call. A run outside a task workspace (a chat run, or a test that
  never enters the scope) leaves the scope absent and the host fail-closed.
- Residual: the scope names a single built-in extension (`workspace`, the only
  built-in that makes host-calls in the MVP) with one `host.fs:<root>` grant.
  Resolving a different grant per built-in extension, and a per-run host for
  *loaded* extensions (whose `HostApi` is attached once at load, not per run),
  remain open; the loaded path stays fail-closed until that lands.
