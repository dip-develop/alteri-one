// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/extensions_repository.dart';
import '../../domain/extension_info.dart';
import '../../domain/extensions_error.dart';

/// The state the extensions pane renders.
final class ExtensionsSnapshot {
  const new({
    this.extensions = const <ExtensionInfo>[],
    this.loading = false,
    this.loaded = false,
    this.error,
    this.readOnly = false,
  });

  /// The registered extensions, in the order the daemon lists them.
  final List<ExtensionInfo> extensions;

  /// Whether a list request is in flight.
  final bool loading;

  /// Whether at least one list request has completed.
  final bool loaded;

  /// A list failure, cleared on the next successful load.
  final String? error;

  /// Whether the token lacks the scope the list needs; the pane stays
  /// read-only instead of showing an error.
  final bool readOnly;

  /// Returns a copy with the given fields replaced.
  ExtensionsSnapshot copyWith({
    List<ExtensionInfo>? extensions,
    bool? loading,
    bool? loaded,
    Object? error = _unset,
    bool? readOnly,
  }) => ExtensionsSnapshot(
    extensions: extensions ?? this.extensions,
    loading: loading ?? this.loading,
    loaded: loaded ?? this.loaded,
    error: identical(error, _unset) ? this.error : error as String?,
    readOnly: readOnly ?? this.readOnly,
  );

  static const Object _unset = Object();
}

/// Loads the extension list over REST.
///
/// The event stream carries no `extensions` topic (docs/spec/api.md, section
/// 16.4), so the pane never claims a live update: it reloads on open and when
/// the owner presses Refresh.
@lazySingleton
final class ExtensionsCubit extends Cubit<ExtensionsSnapshot> {
  /// Creates the cubit over [repository].
  new(this._repository) : super(const ExtensionsSnapshot());

  final ExtensionsRepository _repository;

  static const String _fallbackError = 'the daemon is unreachable';

  /// Loads the extension list; Refresh calls it again.
  Future<void> load() async {
    if (state.loading) return;
    emit(state.copyWith(loading: true, error: null, readOnly: false));
    try {
      final List<ExtensionInfo> extensions = await _repository.listExtensions();
      emit(
        state.copyWith(
          extensions: extensions,
          loading: false,
          loaded: true,
          error: null,
          readOnly: false,
        ),
      );
    } on ExtensionsReadOnlyError {
      emit(
        state.copyWith(
          loading: false,
          loaded: true,
          readOnly: true,
          error: null,
        ),
      );
    } on ExtensionsError catch (error) {
      emit(state.copyWith(loading: false, loaded: true, error: error.message));
    } on Object {
      emit(state.copyWith(loading: false, loaded: true, error: _fallbackError));
    }
  }
}
