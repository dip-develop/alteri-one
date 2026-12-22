#!/usr/bin/env bash
# M4 section 2.8 AOT metrics companion for docs/spikes/m4-aot-metrics.md
# (issue #217). Two layers:
#   1. the tools/metrics harness compiled to AOT and run N times;
#   2. optionally, the real `alterione serve` AOT binary measured externally,
#      given a llama.cpp .gguf path as $1 (the provider probe needs a reachable
#      server; the model is boot infrastructure only, not a conformance run).
set -euo pipefail

REPO_ROOT=$(git rev-parse --show-toplevel)
RUNS=${RUNS:-3}
GGUF=${1:-}
LLAMA_PORT=${LLAMA_PORT:-8123}

echo "== layer 1: tools/metrics harness under AOT =="
dart compile "$REPO_ROOT/tools/metrics/bin/metrics.dart" -o /tmp/alteri_metrics_aot
for i in $(seq 1 "$RUNS"); do
  /tmp/alteri_metrics_aot --markdown "/tmp/alteri_metrics_run$i.md" \
    --json "/tmp/alteri_metrics_run$i.json" > /dev/null
  echo "run $i exit=$?:"
  grep -E 'cold start|idle memory' "/tmp/alteri_metrics_run$i.md"
done

if [ -z "$GGUF" ]; then
  echo "== layer 2 skipped (no .gguf argument) =="
  exit 0
fi

echo "== layer 2: alterione serve AOT binary, external measurement =="
dart run "$REPO_ROOT/runtime/bin/bin/alterione.dart" build distributions/minimal
BIN="$REPO_ROOT/build/distributions/minimal/build/bundle/bin/main"

llama-server -m "$GGUF" --host 127.0.0.1 --port "$LLAMA_PORT" -c 4096 -ngl 0 \
  > /tmp/alteri_llama_server.log 2>&1 &
LLAMA_PID=$!
trap 'kill $LLAMA_PID 2>/dev/null || true' EXIT
for _ in $(seq 1 90); do
  if curl -s -m 2 "http://127.0.0.1:$LLAMA_PORT/health" | grep -q '"status":"ok"'; then
    break
  fi
  sleep 2
done

HOME_DIR=$(mktemp -d)
mkdir -p "$HOME_DIR/.config/alterione/profiles"
cat > "$HOME_DIR/.config/alterione/alterione.yaml" <<EOF
models:
  local:
    provider: llama_cpp
    base_url: http://127.0.0.1:$LLAMA_PORT/v1
    model: local
EOF
cat > "$HOME_DIR/.config/alterione/profiles/assistant.yaml" <<'EOF'
id: assistant
model: local
prompt: assistant
tools: []
risk_rules:
  read: allow
EOF

for i in 1 2; do
  start=$(date +%s%N)
  ALTERIONE_HOME="$HOME_DIR" "$BIN" serve > "/tmp/alteri_serve_run$i.log" 2>&1 &
  SPID=$!
  for _ in $(seq 1 100); do
    grep -q 'serving on port' "/tmp/alteri_serve_run$i.log" 2>/dev/null && break
    sleep 0.1
  done
  end=$(date +%s%N)
  echo "serve run $i: cold start $(( (end - start) / 1000000 )) ms"
  sleep 2
  awk '{printf "serve run %s: idle RSS %.1f MB\n", "'"$i"'", $2 * 4096 / 1048576}' \
    "/proc/$SPID/statm"
  kill -TERM "$SPID"
  wait "$SPID" 2>/dev/null || true
done

rm -rf "$HOME_DIR"