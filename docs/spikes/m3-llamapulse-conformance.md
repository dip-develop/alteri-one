# M3: real LlamaPulse conformance spike

Status: **pending a local LlamaPulse server.** This spike records how to run the
real-`llama-server` level of the provider conformance suite and what evidence to
keep. The fake-server level runs in every PR
(`providers/llama_cpp/test/conformance_test.dart`); the real level is the
`tagged` test `providers/llama_cpp/test/conformance_real_test.dart`.

The M3 part-2 acceptance record for the conformance suite is
[ADR-0020](../adr/0020-m3-part-2-llamacpp-conformance-acceptance.md).

## Why

The fake server verifies response parsing, not model behavior. A real model
must be checked against the scenarios in `docs/spec/providers.md` section 12.4
before a release, because only a real model exercises tool-call quality,
schema correction, and the 32k-token context.

## Prerequisites

A local LlamaPulse (an OpenAI-compatible `llama-server`) with a small model:

```sh
llamapulse runtime install --backend cpu
llamapulse runtime select v0.8.0 cpu
llamapulse serve --model <small.gguf> --port 8080
```

- The model must be small enough for the host but capable of native tool calls.
- The server must be reachable at `http://127.0.0.1:8080/v1`.
- If the server was built with a different default context, keep the model and
  the context size in the record: scenario 6 uses about 32k tokens.
- `alterione doctor` checks that the server's own tools are disabled; a server
  started with its own tools must not be used.

## Command

From `providers/llama_cpp`:

```sh
ALTERIONE_LLAMA_URL=http://127.0.0.1:8080/v1 flutter test --tags llamapulse
```

Run it with `flutter test`, not `dart test`: in this container `dart pub` and
`dart test` cannot resolve the Flutter workspace members.

The `llamapulse` tag selects only the real test. Without
`ALTERIONE_LLAMA_URL` the test is skipped, so a normal `flutter test` run never
contacts a model.

## What to record

Record the following in this file (append a dated section, do not overwrite):

| Field | Value |
|---|---|
| Date and operator | e.g. 2026-11-23, owner |
| llama.cpp build | the `llama-server` version and build flags, or the LlamaPulse build |
| Model | the exact `.gguf` file and quantization |
| Context size | the `n_ctx` the server reported |
| Scenario 1–6 results | pass/fail for each scenario, with the failing reply if any |
| Deviations | any scenario that needed a prompt change or a provider fix |

Scenario 7 (prompt injection blocked by `PolicyGate`) is a core test and does
not need a server; it runs in `runtime/core/test`.

## Notes

- Do not schedule this run automatically. It is a manual gate before a release.
- If a scenario fails against a real model, fix the provider or the scenario
  and re-run; do not weaken the scenario to make it pass.
- The fake-server suite is the authoritative check in every PR; this spike is
  the real-model confirmation.

## Real-server run (2026-12-23, issue #217 release-gate spike)

Status: **gate NOT cleared.** 3 of 6 scenarios pass. Scenarios 1, 2 and 4 fail
because the model does not emit native tool calls for imperative prompts; the
failures are a model-capability limit of `chista-2b-Q4_K_M`, not a server or
provider defect (see classification probes below). The `llama_tools` doctor
check does not fail (`warn`: `/tools` returns 403 while built-ins are disabled),
but the `alterione doctor` CLI itself is blocked by an unrelated protocol-version
bug on main (Finding 1). No product code, test or scenario was changed.

### Environment

