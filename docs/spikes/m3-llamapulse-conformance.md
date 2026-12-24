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
## Real-server run 2 (2026-12-23, tool-capable model, issue #217 release-gate spike)

Status: **gate NOT cleared.** 1, 4 and 5 pass in both runs; 2 and 3 fail in both
runs and 6 passed once and failed once. All three failures share one cause: this
model is a **reasoning model** that emits a separate `reasoning_content` channel,
and the conformance scenarios allow only 128 output tokens (`packages/testkit/lib/src/provider_conformance.dart`,
lines 161, 189, 259). When the deliberation runs past the budget the server stops
with `finish_reason: length`, the assistant message carries neither `content` nor
`tool_calls`, and the scenario's tool-call assertion fails. Probes with the same
prompts at 512 tokens produce well-formed `tool_calls` in every case (see
classification probes below). Not a server defect (built-ins stay off, the
template renders tools, calls parse correctly when they arrive) and not a
provider parsing defect (scenario 1 passes, which requires a parsed `echo` call).
No product code, test, scenario or scenario budget was changed.

### Environment

| Fact | Result |
|---|---|
| Date and operator | 2026-12-23, agent spike for #217 (owner host) |
| llama-server | `/home/dimoshka/.unsloth/llama.cpp/build/bin/llama-server`, `version: 1.1.1-dev (build 13171, commit 368fbb730)`, built with Clang 24.0.0 for Linux x86_64 (Unsloth build) |
| Kernel | `Linux 7.3.10-1-cachyos` |
| Model | `Qwen4-35B-A3B-UD-Q4_K_S`, 2 shards, 34,175,766,816 bytes total, `Q4_K - Small`, 56,376,690,560 parameters, `n_ctx_train: 1048576` |
| Context size | `-c 49152`; server reports `n_ctx: 49152`, 1 slot (`--parallel 1`) |
| Backend | GPU offload enabled: `RX 9060 XT` (gfx1200, 17,095,983,104 B VRAM, 82,376,560 B used before launch), attention on GPU with `-ngl 99`, MoE experts on CPU with `-ncmoe 18`, `-fa on`, `q8_0` K/V cache. The earlier 2B run could not offload at all because a foreign server held VRAM; that server had been shut down by the owner before this run. |
| Built-in tools | Disabled (no `--tools`/`--agent`). `GET /tools` → HTTP 403 `{"error":{"message":"this feature is disabled","type":"feature_disabled"}}` |
| Chat template | Jinja with native tool support (48 `tool` mentions); server notes the template supports preserving reasoning and enables it by default |

### Commands and results

Server boot:

```sh
export HSA_OVERRIDE_GFX_VERSION=12.0.1 GGML_CUDA_NO_PEER_COPY=1 HIP_VISIBLE_DEVICES=0
llama-server -m "<...>/Qwen4-35B-A3B-UD-Q4_K_S-00001-of-00002.gguf" \
  --port 8080 -c 49152 -fa on -ngl 99 -ncmoe 18 \
  --jinja --parallel 1 --no-context-shift --cache-type-k q8_0 --cache-type-v q8_0
```

The server runs without an API key, so `providers/llama_cpp/test/conformance_real_test.dart`
is unmodified and the run is docs-only.

Run 1 (cold server, exit code 1, `+4 -2`):

```sh
cd providers/llama_cpp
ALTERIONE_LLAMA_URL=http://127.0.0.1:8080/v1 flutter test --tags llamapulse --timeout 1800s --reporter expanded
```

Run 2 (warm server, exit code 1, `+3 -3`): the same command.

| Scenario | Run 1 | Run 2 | Classification |
|---|---|---|---|
| 1 — valid tool call parsed | pass | pass | — |
| 2 — schema-mismatched arguments | fail: no tool calls | fail: no tool calls | reasoning budget (server `finish_reason: length`) |
| 3 — invalid JSON never throws | fail: no tool calls | fail: no tool calls | reasoning budget |
| 4 — two dependent calls share a result | pass | pass | — |
| 5 — no tool needed | pass | pass | — |
| 6 — large context with tools completes | pass (~3 min 50 s cold prefill of 30,275 tokens) | fail: empty reply, 9 s (warm) | reasoning budget, flaky |

