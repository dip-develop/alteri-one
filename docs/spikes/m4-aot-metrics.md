# M4: AOT cold start and idle memory (section 2.8, issue #217)

Status: **Linux verified (owner host, 2026-12-22).** Cold start and idle
memory are now recorded for the AOT build; until this run only JIT-in-dev-
container numbers existed and both metrics degraded to "not measured"
(`docs/plan/M4.md` Step 13). macOS and Windows remain manual per-OS re-runs on
owner hardware (the ADR-0007 pattern); nothing here covers them.

## Why

The section 2.8 targets (cold start < 300 ms, idle RSS < 80 MB) are defined for
the AOT minimal build (`docs/spec/product.md` §2.8; `docs/plan/M4.md:78,81`).
The `tools/metrics` harness measures in-process on the Dart JIT, whose runtime
baseline already exceeds the 80 MB budget, so it deliberately degrades both
metrics to "not measured" instead of reporting a category error as a failure.
Issue #217 asks for real AOT numbers; this spike records them and how to
reproduce them.

## Prerequisites

- Dart SDK on PATH (3.14.x, `linux_x64` here).
- For layer 2 only: a local `llama-server` build and any small `.gguf` model —
  the `serve` binary fails closed without a reachable provider, so the model is
  boot infrastructure for the measurement, **not** an M3 conformance run.

## What the script does

`m4-aot-metrics.sh` (run with
`bash docs/spikes/m4-aot-metrics.sh [path/to/model.gguf]`):

1. **Layer 1 — harness under AOT.** Compiles `tools/metrics/bin/metrics.dart`
   with `dart compile exe` and runs it `RUNS` times (default 3). Under AOT the
   process baseline is below the 80 MB budget, so the harness measures cold
   start and idle RSS against the targets instead of degrading them; event
   latency and tool-call overhead are measured as usual. Reports land in
   `/tmp/alteri_metrics_run<N>.{md,json}`.
2. **Layer 2 — real `alterione serve` binary (optional, needs a `.gguf`
   argument).** Builds the minimal distribution (`alterione build
   distributions/minimal`, bundle at
   `build/distributions/minimal/build/bundle/bin/main`), starts `llama-server`
   on port 8123 with the given model, writes a temporary `ALTERIONE_HOME` with
   a `models.local` entry and an `assistant` profile, then measures externally:
   cold start = wall clock from exec to `serving on port` on stdout; idle RSS =
   `/proc/<pid>/statm` resident pages after 2 s. The server and temp home are
   removed by an `EXIT` trap / `rm -rf`.

Build artefacts stay under the gitignored `build/`; no artefact is committed.

## Result (owner host, 2026-12-22)

**Environment:** Dart SDK 3.14.2 (stable) (Tue Dec 1 00:07:37 2026 -0800) on
`linux_x64`; `Linux DM-PC 7.3.10-1-cachyos #1 SMP PREEMPT_DYNAMIC Sun, 20 Dec
2026 19:07:54 +0000 x86_64 GNU/Linux`. Layer 2 used a local `llama-server`
1.1.0-dev (build 12881) with `chista-2b-Q4_K_M.gguf`, CPU-only (`-ngl 0`).

### Layer 1 — harness under AOT (`dart compile exe`, three runs, exit 0 each)

| Metric | Target | Run 1 | Run 2 | Run 3 | Verdict |
|---|---|---|---|---|---|
| cold start (daemon bring-up, no models/extensions) | < 300 ms | 2.92 ms | 1.87 ms | 2.10 ms | **pass** |
| idle memory (process RSS) | < 80 MB | 12.9 MB | 13.1 MB | 13.0 MB | **pass** (baseline 12.3 MB) |
| event delivery latency (p99) | < 50 ms | ~0.00 ms | — | — | pass |
| tool-call overhead (p99) | < 5 ms | ~0.00 ms | — | — | pass |

Verbatim report of run 1, exit code 0:

```
# AlteriOne section 2.8 metrics report

Environment: linux Linux 7.3.10-1-cachyos #1 SMP PREEMPT_DYNAMIC Sun, 20 Dec 2026 19:07:54 +0000; dart 3.14.2 (stable) (Tue Dec 1 00:07:37 2026 -0800) on "linux_x64"

| Metric | Target | Measured | Status |
|---|---|---|---|
| cold start | < 300 ms | 2.92 ms | pass |
| idle memory | < 80 MB | 12.9 MB | pass — process baseline 12.3 MB |
| event delivery latency (p99) | < 50 ms | 0.00 ms | pass — over 2000 events |
| tool-call overhead | < 5 ms | 0.00 ms | pass — median 0.000 ms over 2000 calls |

JSON report: /tmp/opencode/metrics_report.json
metrics: all targets met
```

### Layer 2 — real `alterione serve` AOT binary, external measurement (two runs)

| Metric | Run 1 | Run 2 | Note |
|---|---|---|---|
| cold start (exec → `serving on port`) | 1257 ms | 1143 ms | includes the llama.cpp provider probe (`/health`, `/props`, native-tools chat probe) against a CPU-only 2B model |
| idle RSS (`/proc/<pid>/statm`) | 14.1 MB | 13.9 MB | **pass** vs < 80 MB |

Verbatim logs (run 1 and run 2, both exit 0 on SIGTERM):

```
alterione: serving on port 43491
alterione: extension trust: none (loaded extensions are rejected)
```

The §2.8 cold-start target is defined for daemon bring-up with **no models or
extensions loaded**, which is what layer 1 measures (pass, < 300 ms). The
layer-2 number is the end-to-end process start of the shipped binary including
the model probe and is recorded as context, not compared against the 300 ms
target; its idle RSS (≈14 MB) confirms the layer-1 idle-memory result on the
real artefact.

## What this does not do

- It does not measure macOS or Windows: per-OS re-runs of this script (and the
  `m11-step-1-build-cli-aot-host.sh` gate) remain manual on owner hardware, the
  ADR-0007 pattern.
- It is not an M3 conformance run: the layer-2 model only satisfies the
  provider probe at startup; no scenario suite ran against it.
- It does not commit build artefacts (`build/` is gitignored) and leaves no
  state on the host (temp homes and the llama-server are removed).

## Artifacts

- Script: `docs/spikes/m4-aot-metrics.sh`
- Harness: `tools/metrics/bin/metrics.dart`, `tools/metrics/lib/metrics.dart`
- Spec: `docs/spec/product.md` §2.8; plan: `docs/plan/M4.md` Step 13, §2.8 note
- Issue: #217 ("Record cold start and idle memory for the AOT binary")
- Related: `docs/spikes/m11-step-1-build-cli-aot-host.md` (the AOT host gate),
  ADR-0007 (per-OS record pattern)