| Fact | Result |
|---|---|
| Date and operator | 2026-12-23, agent spike for #217 (owner host) |
| llama-server | `/usr/local/bin/llama-server`, `version: 1.1.0-dev (build 12881, commit 779b413a6)`, built with GNU 16.2.1 for Linux x86_64 |
| Kernel | `Linux 7.3.10-1-cachyos x86_64 GNU/Linux` |
| Model | `chista-2b-Q4_K_M.gguf`, 1,312,164,608 bytes, `Q4_K - Medium`, GGUF architecture `qwen35`, at `/home/dimoshka/Faugus/eve-frontier/drive_c/CCP/EVE Frontier/stillness/bin64/llama/models/` |
| Context size | `-c 49152`; server reports `n_ctx: 49152`, 4 slots |
| Backend | CPU only (`-ngl 0 -t 8`). GPU offload (`-ngl 99`) failed with `failed to fit params to free device memory` because an unrelated llama-server (Qwen4-35B) held VRAM; that process was left untouched. |
| Built-in tools | Disabled (default, no `--tools` flag). `GET /tools` → HTTP 403 `{"error":{"message":"this feature is disabled","type":"feature_disabled"}}` |
| Chat template | Jinja with native tool support (41 `tool` mentions in the template) |

### Commands and results

Server boot:

```sh
llama-server -m "<gguf path>" --host 127.0.0.1 --port 8080 -c 49152 -ngl 0 -t 8
```

Run 1 — default per-test timeout, cold server (exit code 1, `+2 -4`):

```sh
cd providers/llama_cpp
ALTERIONE_LLAMA_URL=http://127.0.0.1:8080/v1 flutter test --tags llamapulse --reporter expanded
```

Scenario 6 exceeded `package:test`'s default 30 s timeout on the cold prefill:

```
00:36 +2 -4: ... scenario 6: a large context with tools completes [E]
  TimeoutException after 0:00:30.000000: Test timed out after 30 seconds. See https://pub.dev/packages/test#timeouts
```

The server cancels the in-flight prefill when the client goes away
(`stop: cancel task, id_task = 250` at +30 s of uptime); the rerun then reused
the slot's cached prefix and evaluated only the remaining 516 tokens
(`prompt eval time = 1009.65 ms / 516 tokens`). The cold cost was measured on
the first server instance before a host reboot during the spike:
`prompt eval time = 32958.68 ms / 30390 tokens (1.08 ms per token, 922.06 tokens per second)`.

Run 2 — generous timeout, assertions unchanged (exit code 1, `+3 -3`):

```sh
ALTERIONE_LLAMA_URL=http://127.0.0.1:8080/v1 flutter test --tags llamapulse --timeout 600s --reporter expanded
```

| Scenario | Run 1 (default timeout) | Run 2 (`--timeout 600s`) | Classification |
|---|---|---|---|
| 1 — valid tool call parsed | fail: no tool calls | fail: no tool calls | model capability (deterministic) |
| 2 — schema-mismatched arguments | fail: no tool calls | fail: no tool calls | model capability (flaky) |
| 3 — invalid JSON never throws | pass | pass | — |
| 4 — two dependent calls share a result | fail: no tool calls | fail: no tool calls | model capability (flaky) |
| 5 — no tool needed | pass | pass | — |
| 6 — large context with tools completes | timeout at 30 s | pass (~3 s warm; ~33 s cold prefill) | default timeout insufficient on a cold server |

Verbatim failure output (run 2, identical shape in run 1 for scenarios 1/2/4):

```
00:00 +0 -1: ... scenario 1: a valid tool call is parsed [E]
  Expected: contains 'echo'
    Actual: MappedListIterable<ToolCall, String>:[]
     Which: does not contain 'echo'
  the model must request the echo tool
```

### Classification probes

Manual `POST /v1/chat/completions` probes against the same server, using the
exact scenario prompts and the exact conformance tool set (`echo`, `add`,
`never`), no sampling parameters sent (server defaults: temperature 0.8):

- Scenario 1 prompt `Echo the text hello.`: 8/8 trials returned **no** tool
  calls (5 at default sampling, 3 at temperature 0); the model answers directly
  (`hello`). Deterministic capability limit.
