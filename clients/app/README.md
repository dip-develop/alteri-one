# alteri_one_app

> The AlteriOne Flutter client for desktop, web, and mobile.

**Status:** pre-alpha, `publish_to: none`. M10 delivers the desktop shell over
the daemon `/v1` API (chat, runs, approvals, diagnostics) and the mobile
lifecycle suspend/resume pending the manual gate below; the web client and the
memory panes follow in M11.

## Run against the dev harness

Start the scripted backend from the repository root. It needs no
`llama-server` and prints the values the client needs:

```sh
dart run tools/devd/bin/devd.dart --scenario final
```

Then, in a second terminal, point the client at it. The token file wins over
`ALTERIONE_TOKEN`:

```sh
cd clients/app && flutter run -d linux \
  --dart-define=ALTERIONE_BASE_URL=http://127.0.0.1:4242 \
  --dart-define=ALTERIONE_TOKEN_FILE=/tmp/opencode/alterione-dev/.config/alterione/token
```

`ALTERIONE_TOKEN=<token>` is the fallback when no token file is supplied or the
file is empty. The token is never shown or copied; the shell's **Copy
diagnostics** button includes the base URL only.

| `--dart-define` | Default | Meaning |
|---|---|---|
| `ALTERIONE_BASE_URL` | `http://127.0.0.1:4242` | Daemon base URL. |
| `ALTERIONE_TOKEN_FILE` | none | Path to the daemon token file; wins over the fallback. |
| `ALTERIONE_TOKEN` | none | Fallback bearer token. |
| `ALTERIONE_ENV` | `prod` | Container environment: `dev`, `prod`, or `test`. |

## Manual gates

- **Linux desktop:** run the command above; it is the M10 gate.
- **macOS and Windows:** manual gates only. On those hosts run the same command
  with `-d macos` or `-d windows` and confirm the connection pane shows
  `Connected` and a run started in the runs pane completes. CI does not build
  them in M10.
- **Approval:** start the harness with
  `dart run tools/devd/bin/devd.dart --scenario approval` in place of the
  command above, start a run, and open the Approvals pane: a card for
  `devd__save` waits for a decision. Approve it and confirm the run finishes;
  the demo tool performs no I/O.
- **Mobile:** manual gate only, not run yet: no device is available in the dev
  container and CI does not build or run mobile. On an Android or iOS device,
  run against a daemon reachable from the device with
  `--dart-define=ALTERIONE_BASE_URL=<reachable-url>` and
  `--dart-define=ALTERIONE_TOKEN=<token>`; the token-file path above is a host
  path and does not exist on the device. Confirm the connection pane shows
  `Connected`, background the app for at least a minute, then foreground it:
  the pane's `Status` goes `Suspended` → `Connecting` → `Connected`, the
  approvals pane refreshes, and runs catch up. The `Status` transitions are the
  evidence. Optional check: with the approval scenario above, trigger an
  approval in the Chat pane (mode chat), background the app past its
  60-second deadline, and foreground it:
  the approval is gone, refused server-side.

## Tests

```sh
cd clients/app && flutter test
```

`dart run melos run test_app` runs the same suite through the workspace.

## Layers

- `lib/domain/`: entities and statuses (`AppConfig`, `ConnectionStatus`, `AppEvent`, `RunInfo`).
- `lib/data/`: repositories over `alteri_one_client`, the event bus, the conditional config source, and the `AgentEvent` mapper.
- `lib/presentation/`: `ConnectionCubit`, `ChatBloc`, `RunsBloc`,
  `ApprovalsBloc`, `ExtensionsCubit`, `TriggersCubit`, and
  `DiagnosticsCubit` with their screens.
- `lib/di/`: `configureApp` and the generated `injection.config.dart`.

## Documentation

- [CLI and clients](../../docs/spec/clients-cli.md)
- [API](../../docs/spec/api.md)
- [M10 plan](../../docs/plan/M10.md)