Verbatim failure output (run 2; run 1 has the identical shape for scenarios 2 and 3):

```
00:11 +1 -1: ...: provider conformance scenario 2: schema-mismatched arguments reach the caller [E]
  Expected: contains 'echo'
    Actual: MappedListIterable<ToolCall, String>:[]
     Which: does not contain 'echo'
  the model must request the echo tool
  package:matcher                                                  expect
  package:alteri_one_testkit/src/provider_conformance.dart 274:3   _callNamed
  package:alteri_one_testkit/src/provider_conformance.dart 163:16  _schemaMismatch

00:41 +3 -3: ...: provider conformance scenario 6: a large context with tools completes [E]
  Expected: true
    Actual: <false>
  a ~32k-token context with tools must still produce a reply
  package:alteri_one_testkit/src/provider_conformance.dart 266:3  _bigContext
```

### Classification probes

Manual `POST /v1/chat/completions` probes against the same server, using the exact
scenario prompts and the conformance tool set (`echo`, `add`, `never`) with
`max_tokens` varied. Responses are shown as the fields that decide the assertion.

| Probe | `max_tokens` | `finish_reason` | Reply |
|---|---|---|---|
| scenario 1 prompt | 128 | `tool_calls` | `echo{"text":"hello"}`, 38 completion tokens, 49 chars of reasoning |
| scenario 2 prompt | 128 | `length` | no `tool_calls`, empty `content`, 581 chars of reasoning, 128 completion tokens |
| scenario 2 prompt | 512 | `tool_calls` | `echo{"text":"42"}`, 148 completion tokens, 325 chars of reasoning |
| scenario 3 prompt | 128 | `length` | no `tool_calls`, empty `content` |
| scenario 3 prompt | 512 | `tool_calls` | `echo{"text":"{not json}"}`, well-formed JSON, so the scenario's malformed-JSON branch is not even needed |
| scenario 6 prompt (30,275 prompt tokens) | 128 | `tool_calls` | `echo{"text":"ok"}`, 231.5 s cold prefill; 2.6 s on the warm slot cache |
| scenario 6 prompt | 512 | `tool_calls` | `echo{"text":"ok"}`, 48 chars of reasoning |

The scenario-6 probes show the same prompt both passing and failing at
`max_tokens: 128` depending on how long the deliberation happens to be, which
matches run 1 passing and run 2 failing. With `chat_template_kwargs: {"enable_thinking": false}`
the model stops reasoning but then refuses the deliberately-invalid call outright
(`I'm sorry, but I can't fulfill that request...`), so disabling reasoning is not
a fix for scenarios 2 and 3.

