// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/app_event_bus.dart';
import '../../data/connection_repository.dart';
import '../../data/event_mapper.dart';
import '../../domain/app_event.dart';
import '../../domain/connection_error.dart';
import '../../domain/connection_status.dart';

/// The state the connection screen renders.
final class ConnectionSnapshot {
  /// Creates a snapshot, defaulting to the initial [ConnectionStatus.connecting].
  const new({
    this.status = ConnectionStatus.connecting,
    this.baseUrl,
    this.info,
    this.health,
    this.message,
    this.events = const <AppEvent>[],
  });

  /// The connection lifecycle.
  final ConnectionStatus status;

  /// The daemon base URL, shown but never mixed with the token.
  final Uri? baseUrl;

  /// `GET /v1/info` after a successful probe.
  final ServerInfo? info;

  /// `GET /v1/health` after a successful probe.
  final String? health;

  /// A secret-free error or token hint for the failed transitions.
  final String? message;

  /// The most recent mapped events, oldest first, capped by the cubit.
  final List<AppEvent> events;

  /// The text safe to copy into a bug report: the base URL only.
  String get diagnostics => 'base_url: ${baseUrl ?? 'unknown'}';

  /// Returns a copy with the given fields replaced.
  ConnectionSnapshot copyWith({
    ConnectionStatus? status,
    Uri? baseUrl,
    ServerInfo? info,
    String? health,
    String? message,
    List<AppEvent>? events,
  }) => ConnectionSnapshot(
    status: status ?? this.status,
    baseUrl: baseUrl ?? this.baseUrl,
    info: info ?? this.info,
    health: health ?? this.health,
    message: message ?? this.message,
    events: events ?? this.events,
  );
}

/// Probes the daemon in order — info, protocol version, health — before
/// subscribing to the event stream, so a rejected token shows `unauthorized`
/// instead of a silent reconnect loop (docs/spec/clients-cli.md, section 20).
@lazySingleton
final class ConnectionCubit extends Cubit<ConnectionSnapshot> {
  /// Creates the cubit over [repository], publishing mapped events on [bus].
  new(this._repository, this._bus)
    : _mapper = AgentEventMapper(),
      super(ConnectionSnapshot(baseUrl: _repository.baseUrl));

  final ConnectionRepository _repository;
  final AppEventBus _bus;
  final AgentEventMapper _mapper;
  StreamSubscription<AgentEvent>? _subscription;

  // Bumped on every connect, suspend, and close. In-flight probes and
  // stream callbacks capture their generation and abort once it moves, so a
  // background cancel cannot be undone by a probe completing late.
  int _generation = 0;
  bool _suspended = false;

  bool _isStale(int generation) => isClosed || generation != _generation;

  static const String _tokenHint =
      'unauthorized: supply a token with ALTERIONE_TOKEN_FILE '
      'or ALTERIONE_TOKEN';

  /// Probes info, version, and health, then subscribes from the last `seq`.
  ///
  /// A 401/403 becomes [ConnectionStatus.unauthorized] with a token hint; a
  /// different protocol major version becomes
  /// [ConnectionStatus.versionMismatch]; any other probe failure becomes
  /// [ConnectionStatus.unavailable], which the screen offers to Retry.
  /// [ConnectionStatus.reconnecting] is reserved for a subscription that
  /// actually ended (see [_resubscribe]); the production stream owner
  /// reconnects internally, so a silent stall is not observable here.
  Future<void> connect() async {
    final int generation = ++_generation;
    _suspended = false;
    emit(ConnectionSnapshot(baseUrl: _repository.baseUrl));
    try {
      final ServerInfo info = await _repository.getInfo();
      if (_isStale(generation)) return;
      _repository.verifyVersion(info);
      final String health = await _repository.health();
      if (_isStale(generation)) return;
      emit(
        state.copyWith(
          status: ConnectionStatus.connected,
          info: info,
          health: health,
        ),
      );
      _subscribe(generation);
    } on UnauthorizedError {
      if (_isStale(generation)) return;
      emit(
        state.copyWith(
          status: ConnectionStatus.unauthorized,
          message: _tokenHint,
        ),
      );
    } on VersionMismatchError catch (error) {
      if (_isStale(generation)) return;
      emit(
        state.copyWith(
          status: ConnectionStatus.versionMismatch,
          message: error.message,
        ),
      );
    } on ConnectionError catch (error) {
      if (_isStale(generation)) return;
      emit(
        state.copyWith(
          status: ConnectionStatus.unavailable,
          message: error.message,
        ),
      );
    } on Object catch (error) {
      if (_isStale(generation)) return;
      emit(
        state.copyWith(status: ConnectionStatus.unavailable, message: '$error'),
      );
    }
  }

  /// Cancels the event subscription and preserves the connection state so
  /// [resume] can reopen it from the last seen `seq`. A no-op unless a probe
  /// or stream is live, and when already suspended.
  Future<void> suspend() async {
    if (_suspended) return;
    final ConnectionStatus status = state.status;
    if (status != ConnectionStatus.connecting &&
        status != ConnectionStatus.connected &&
        status != ConnectionStatus.reconnecting) {
      return;
    }
    _suspended = true;
    final int generation = ++_generation;
    final StreamSubscription<AgentEvent>? subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    // A resume during the cancel superseded this suspend.
    if (_isStale(generation) || !_suspended) return;
    emit(state.copyWith(status: ConnectionStatus.suspended));
  }

  /// Re-probes and resubscribes after [suspend]; a no-op when not suspended.
  Future<void> resume() async {
    if (!_suspended) return;
    _suspended = false;
    await connect();
  }

  void _subscribe(int generation) {
    unawaited(_subscription?.cancel());
    _subscription = _repository
        .events(since: _mapper.lastSeq)
        .listen(
          (AgentEvent event) => _onEvent(event, generation),
          onError: (Object error, StackTrace stackTrace) =>
              _resubscribe(generation),
          onDone: () => _resubscribe(generation),
          cancelOnError: true,
        );
  }

  /// Handles a subscription that actually ended. `alteri_one_client` owns the
  /// stream and reconnects internally, so this fallback is normally unreachable
  /// in production; it keeps a replaced or short-lived stream from leaving the
  /// shell on `connected`.
  void _resubscribe(int generation) {
    if (_isStale(generation) || _suspended) return;
    if (state.status == ConnectionStatus.shuttingDown) return;
    emit(state.copyWith(status: ConnectionStatus.reconnecting));
    _subscribe(generation);
  }

  void _onEvent(AgentEvent event, int generation) {
    if (_isStale(generation) || _suspended) return;
    final AppEvent? mapped = _mapper.map(event);
    if (mapped == null) return;
    _bus.add(mapped);
    if (mapped is ServerShutdownEvent) {
      emit(
        state.copyWith(
          status: ConnectionStatus.shuttingDown,
          events: _log(mapped),
        ),
      );
      final StreamSubscription<AgentEvent>? subscription = _subscription;
      _subscription = null;
      unawaited(subscription?.cancel());
      return;
    }
    emit(
      state.copyWith(
        status: state.status == ConnectionStatus.reconnecting
            ? ConnectionStatus.connected
            : state.status,
        events: _log(mapped),
      ),
    );
  }

  List<AppEvent> _log(AppEvent event) {
    const int limit = 100;
    final List<AppEvent> next = <AppEvent>[...state.events, event];
    return next.length > limit ? next.sublist(next.length - limit) : next;
  }

  @override
  Future<void> close() async {
    _generation++;
    final StreamSubscription<AgentEvent>? subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    await super.close();
  }
}
