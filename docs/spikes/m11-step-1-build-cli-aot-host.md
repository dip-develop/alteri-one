# M11 Step 1: `dart build cli` as an AOT host

Status: **Linux verified (this container, 2026-12-06).** macOS and Windows
remain a manual per-OS gate. Records the evidence for the ADR-0007 appendix
section "M11 — `dart build cli` as an AOT host".

## Answer

**Yes.** A binary produced by `dart build cli -t main.dart -o <dir>` hosts an
AOT module through `Isolate.spawnUri` exactly like the `dart compile exe` host
from ADR-0007, provided the whole bundle ships — `bin/<exe>` alone is not the
artefact. Distributions with `load: runtime` can use `dart build cli`; no switch
to `dart compile exe` is required.

## Why

ADR-0007 proved the transport with a `dart compile exe` host. Since then
`alterione build` uses `dart build cli` as the primary command (ADR-0025), but no
test in this repo ever exercised that artefact as an AOT host. `dart build cli`
does not emit a single self-contained executable: it emits a launcher in
`bundle/bin/` plus the application AOT snapshot as a shared library in
`bundle/lib/`. Whether that launcher inherits the VM's ability to spawn an
isolate from an AOT snapshot was unknown, and it decides whether distributions
that use `load: runtime` can keep `dart build cli` or must fall back to
`dart compile exe`.

## What the script does

`m11-step-1-build-cli-aot-host.sh` (run with
`bash docs/spikes/m11-step-1-build-cli-aot-host.sh`):

1. creates a temp workspace with a dependency-free `pubspec.yaml` (`dart build
   cli` resolves packages through `.dart_tool/package_config.json`, so one is
   required even with no dependencies) and runs `dart pub get`;
2. writes a trivial `module.dart` whose `main(List<String> args, SendPort host)`
   creates a `ReceivePort`, sends its `SendPort` to the host, echoes every
   command (`echo:<message>`), and closes on `exit`;
3. `dart compile aot-snapshot module.dart -o module.aot`;
4. writes `bin/main.dart` that calls `Isolate.spawnUri` on the module with
   `onExit: exitPort` and `errorsAreFatal: true`, sends `ping` once it has the
   isolate's command port, prints the reply, sends `exit`, and prints the
   `onExit` value;
5. `dart build cli -t bin/main.dart -o out`;
6. locates the executable by globbing `out/bundle/bin/*` (the name follows the
   entry point but is not a contract) and fails loudly with a directory listing
   if there is not exactly one;
7. prints the bundle layout and runs the executable with the absolute path to
   `module.aot`.

The script does not assume `out/bundle/bin/main`: it discovers the name. The
temp directory is removed by an `EXIT` trap.

## Result (this container, 2026-12-06)

Environment: Dart SDK 3.14.1 (stable, Tue Nov 17 2026) on `linux_x64`;
`Linux 6.8.0-151-generic #151-Ubuntu SMP ... x86_64 GNU/Linux`.

Script output, exit code 0:

```
== resolving package ==
Resolving dependencies...
Downloading packages...
Got dependencies!
== compiling AOT module ==
Generated: /tmp/tmp.GQFw2R15fb/module.aot
== building host with dart build cli ==
Compiling main...
Generating snapshot for main...
Generated: /tmp/tmp.GQFw2R15fb/out/bundle/lib/libdartaotmain.so
== artefact layout ==
bin/main
lib/libdartaotmain.so
== running (dart build cli host loads AOT module) ==
reply: echo:ping
onExit: null
```

| Step | Result |
|---|---|
| `dart compile aot-snapshot module.dart` | produced `module.aot` |
| `dart build cli -t bin/main.dart -o out` | exit 0; produced `out/bundle/bin/main` and `out/bundle/lib/libdartaotmain.so` |
| runner discovers `out/bundle/bin/*` | one executable, `main` |
| `Isolate.spawnUri(module.aot, …, errorsAreFatal: true, onExit: …)` from the bundle launcher | spawned without error |
| host → isolate `ping`, isolate → host reply | `reply: echo:ping` |
| isolate closes on `exit` | `onExit: null` (clean exit, no error) |
| process exit code | 0 |

