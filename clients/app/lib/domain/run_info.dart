// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A run as the client shell renders it, mapped from the REST `RunView` in the
/// data layer so presentation code never imports `alteri_one_client`.
final class RunInfo {
  /// Creates a run summary.
  const new({
    required this.id,
    required this.profile,
    required this.state,
    this.steps = 0,
    this.result,
    this.changedFiles = const <String>[],
    this.taints,
  });

  /// The run identifier.
  final String id;

  /// The profile the run executes.
  final String profile;

  /// The run-state name, for example `running` or `completed`.
  final String state;

  /// Journal steps completed so far.
  final int steps;

  /// The final reply text when the run completed, else `null`.
  final String? result;

  /// Files the run changed, from the journal's host-effect records.
  final List<String> changedFiles;

  /// Taint labels the run carries, or `null` when the run view does not expose
  /// them. `GET /v1/runs` carries no taint labels today.
  final List<String>? taints;

  /// Returns a copy with the given fields replaced.
  RunInfo copyWith({
    String? state,
    int? steps,
    String? result,
    List<String>? changedFiles,
    List<String>? taints,
  }) => RunInfo(
    id: id,
    profile: profile,
    state: state ?? this.state,
    steps: steps ?? this.steps,
    result: result ?? this.result,
    changedFiles: changedFiles ?? this.changedFiles,
    taints: taints ?? this.taints,
  );
}