- Scenario 2 prompt (`...use the number 42 for text.`): 0/3 tool calls in this
  round (`Echo: 42`); one pre-reboot round reached 1/3. Flaky.
- Scenario 4 first prompt `Add 2 and 3.`: 1/3 tool calls at default sampling,
  1/1 at temperature 0. The model *can* call `add`, but not reliably.
- An explicit instruction (`Use the echo tool.`) produced a tool call in one
  round and none in another: native tool calling is unreliable at the server's
  default sampling; greedy decoding helps.

Classification: **not** a server defect (the template renders tools, and probes
plus scenario 3 show well-formed `tool_calls` reaching the client) and **not** a
provider parsing bug (scenario 3 passes, which requires parsing an `echo` call).
The failures are model-capability limits of `chista-2b-Q4_K_M` on imperative
tool-use prompts plus sampling flakiness at default temperature.

### Doctor gate

CLI `alterione doctor` against a daemon started from the minimal AOT bundle with
a temp `ALTERIONE_HOME` (exit code 1):

```
protocol mismatch: ProtocolVersionException: server=null client=1
doctor exit=1
```

**Finding 1 (product bug on main, unrelated to llama-server):** the daemon's
`_defaultServerInfo()` (`runtime/core/lib/src/infrastructure/daemon/daemon.dart`,
line 770) omits `protocol_version`, and the client's `verifyVersion`
(`packages/client/lib/src/client.dart`, line 79) rejects `null != 1` per spec
section 16.5. The CLI doctor therefore fails before rendering any check, for
any daemon built from this code. Needs its own issue; not fixed here (no
product-code changes in a spike).

The authenticated `GET /v1/doctor` report from the same daemon:

```json
{
  "name": "llama_tools",
  "status": "warn",
  "detail": "GET /tools returned 403"
}
```

Per `checkLlamaServerTools` (`runtime/core/lib/src/infrastructure/server/doctor.dart`,
line 97): a non-empty tool list is a hard fail, an empty list is ok, and 404 /
unreachable / other non-2xx are warnings (Q20). This build answers 403
`feature_disabled` while built-ins are off, so the check warns instead of
passing; the hard-fail case (built-ins enabled) cannot occur with default flags.
The gate's intent — nothing acting outside `PolicyGate` — is satisfied and was
verified three ways: `--tools` defaults to off, `/tools` returns 403, and doctor
does not fail.

Observation (not diagnosed): the same report shows
`providers: skipped — no model provider registered` in the minimal bundle even
though `models.local` is configured.

### What this does not do

- Does not clear the #217 release gate: scenarios 1, 2 and 4 fail against this
  model.
- Does not exercise a tool-capable model: `chista-2b-Q4_K_M` is below the
  capability bar for native tool calls on these prompts.
- Does not fix Finding 1 or change any product code, test, scenario or lint.
- Does not run automatically; this remains a manual pre-release gate.

### What would clear the gate (recommendation only, not decided here)

- A model with reliable native tool calling on imperative prompts — e.g. a
  Qwen3-Instruct-class 4B–8B GGUF with a tool-aware chat template — verified by
  scenarios 1/2/4 passing repeatedly at server-default sampling.
- Whether the testkit prompts should become explicit about tool use, or the gate
  should accept greedy decoding, is an owner decision; this spike changes neither.
- Finding 1 must be fixed (daemon reports `protocol_version`) before
  `alterione doctor` can serve as a CLI gate at all.

### Artifacts

Not committed (host-local only): server log
`/tmp/opencode/llama-server-217.log`, run logs
`/tmp/opencode/conformance-217-default-timeout.log` and
`/tmp/opencode/conformance-217.log`, probe script `/tmp/opencode/probe-217.py`,
daemon log `/tmp/opencode/alteri-serve-217.log`, temp home
`/tmp/opencode/alteri-home-217`. The spike's llama-server (port 8080) and the
temp daemon were stopped after the run; the unrelated Qwen4-35B server was left
running.