Conclusion: the `dart build cli` artefact is a valid AOT host. The M5 result
carries over unchanged; no separate-process fallback and no `dart compile exe`
fallback is needed on Linux.

## Artefact layout a build must ship

`dart build cli -o <dir>` writes `<dir>/bundle/` (the `-o` path is a parent; the
bundle is always one level down, and the default is `build/cli/linux_x64/`):

```
bundle/
  bin/
    main                     # launcher (dartaotruntime-derived, ELF)
  lib/
    libdartaotmain.so        # the application AOT snapshot, as a shared library
```

Both halves are required. The launcher resolves `../lib/libdartaot<name>.so`
relative to its own directory — `strings bundle/bin/main` contains
`../lib/libdartaot%s.so`. Copying `bin/main` alone does **not** fail loudly: the
launcher falls back to `dartaotruntime` mode and tries to run its first argument
as a snapshot, which surfaces as an unrelated error in the app (observed:
`type 'Null' is not a subtype of type 'SendPort'` when that argument was the
module). Packaging must keep `bin/` and `lib/` together at that relative layout.

Second layout constraint, from the host side: `Isolate.spawnUri` resolves a
relative URI against the host's script URI, which for this artefact is
`bundle/bin/<exe>`. A relative module path therefore resolves inside `bin/`
(observed: `The uri(file:///…/bundle/bin/module.aot) … does not contain a valid
AOT snapshot`). The spike passes an absolute path; the runtime loader must do the
same, or resolve against the executable's directory.

## `dart build cli` flags: what is real

`dart build cli -h` on Dart 3.14.1 does **not** print only output/target/verbosity
options. The full option list is:

```
-h, --help
-o, --output=<path>
-t, --target=<path>
-p, --packages=<path>
    --enable-asserts
    --verbosity=<level>            [error|warning|info|all]
    --depfile=<path>
    --target-sanitizer             [none|asan|msan|tsan]
    --target-os                    [android, fuchsia, ios, linux, macos, windows]
    --target-arch                  [arm, arm64, arm64e, ia32, riscv32, riscv64, x64]
    --root-package=<name>
```

So the premise that `dart build cli` has no `--target-os`/`--target-arch` is
false: both flags exist. The real limitation is the other direction —
cross-**OS** is not available from this SDK. Verified:

```
$ dart build cli -t bin/main.dart -o out4 --target-os macos
Unsupported target platform macos_x64.
Supported target platforms: linux_arm, linux_arm64, linux_riscv64, linux_x64
$ echo $?
128
```

and `--target-os linux --target-arch x64` and `--target-arch arm64` both build
(exit 0), while only Linux targets are listed. So the flags cross **architectures
within the host OS**, not OSes.

Docs that overstate this (not edited in this step; follow-up docs batch):

- `docs/adr/0025-alterione-build-codegen-subprocess-contents.md:56` —
  "cross-targets via `--target-os`/`--target-arch`" (accepted ADR; would need a
  superseding note, not an edit).
- `docs/plan/M4.md:64` — same phrase; macOS/Windows named as targets the command
  cross-builds, which the SDK above refuses.
- `docs/plan/M5.md:77` — same phrase.
- `docs/spec/dart-language.md:189` — `[VERIFY: exact output path and flags on your
  SDK version]` is now answerable: `-o` writes `<output>/bundle/`, options as
  listed above; the marker can go.

## macOS / Windows — manual per-OS gate

Not run in this container. Before release, run
`bash docs/spikes/m11-step-1-build-cli-aot-host.sh` on macOS and Windows and
append the result to ADR-0007. If the `dart build cli` launcher cannot host an
AOT module there, distributions with `load: runtime` on that OS must use
`dart compile exe` (ADR-0007's per-OS record already gates the transport).

## Artifacts

- Script: `docs/spikes/m11-step-1-build-cli-aot-host.sh`
- ADR amendment: `docs/adr/0007-aot-extension-loading.md` (appended section
  "M11 — `dart build cli` as an AOT host")
- Open question update: `docs/spec/open-questions.md` T11
- Related: `docs/spikes/m5-step-1-aot-spawnuri.md` (the `dart compile exe` host)
