// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/app_event_bus.dart';
import '../../data/approvals_repository.dart';
import '../../domain/app_event.dart';
import '../../domain/approval_error.dart';
import '../../domain/approval_info.dart';

/// Inputs the approvals pane sends to [ApprovalsBloc].
sealed class ApprovalsEvent {
  const new();
}

/// Loads the pending approvals from REST.
final class ApprovalsLoadRequested extends ApprovalsEvent {
  const new();
}

/// Records the owner's decision for approval [id].
final class ApprovalDecisionRequested extends ApprovalsEvent {
  const new({required this.id, required this.approved});

  /// The approval identifier.
  final String id;

  /// Whether the owner approved the tool call.
  final bool approved;
}

/// An [AppEvent] arrived from the connection layer over the bus.
final class ApprovalsAppEventReceived extends ApprovalsEvent {
  const new(this.event);

  /// The mapped event.
  final AppEvent event;
}

/// The state the approvals pane renders.
final class ApprovalsState {
  const new({
    this.approvals = const <ApprovalInfo>[],
    this.loading = false,
    this.loaded = false,
    this.error,
    this.readOnly = false,
    this.readOnlyMessage,
    this.pendingId,
  });

  /// The approvals still waiting for a decision.
  final List<ApprovalInfo> approvals;

  /// Whether a list request is in flight.
  final bool loading;

  /// Whether at least one list request has completed.
  final bool loaded;

  /// A list or decision failure, cleared on the next successful call.
  final String? error;

  /// Whether the token lacks the scope the last request needed; the pane
  /// stays read-only instead of showing an error.
  final bool readOnly;

  /// The notice shown while [readOnly]: the generic notice when the list was
  /// rejected, the approve notice when a decision was.
  final String? readOnlyMessage;

  /// The approval whose decision request is in flight, if any.
  final String? pendingId;

  /// Returns a copy with the given fields replaced.
  ApprovalsState copyWith({
    List<ApprovalInfo>? approvals,
    bool? loading,
    bool? loaded,
    Object? error = _unset,
    bool? readOnly,
    Object? readOnlyMessage = _unset,
    Object? pendingId = _unset,
  }) => ApprovalsState(
    approvals: approvals ?? this.approvals,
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

/// Lists pending approvals, records decisions, and folds in live events from
/// [AppEventBus].
///
/// A 401 or 403 means the token lacks the scope the call needs (`read` for the
/// list, `approve` for a decision): the pane goes read-only, it does not show
/// an error dialog.
@lazySingleton
final class ApprovalsBloc extends Bloc<ApprovalsEvent, ApprovalsState> {
  /// Creates the bloc over [repository] and subscribes to [bus].
  new(this._repository, AppEventBus bus) : super(const ApprovalsState()) {
    on<ApprovalsLoadRequested>(_onLoad);
    on<ApprovalDecisionRequested>(_onDecision);
    on<ApprovalsAppEventReceived>(_onAppEvent);
    _busSubscription = bus.events.listen(
      (AppEvent event) => add(ApprovalsAppEventReceived(event)),
    );
  }

  final ApprovalsRepository _repository;
  late final StreamSubscription<AppEvent> _busSubscription;

  /// Bumped by every load and refetch. Handlers for different event types run
  /// concurrently, so a load can be overtaken by a newer one; only the newest
  /// may apply its snapshot.
  int _loadGeneration = 0;

  static const String _fallbackError = 'the daemon is unreachable';

  Future<void> _onLoad(
    ApprovalsLoadRequested event,
    Emitter<ApprovalsState> emit,
  ) => _load(emit);

  Future<void> _load(Emitter<ApprovalsState> emit) async {
    final int generation = ++_loadGeneration;
    // Clearing read-only at the start (not only on success) is what lets a
    // retry after a scope fix re-enable the pane even while it loads.
    emit(
      state.copyWith(
        loading: true,
        error: null,
        readOnly: false,
        readOnlyMessage: null,
      ),
    );
    try {
      final List<ApprovalInfo> approvals = await _repository.listApprovals();
      if (generation != _loadGeneration) return;
      emit(
        state.copyWith(
          approvals: approvals,
          loading: false,
          loaded: true,
          error: null,
          readOnly: false,
          readOnlyMessage: null,
        ),
      );
    } on ApprovalReadOnlyError catch (error) {
      if (generation != _loadGeneration) return;
      emit(
        state.copyWith(
          loading: false,
          loaded: true,
          readOnly: true,
          readOnlyMessage: error.message,
          error: null,
        ),
      );
    } on ApprovalError catch (error) {
      if (generation != _loadGeneration) return;
      emit(state.copyWith(loading: false, loaded: true, error: error.message));
    } on Object {
      if (generation != _loadGeneration) return;
      emit(state.copyWith(loading: false, loaded: true, error: _fallbackError));
    }
  }

  Future<void> _onDecision(
    ApprovalDecisionRequested event,
    Emitter<ApprovalsState> emit,
  ) async {
    if (state.pendingId != null) return;
    emit(state.copyWith(pendingId: event.id, error: null));
    try {
      await _repository.decideApproval(event.id, event.approved);
      emit(state.copyWith(pendingId: null));
      await _load(emit);
    } on ApprovalReadOnlyError catch (error) {
      emit(
        state.copyWith(
          pendingId: null,
          readOnly: true,
          readOnlyMessage: error.message,
          error: null,
        ),
      );
    } on ApprovalNotFoundError catch (error) {
      emit(state.copyWith(pendingId: null, error: error.message));
      await _refetch(emit);
    } on ApprovalAlreadyDecidedError catch (error) {
      emit(state.copyWith(pendingId: null, error: error.message));
      await _refetch(emit);
    } on ApprovalError catch (error) {
      emit(state.copyWith(pendingId: null, error: error.message));
    } on Object {
      emit(state.copyWith(pendingId: null, error: _fallbackError));
    }
  }

  /// Refetches the list without touching the error just emitted, so a stale
  /// approval's conflict message survives its own refetch.
  Future<void> _refetch(Emitter<ApprovalsState> emit) async {
    final int generation = ++_loadGeneration;
    try {
      final List<ApprovalInfo> approvals = await _repository.listApprovals();
      if (generation != _loadGeneration) return;
      // Loading is cleared here because a superseded load that set it returns
      // silently on the generation guard and would otherwise leave it stuck.
      emit(state.copyWith(approvals: approvals, loading: false, loaded: true));
    } on Object {
      // The conflict message is already emitted; a failed refetch must not
      // hide it. Only the loading flag a superseded load left behind is
      // cleared, and only while this refetch is still the latest generation.
      if (generation == _loadGeneration && state.loading) {
        emit(state.copyWith(loading: false));
      }
    }
  }

  Future<void> _onAppEvent(
    ApprovalsAppEventReceived received,
    Emitter<ApprovalsState> emit,
  ) async {
    final AppEvent event = received.event;
    switch (event) {
      case ApprovalRequestedEvent():
        await _load(emit);
      case ApprovalResolvedEvent(:final approvalId):
        emit(
          state.copyWith(
            approvals: state.approvals
                .where((ApprovalInfo approval) => approval.id != approvalId)
                .toList(),
          ),
        );
        await _load(emit);
      default:
        break;
    }
  }

  @override
  Future<void> close() async {
    await _busSubscription.cancel();
    await super.close();
  }
}