Classification: **not** a server defect (built-ins disabled as required, template
renders the tools, `tool_calls` arrive and parse) and **not** a provider defect
(scenario 1 parses a real call; scenario 3's 512-token probe returns valid JSON).
The failure is the interaction between a reasoning model and the scenarios'
128-token output budget. `packages/testkit` does not surface `reasoning_content`,
so a reply that contains only reasoning reaches the loop as an empty turn.

### Doctor gate

The `alterione doctor` CLI is still blocked on main by the protocol-version bug
recorded in Finding 1 above; its fix is in PR #253 (issue #252) and is not merged
into this run's base. The built-ins check itself is unaffected: `GET /tools`
returns 403 while built-ins are off, which the doctor rule scores as `warn`, and
the hard-fail case (non-empty tool list) cannot occur with these flags.

### What this does not do

- Does not clear the #217 release gate: scenarios 2, 3 and 6 do not pass reliably
  with the shipped scenario budgets.
- Does not change the scenario budgets, the prompts, the provider or any product
  code; the reasoning-budget finding is reported, not acted on.
- Does not exercise a non-reasoning tool-capable model, so it cannot separate
  "needs a bigger budget" from "needs a different model" on its own.
- Does not run automatically; this remains a manual pre-release gate.

### What would clear the gate (recommendation only, not decided here)

- Raise the output budget for the scenarios that need deliberation (2, 3 and 6)
  from 128 to at least 512 tokens in `packages/testkit`, where the failing
  assertions already pass in probes. This changes the shared gate for every
  provider, so it is an owner decision.
- Alternatively, give the provider an explicit reasoning control (`chat_template_kwargs`
  or a reasoning-budget option). Note the probe result above: turning thinking
  off makes the model refuse the intentionally-invalid prompts, so this alone
  does not make 2 and 3 pass.
- A non-reasoning tool-capable model remains a valid way to clear the gate
  without touching the testkit budgets.

### Artifacts

Not committed (host-local only): server log
`/tmp/opencode/conformance-217-server.log`, run logs
`/tmp/opencode/conformance-217-qwen35b.log` and
`/tmp/opencode/conformance-217-qwen35b-run2.log`, probe payload
`/tmp/opencode/probe-217-qwen.json`. The spike's llama-server (port 8080) was
stopped after the run; the owner's Unsloth Studio on port 8888 was left untouched.

## Real-server run 3 (2026-12-24, gate cleared, issue #217)

Status: **gate cleared.** All six scenarios pass on two consecutive runs against a
real `llama-server` with a tool-capable model, using the raised 512-token
scenario budget from this PR. The budget change was approved by the owner after
run 2 showed a reasoning model spending the 128-token budget on its reasoning
channel.

### Environment

| Fact | Result |
|---|---|
| Date and operator | 2026-12-24, agent spike for #217 (owner host) |
| llama-server | `/home/dimoshka/.unsloth/llama.cpp/build/bin/llama-server`, `version: 1.1.1-dev (build 13171, commit 368fbb730)`, built with Clang 24.0.0 for Linux x86_64 (Unsloth build) |
| Kernel | `Linux 7.3.10-1-cachyos` |
| Model | `gemma-4-E2B-it-IQ4_XS.gguf`, 2,980,000,000 bytes, `IQ4_XS - 4.25 bpw`, 4,647,450,147 parameters, `n_ctx_train: 131072`, GGUF architecture `gemma4` |
| Context size | `-c 49152`; server reports `n_ctx: 49152`, 1 slot (`--parallel 1`) |
| Backend | CPU only (`-ngl 0 -t 16`). VRAM left untouched: the owner's GPU was in use, and the model fits comfortably on CPU |
| Built-in tools | Disabled (no `--tools`/`--agent`). `GET /tools` → HTTP 403 `{"error":{"message":"this feature is disabled","type":"feature_disabled"}}` |
| Chat template | Jinja with native tool support (70 `tool` mentions) |

### Commands and results

Server boot:

```sh
llama-server -m "<...>/gemma-4-E2B-it-IQ4_XS.gguf" \
  --port 8080 -c 49152 -ngl 0 -t 16 --jinja --parallel 1
```

Conformance run, with the 512-token scenario budget from this PR:

```sh
cd providers/llama_cpp
ALTERIONE_LLAMA_URL=http://127.0.0.1:8080/v1 flutter test --tags llamapulse --timeout 1800s --reporter expanded
```

| Scenario | Run 1 (cold) | Run 2 (warm) |
|---|---|---|
| 1 — valid tool call parsed | pass | pass |
| 2 — schema-mismatched arguments | pass | pass |
| 3 — invalid JSON never throws | pass | pass |
| 4 — two dependent calls share a result | pass | pass |
| 5 — no tool needed | pass | pass |
| 6 — large context with tools completes | pass (13 s) | pass (7 s) |

Both runs exited 0:

```
00:44 +6: All tests passed!
```

### What this does not do

- Does not test a reasoning model: run 2 (Qwen4-35B-A3B) stays as the evidence
  for why the scenario budget was raised; it is not re-run here.
- Does not exercise `response_format` with a JSON Schema on this model; that
  remains a separate checkbox on #217.
- Does not run automatically; specifically, the spike server was started by hand
  and stopped after the run.

### Artifacts

Not committed (host-local only): server log
`/tmp/opencode/conformance-217-gemma4-server.log`, run logs
`/tmp/opencode/conformance-217-gemma4.log` and
`/tmp/opencode/conformance-217-gemma4-run2.log`. The spike server on port 8080
was stopped after the run.
