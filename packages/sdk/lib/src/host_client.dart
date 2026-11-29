// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The host-call surface an extension reaches through `ExtensionContext.host`
/// (docs/spec/extensions.md, section 11.7; ADR-0030).
///
/// Every method exchanges JSON-native values only: an extension never receives
/// a core object. The host enforces the extension's effective permissions on
/// every call; a denied call throws [HostCallException] with code `forbidden`.
library;

/// Thrown when the host refuses or fails a host-call.
///
/// [code] is one of the host error codes (`forbidden`, `invalid_path`,
/// `invalid_request`, `failed`); [message] is human-readable and never carries
/// a secret.
final class HostCallException implements Exception {
  /// Creates the error with the [code] and [message] the host reported.
  const new(this.code, this.message);

  /// The error code, for example `forbidden`.
  final String code;

  /// The human-readable message (never a secret).
  final String message;

  @override
  String toString() => 'HostCallException($code: $message)';
}

/// The host operations an extension may request.
///
/// Obtained from [ExtensionContext.host]. In loaded mode the calls travel as
/// `host.request`/`host.result`/`host.error` frames (ADR-0030); in built-in
/// mode the host calls the core `HostApi` directly. The same extension source
/// runs in both modes.
abstract interface class HostClient {
  /// Returns the text of the file at [path].
  Future<String> read(String path);

  /// Overwrites the file at [path] with [content].
  Future<void> write(String path, String content);

  /// Creates the file at [path] with [content]; never overwrites an existing
  /// file.
  Future<void> create(String path, String content);

  /// Deletes the file at [path].
  Future<void> delete(String path);

  /// Lists the entries under the directory [path].
  Future<List<String>> list(String path);

  /// Searches the files under [path] for [query].
  Future<List<Map<String, Object?>>> search(String path, String query);

  /// Runs [argv] as a command without a shell and returns its result.
  Future<Map<String, Object?>> shell(List<String> argv);

  /// Returns the secret named [name] to the caller.
  Future<String> secret(String name);

  /// Performs a GET for [uri] and returns the response body.
  Future<String> netGet(String uri);

  /// Stores a memory [draft] (a JSON object) and returns its identifier.
  Future<String> memoryStore(Map<String, Object?> draft);

  /// Returns memory entries matching [query].
  Future<List<Map<String, Object?>>> memoryRecall(String query);
}
