# alteri_one_devd

> Development backend harness for the Flutter client. `publish_to: none`.

`alterione serve` refuses to start without a model provider. This tool starts a
real `Daemon` with a scripted `LlmPort` and one demo tool, so the client can be
developed on Linux with no `llama-server`.

## Run

```sh
# from the repository root
dart run tools/devd/bin/devd.dart --scenario final
```

The harness prints the values the client needs:

```text
alterione_home: /tmp/alterione-dev
base_url: http://127.0.0.1:4242
token_file: /tmp/alterione-dev/.config/alterione/token
token: <64 hex characters>
scenario: final

cd clients/app && flutter run -d linux --dart-define=ALTERIONE_BASE_URL=http://127.0.0.1:4242 --dart-define=ALTERIONE_TOKEN_FILE=/tmp/alterione-dev/.config/alterione/token
```

Stop it with `Ctrl-C`; the daemon runs the section 18.2 shutdown sequence and
releases the lock and the Hive boxes.

## Options

| Flag | Default | Meaning |
|---|---|---|
| `--home` | a `alterione-dev` directory under the system temp directory | Dev home with the `ALTERIONE_HOME` layout (`docs/spec/deployment.md`, section 18.3). |
| `--port` | `4242` | Daemon port; `0` binds an ephemeral port. The flag wins over `api.port` in an existing `alterione.yaml`. |
| `--scenario` | `final` | `final`, `slow`, or `approval`. |

`alterione.yaml` (`api.bind 127.0.0.1`, `api.port`),
`profiles/assistant.yaml`, and `prompts/assistant.prompt` are created on first
start and never overwritten, so edits under the dev home survive a restart. Delete the home to start clean. A
stale `alterione.lock` after a hard kill makes the next start report a second
instance; remove the file or the home.

## Scenarios

- `final`: one final answer; a run completes immediately.
- `slow`: waits two seconds, then one final answer; a loading state is visible.
- `approval`: requests the demo write tool `devd__save`. The seeded profile asks
  for approval on `write`, so the run blocks in `waitingApproval` until a client
  calls `POST /v1/approvals/{id}`.

The demo tool performs no I/O. It exists to exercise `PolicyGate` and the API
approval transport, not to touch the owner's files.

## Test

```sh
cd tools/devd && dart test
```

The test starts the harness on port `0`, reads `info`, `health`, and `runs`
through `alteri_one_client`, creates a run on the `final` scenario, and waits
for it to complete.

## Documentation

- [API](../../docs/spec/api.md)
- [Deployment and paths](../../docs/spec/deployment.md)
- [M10 plan](../../docs/plan/M10.md)
