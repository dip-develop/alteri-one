#!/usr/bin/env bash
# M11 Step 1 spike: can the executable produced by `dart build cli` host an AOT
# module through Isolate.spawnUri? ADR-0007 proved loading only with a
# `dart compile exe` host; `dart build cli` emits a different layout (a launcher
# in bundle/bin/ plus the app AOT snapshot as bundle/lib/libdartaot<name>.so), so
# that layout must be tested before distributions with `load: runtime` rely on it.
#
# Both sides are AOT: the module with `dart compile aot-snapshot`, the host with
# `dart build cli`. A JIT host (plain `dart run`, and so `dart test`) cannot spawn
# an isolate from an AOT snapshot.
#
# Run from anywhere:  bash docs/spikes/m11-step-1-build-cli-aot-host.sh
# Requires the `dart` SDK on PATH. Leaves no artifacts (temp dir removed on exit).
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# `dart build cli` resolves packages through .dart_tool/package_config.json, so
# the workspace needs a pubspec even though it has no dependencies.
cat > "$work/pubspec.yaml" <<'YAML'
name: spike
environment:
  sdk: ^3.0.0
YAML

cat > "$work/module.dart" <<'DART'
import 'dart:isolate';

void main(List<String> args, SendPort hostPort) {
  final commandPort = ReceivePort();
  hostPort.send(commandPort.sendPort);
  commandPort.listen((dynamic message) {
    if (message == 'exit') {
      commandPort.close();
      return;
    }
    hostPort.send('echo:$message');
  });
}
DART

mkdir -p "$work/bin"
# Spawn a relative URI and it resolves against the host's script URI, which for a
# `dart build cli` artefact is bundle/bin/ — so the module path is made absolute.
cat > "$work/bin/main.dart" <<'DART'
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

Future<void> main(List<String> args) async {
  final exitPort = ReceivePort();
  final hostPort = ReceivePort();
  await Isolate.spawnUri(
    Uri.file(File(args.first).absolute.path),
    <String>[],
    hostPort.sendPort,
    onExit: exitPort.sendPort,
    errorsAreFatal: true,
  );
  SendPort? commandPort;
  final reply = Completer<String>();
  hostPort.listen((dynamic message) {
    if (commandPort == null) {
      commandPort = message as SendPort;
      commandPort!.send('ping');
    } else {
      reply.complete(message as String);
    }
  });
  stdout.writeln('reply: ${await reply.future}');
  commandPort!.send('exit');
  stdout.writeln('onExit: ${await exitPort.first}');
  exitPort.close();
  hostPort.close();
}
DART

cd "$work"

echo "== resolving package =="
dart pub get

echo "== compiling AOT module =="
dart compile aot-snapshot module.dart -o module.aot

echo "== building host with dart build cli =="
dart build cli -t bin/main.dart -o out

# The executable name follows the entry point but is not a contract; look for it
# and show what the tool produced instead of assuming a path.
shopt -s nullglob
executables=("$work"/out/bundle/bin/*)
shopt -u nullglob
if [ "${#executables[@]}" -ne 1 ]; then
  echo "FAIL: expected exactly one executable in $work/out/bundle/bin/, found ${#executables[@]}" >&2
  echo "--- tree ---" >&2
  ls -laR "$work/out" >&2 || true
  exit 1
fi
host="${executables[0]}"

echo "== artefact layout =="
find "$work/out/bundle" -maxdepth 2 -type f -printf '%P\n' | sort

echo "== running (dart build cli host loads AOT module) =="
"$host" "$work/module.aot"
