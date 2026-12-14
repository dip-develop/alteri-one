// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/triggers_repository.dart';
import '../../domain/trigger_error.dart';
import '../../domain/trigger_info.dart';

/// The state the triggers pane renders.
final class TriggersSnapshot {
  const new({
    this.triggers = const <TriggerInfo>[],
    this.loading = false,
    this.loaded = false,
    this.error,
    this.readOnly = false,
    this.readOnlyMessage,
    this.pendingId,
  });

  /// The loaded triggers.
  final List<TriggerInfo> triggers;

  /// Whether a list request is in flight.
  final bool loading;

  /// Whether at least one list request has completed.
  final bool loaded;

  /// A list or toggle failure, cleared on the next successful call.
  final String? error;

  /// Whether the token lacks the scope the last request needed; the pane
  /// stays read-only instead of showing an error.
  final bool readOnly;

  /// The notice shown while [readOnly]: the generic notice when the list
  /// (`read`) was rejected, the admin notice when a toggle was.
  final String? readOnlyMessage;

  /// The trigger whose enable/disable request is in flight, if any.
  final String? pendingId;

  /// Returns a copy with the given fields replaced.
  TriggersSnapshot copyWith({
    List<TriggerInfo>? triggers,
    bool? loading,
    bool? loaded,
    Object? error = _unset,
    bool? readOnly,
    Object? readOnlyMessage = _unset,
    Object? pendingId = _unset,
  }) => TriggersSnapshot(
    triggers: triggers ?? this.triggers,
    loading: loading ?? this.loading,
    loaded: loaded ?? this.loaded,
    error: identical(error, _unset) ? this.error : error as String?,
    readOnly: readOnly ?? this.readOnly,
    readOnlyMessage: identical(readOnlyMessage, _unset)
        ? this.readOnlyMessage
        : readOnlyMessage as String?,
    pendingId: identical(pendingId, _unset)
        ? this.pendingId
        : pendingId as String?,
  );

  static const Object _unset = Object();
}

/// Lists the triggers over REST and toggles them with `PATCH /v1/triggers/{id}`.
///
/// The event stream carries no `triggers` topic (docs/spec/api.md, section
/// 16.4), so the list is refetched after a change instead of following events.
/// A 401 or 403 means the token lacks the scope the call needs (`read` for
/// the list, `admin` for a toggle): the pane goes read-only, it does not show
/// an error dialog.
@lazySingleton
final class TriggersCubit extends Cubit<TriggersSnapshot> {
  /// Creates the cubit over [repository].
  new(this._repository) : super(const TriggersSnapshot());

  final TriggersRepository _repository;

  static const String _fallbackError = 'the daemon is unreachable';

  /// Loads the trigger list; Refresh calls it again.
  Future<void> load() async {
    if (state.loading) return;
    emit(
      state.copyWith(
        loading: true,
        error: null,
        readOnly: false,
        readOnlyMessage: null,
      ),
    );
    try {
      final List<TriggerInfo> triggers = await _repository.listTriggers();
      emit(
        state.copyWith(
          triggers: triggers,
          loading: false,
          loaded: true,
          error: null,
          readOnly: false,
          readOnlyMessage: null,
        ),
      );
    } on TriggerReadOnlyError catch (error) {
      emit(
        state.copyWith(
          loading: false,
          loaded: true,
          readOnly: true,
          readOnlyMessage: error.message,
          error: null,
        ),
      );
    } on TriggerError catch (error) {
      emit(state.copyWith(loading: false, loaded: true, error: error.message));
    } on Object {
      emit(state.copyWith(loading: false, loaded: true, error: _fallbackError));
    }
  }

  /// Enables or disables trigger [id], then refetches the list.
  Future<void> setEnabled(String id, bool enabled) async {
    if (state.pendingId != null) return;
    emit(state.copyWith(pendingId: id, error: null));
    try {
      await _repository.setEnabled(id, enabled);
      emit(state.copyWith(pendingId: null));
      await load();
    } on TriggerReadOnlyError catch (error) {
      emit(
        state.copyWith(
          pendingId: null,
          readOnly: true,
          readOnlyMessage: error.message,
          error: null,
        ),
      );
    } on TriggerError catch (error) {
      emit(state.copyWith(pendingId: null, error: error.message));
    } on Object {
      emit(state.copyWith(pendingId: null, error: _fallbackError));
    }
  }
}
