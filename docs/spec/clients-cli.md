# 19–21. CLI, clients, website

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 19. CLI `alterione`

`alteri_one_cli` is a library of commands with no dependency on the core. `alteri_one_bin` builds the binary from the CLI and the `serve` command from the core. Personal builds get the same CLI.

```text
alterione serve                          start the daemon (foreground); the mode comes from the configuration
alterione status
alterione run "text" [--mode chat|task|resident] [--profile X] [--follow]
alterione chat
alterione watch                          live event stream; approvals in the terminal
alterione doctor
alterione build <dir> [--key-id <id>] [--install]  build a personal build from distribution.yaml
alterione runs ls | show <id> | cancel <id> | pause <id> | resume <id> | checkpoints <id> | restore <id> <checkpoint>
alterione service install | uninstall | status [--binary <path>]
alterione triggers ls | enable <id> | disable <id>
alterione help
```

Post-MVP (not implemented): `alterione approvals`, `alterione ext`, `alterione memory`, `alterione config`, `alterione pair`, `alterione devices`, `alterione context`, and `alterione logs`.

Rules:
- `--json` is available for scripts. Exit codes: 0 success, 1 generic failure, 2 usage error, 3 daemon unavailable, 4 authentication error, 5 configuration error.
- If the daemon is not running, the CLI reports it and suggests the start command. It never starts a second core.
- `alterione doctor` checks: the daemon is reachable, the token and its scopes, the configuration is loaded, extension signatures (or `skipped`), the registered providers, that `llama-server` exposes no built-in tools (`GET /tools`, or `skipped` when no base URL is available), and the `distribution.yaml` match (`skipped` when the running daemon cannot read the build-time file). TLS and token-strength checks are post-MVP.
- `alterione runs resume` resumes a `task` run from the transcript ([ADR-0029](../adr/0029-transcript-ownership.md)).
- `alterione run --mode` (default `task`) is sent to the daemon as the run mode and also selects the default profile when `--profile` is absent; `alterione chat` always sends `mode: chat`. `--profile` does not select execution: the daemon runs its loaded profile.
- `alterione build` requires `--key-id <id>` as soon as the distribution has a `load: runtime` entry; the id must name a key in the verifier's `trust.yaml`, and an unknown or revoked key, or a private key that does not match it, fails the build with exit 5. Omitting the flag for such a distribution, or giving it an empty value, is a usage error (exit 2). `--install` is a boolean (exit 2 if it carries a value): it copies the verified signed pairs to `<data>/extensions` after every module built, and never creates the owner approval file. A missing `distribution.yaml`, signing key, or trust anchor is also exit 5.
- `alterione service install --binary <path>` requires an absolute path for the host platform (a leading `/` on Unix, a drive letter such as `C:\` or a UNC prefix `\\` on Windows); a relative or empty value is a usage error (exit 2). Without the flag the service runs the bare `alterione serve` through PATH.
- `alterione watch` is useful for debugging: it shows what the agent is doing in real time.

## 20. Flutter client `alteri_one_app`

One project for macOS, Windows, Linux, web, Android, and iOS. Order: desktop (macOS, Linux, and Windows) first, then web, then mobile. The web build is served by the daemon from the same origin; the web client is deferred to M11 ([ADR-0058](../adr/0058-web-client-and-memory-deferred.md)). The presenters use `flutter_bloc` and `di/` uses `get_it` ([ADR-0055](../adr/0055-client-state-management-and-di.md)); the pending tool input reaches the client under `read.io` ([ADR-0056](../adr/0056-approval-input-scope.md)), and mobile lifecycle handling is [ADR-0057](../adr/0057-client-mobile-lifecycle.md).

Layers:
- `data/`: repositories built on `alteri_one_client`.
- `domain/`: use cases and entities from `alteri_one_contracts`.
- `presentation/`: blocs and cubits: `ConnectionCubit` (SSE and reconnection from `since`), `ChatBloc`, `ApprovalsBloc`, `RunsBloc`, `MemoryCubit`, `ExtensionsCubit`, `TriggersCubit`, `DiagnosticsCubit`.
- `di/`: `@injectable`, environments `dev`, `prod`, and `test`.

Rules:
- SSE events are converted into bloc events in one place (a mapper in `data/event_mapper.dart`, owned by `ConnectionCubit`), not in each screen. Screens know nothing about the protocol.
- On reconnect: load the state snapshot through REST, then subscribe from the last known `seq`.
- An approval card shows the tool, its input in readable form, and the deadline, which matches the server deadline. The input is indented JSON, or `Input: not available` when the daemon withheld it because the token lacks `read.io`. Approve and Deny send the decision at once, with no confirmation dialog, and are disabled while the pane is read-only or a decision is pending. `ApprovalsBloc` loads `GET /v1/approvals`, decides with `POST /v1/approvals/{id}` (`{approved}`), and refetches after a successful decision; it loads at startup, when the shell observes a reconnect, and each time the pane opens, and a live `ApprovalRequested` event reloads the list while a live `ApprovalResolved` removes the approval locally first and then reloads. A 401 or 403 on the list shows the generic read-only notice; a 403 on a decision shows `read-only: deciding approvals needs approve` and does not refetch. A 404 or 409 shows its message and refetches while preserving that message; any other failure keeps the card and shows an error. The approvals pane is a rail destination between Runs and Diagnostics.
- `UnknownEvent` is skipped without failing.
- A chat run uses `mode: chat`; the chat view renders the transcript from `GET /v1/runs/{id}/transcript` (scope `read.io`) and reloads it when the followed run starts, when it finishes (that load is what brings the tool calls and results into the pane), and on a reconnect the shell can observe. The transcript records the assistant turns and the tool results, not the owner's prompt, so the chat view keeps the owner's messages itself, within the current run only: each submit resets the pane to the new prompt, and nothing survives an app restart. `alteri_one_client` reconnects the event stream internally, so the shell cannot observe that reconnect; recovery from it rides on the replayed `run.finished`, which is journalled and triggers the same reload. `run.delta` is not used: the daemon does not publish it today (section 16.4 of `docs/spec/api.md`).
- `MemoryCubit` is deferred to M11 (owner decision recorded in `docs/plan/M10.md`); the memory API is post-MVP.
- Extensions, triggers, and the doctor report are REST-only: the event stream forwards only the `runs` and `approvals` topics (section 16.4 of `docs/spec/api.md`), so the panes reload when they open and when Refresh is pressed, and claim no live update. `ExtensionsCubit` lists `GET /v1/extensions` and renders each lifecycle state; `TriggersCubit` lists `GET /v1/triggers`, toggles one with `PATCH /v1/triggers/{id}`, and refetches the list instead of following an event; `DiagnosticsCubit` reads `GET /v1/doctor` into the check table and shows the scopes the token grants. A 403 on a trigger toggle means the token lacks `admin`: the pane shows a read-only notice and disables the switches instead of an error dialog. Each repository translates the wire exception into a domain error at its boundary, so a 5xx or transport failure never echoes the response body.
- On mobile (Android or iOS), `paused`, `hidden`, and `detached` suspend the connection; `inactive` does nothing, and `resumed` resumes it. Desktop and web never suspend: losing focus there leaves the subscription alone. Suspending cancels only the SSE subscription — generation-guarded, so a late probe cannot undo it — and does not close the shared `AlteriOneClient`; the status shows `Suspended` while the last info, health, and events stay on screen. Resuming reuses `connect()`: it probes info, protocol version, and health, then resubscribes from the last `seq`, so journalled events replay; the shell's existing reconnect listener then reloads chat and approvals, and runs catch up from the replayed events. An approval deadline is server-side only, with no client timer: a chat or resident approval expires after 60 seconds as a journalled timeout refusal and the run continues, while a task approval expires after 24 hours and the task pauses, resumable from its last completed step. A backgrounded app whose deadline passes finds the approval gone on reconnect, through the refetch and the replayed `ApprovalResolved`. A push relay comes after the MVP: the notification contains only the `id`, and the app fetches details over the VPN.
- The web build is verified separately: buffering of the stream in the browser is a common source of problems.

## 21. Website `alteri_one_site`

- Jaspr with SSR.
- Design tokens come from `alteri_one_design` (`tokens.yaml` → CSS variables). Colors are changed in one file for both the website and the app.
- The site imports `package:alteri_one_design/tokens.dart`, the pure-Dart entry point with `TokenSpec` and the renderer. The Flutter `AlteriOneTokens` `ThemeExtension` is only on `package:alteri_one_design/alteri_one_design.dart`, which imports `dart:ui`; the site must not import it. The site turns `tokens.yaml` into `:root` CSS custom properties (one generator over `TokenSpec`) and its style rules refer only to those variables; no colour literal appears outside the token block.
- Content is stored in YAML: features, installation, links, FAQ, loaded from `content/*.yaml` by the `yaml` package (the site's only non-jaspr dependency besides `alteri_one_design`).
- The site is rendered on the server (`lib/main.server.dart`, Jaspr `static` mode) with no client entry point and no `@client` component: the page has no client-side state. It passes its style rules to `Jaspr.initializeApp` itself instead of using the `jaspr_builder`-generated options file, because `jaspr_builder` 0.23.5 requires analyzer 12 while the workspace pins analyzer 14; a jaspr builder version compatible with the workspace analyzer replaces that when it is released.
- The website is deployed through its own pipeline, separate from daemon releases: `.github/workflows/pages.yml` renders the SSR page once to a static `index.html` and publishes it to GitHub Pages on `alteri.one` (ADR-0059). It runs on a push to main touching the site and on a manual dispatch, never on a pull request.
- The site is isolated from the Dart workspace (ADR-0060): it is not a workspace member, depends on `packages/design` by path, and overrides the Flutter-only `material_ui` dependency with a local shim so it resolves with the plain Dart SDK (no Flutter).
- It builds from the shared pinned image `ghcr.io/dip-develop/jaspr-build-image:dart-3.14.5-jaspr-0.23.5-tailwind-4.3.0` (`clients/site/Dockerfile`, build context = repository root, static output exported from a `scratch` stage). The tag encodes every pin — Dart 3.14.5, `jaspr_cli` 0.23.5, Tailwind CSS CLI 4.3.0 — so bumping one pin changes the tag and cache-busts the build. The images install no toolchain themselves; CI runs a smoke build on pull requests.
- The website does not depend on the core. It uses only `alteri_one_design`, `jaspr`, `yaml`, and its content.
