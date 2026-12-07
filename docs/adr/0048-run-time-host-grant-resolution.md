# 0048. Run-time host-grant resolution for loaded extensions

- Status: Accepted
- Date: 2026-12-07

## Context

[ADR-0030](0030-host-call-channel.md) gave a loaded extension a host-call
channel and attached one `HostApi` to its isolate transport at load time through
`LoadedExtension.attachHostApi`. That host was built from the owner approval
alone. The production composition root never installed a `HostApiFactory` after
the M6 server wiring, so a loaded extension's `host.request` was answered
`forbidden`: the channel existed, the per-run host for loaded extensions did
not. A `HostApi` built at load also cannot know the run's workspace root, run id,
journal/checkpoint seams, or shell allowlist, and the same loaded extension is
reused across every run of the process. ADR-0030 records the residual
explicitly.

The request arrives as a `host.request` frame on the isolate reply listener.
That listener's zone is fixed when the port is listened to and is never the zone
of the run body that called the extension, so a zone lookup inside
`_handleHostRequest` cannot see the run's `RunHostScope`. The caller side of the
call does see it.

## Decision

**Resolve the host from the ambient run scope, in the caller's zone.** Step 1
already publishes a `RunHostScope` around every run body through
`RunHostScope.run` and closes the scope when the body completes (normally or
with an error), whether or not the run has a workspace (`root` is nullable).
`IsolateLoadedExtension.call` reads `RunHostScope.current` before it sends the
call frame, increments an in-flight counter keyed by the scope **object**
(identity, not run id), and releases it in a `finally`/`whenComplete` path.
`call` is `async`, so a synchronous `ExtensionRejected` becomes a failed future
and the release always runs.

**Serve only an unambiguous request.** `_handleHostRequest` prunes scopes that
are already closed and serves a host only when exactly one non-closed scope has
a call in flight. With no scope, or with two (two concurrent runs on the same
loaded extension), it answers `forbidden` with a clear message. It never picks
one arbitrarily.

**The load-time grant is the permission set, nothing else.**
`ExtensionsBloc._register` passes the static owner-approved permissions to
`LoadedExtension.attachHostGrant`; `null` means deny all. The resolved host is
built by `RunHostScope.loadedHost(manifest.id, grant)`, which uses the verified
manifest id and exactly those permissions. The run contributes root
confinement, the run id, the journal/checkpoint seams, and the shell allowlist;
`loadedHost` never reads the built-in `workspace` grant. The host is cached by
scope identity, the previous host is closed when the scope changes, and
`drain()`/`kill()` close the cached host and clear the in-flight map.

**Deny-only narrowing by the run root.** The filesystem is confined to the
run's root, so a static `host.fs` grant can only be narrowed by the run, never
widened. In a run with no workspace the loaded extension gets its static grant
and never a filesystem root: an operation that reaches the file system fails
`invalid_path` at construction of the path.

**No run id on the wire.** The run id is not added to `CallFrame`,
`HostRequestFrame`, or any new frame. That would be a contracts change, and an
extension-supplied run id would be spoofable: the host already knows which call
it started, so it attributes from its own in-flight bookkeeping instead.

**Owner decisions.** The owner approved both rules in the review of this change
on 2026-12-07: (a) the run root narrows, never widens, a static grant
(deny-only); (b) in a run with no workspace a loaded extension receives its
static grant and never a filesystem root.

## Alternatives

- **Look up `RunHostScope.current` inside `_handleHostRequest`.** Rejected: the
  reply listener runs in the zone captured at `listen()`, not the caller's run
  zone, so the lookup is always `null`.
- **Attach one host per call by reusing the load-time static attachment.**
  Rejected: it has no run root, run id, or journal seam; a static attachment
  cannot represent two concurrent runs.
- **Pick the newest or first live scope.** Rejected: two runs can be open on one
  loaded extension, and picking one would serve host effects under the wrong run
  — the cross-run leak this ADR exists to prevent.
- **Put a run capability or run id on the frame.** Rejected: it changes the
  contracts frames and lets the extension choose its own attribution, which
  breaks the untrusted-content boundary and invariant 3.
- **Put `workspaceRoot` in a frame.** Rejected: the extension would supply its
  own confinement root, and the host would lose the single path-safety source.

## Consequences

- A loaded extension's host effects are journalled under the run id and appear
  in `RunView.changedFiles` and checkpoints, the same as the built-in workspace
  extension.
- `LoadedExtension.attachHostApi` is replaced by `attachHostGrant`; the dead
  `hostApiFactory` parameter is removed from `Daemon.start`, `runAlteriOne`,
  `_serve`, and `ExtensionsBloc.useHostApiFactory`.
- A host call is forbidden outside any run, after the run has ended, and when
  two runs are open on the same loaded extension. `drain()`/`kill()` close the
  cached host.
- Verified by the isolate-transport host-channel tests: the in-run success, the
  fail-closed paths, the built-in-grant security negative, cross-run
  attribution, two loaded extensions, resume, and the rootless chat run.

## Residuals

- The built-in `workspace` extension still gets one shared scope grant; a
  different per-built-in grant remains open as in ADR-0030.
- A call whose reply is abandoned after the agent loop's timeout can stay
  counted while the run is live. A late request from it is never served to a
  run that is not executing: a closed scope is pruned. It can, however, be
  served by another live run that is already serving the same extension, and
  the effects stay confined to that live run's root.
- Subtask calls run under the parent run's scope and run id; a subtask has no
  scope of its own.
- `memoryStore` through `HostApi.dispatch` still passes `runId: null`, so a
  loaded extension's memory write is not attributed to the run.
