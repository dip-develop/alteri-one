# 0055. Flutter client uses `flutter_bloc` and `get_it`

- Status: Accepted
- Date: 2026-12-16

## Context

`docs/spec/clients-cli.md` section 20 prescribes the four client layers
(`data/`, `domain/`, `presentation/`, `di/`) and names the presenters
(`ConnectionCubit`, `ChatBloc`, `ApprovalsBloc`, `RunsBloc`, `MemoryCubit`,
`ExtensionsCubit`, `TriggersCubit`, `DiagnosticsCubit`), but not the packages
that implement them. The core already uses `bloc`; `flutter_bloc` is the Flutter
binding for the same primitives, and the client needs a service locator for
the `@injectable` registrations the `di/` layer is specified around. Both
packages were owner-approved before M10 Batch 1 and added to the dependency
table in section 6 of `docs/spec/architecture.md`.

## Decision

The client uses `flutter_bloc` for its presenters and `get_it` (with
`injectable` code generation) for the `di/` layer. Both are client-only: the
architecture check forbids `flutter_bloc` in `runtime/core`, which keeps
plain `bloc`. Presenter singletons that outlive a widget (`ConnectionCubit`)
are provided with `BlocProvider.value` from the container and are never closed
by a widget; blocs that own only screen state are created per screen.

## Alternatives

- **`package:provider` with `ChangeNotifier`.** Rejected: no event model, so
  the one-place SSE-to-bloc mapping and the replayable event bus would be
  hand-built; the core's bloc vocabulary already exists.
- **Hand-rolled `InheritedWidget` wiring without a locator.** Rejected: the
  `di/` layer and the `dev`/`prod`/`test` environments are specified; a
  locator with generated registrations keeps that seam explicit and testable.
- **`riverpod`.** Rejected: duplicates the core's bloc concepts and adds a
  second state paradigm to the codebase.
- **A global variable for the client singleton.** Rejected: the dependency
  table and the architecture check exist to keep wiring visible.

## Consequences

- `docs/spec/architecture.md` lists `flutter_bloc` and `get_it` as
  client-only dependencies; `tools/arch_check` allowlists them for
  `clients/app` only.
- Presenters are plain Dart objects testable with `blocTest` and mock
  repositories; no widget is needed to test a state machine.
- A presenter registered as a `lazySingleton` has a process lifetime, so a
  widget that shows it must not close it.
