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

  /// Stores [data] as an immutable artifact and returns its reference.
  ///
  /// The reference is a JSON object `{sha256, size}` (section 15.6). Identical
  /// content is stored once. Used to keep binary tool output out of the model
  /// context.
  Future<Map<String, Object?>> artifactStore(List<int> data);

  /// Starts [argv] as a long-running process and returns its [ProcessHandle].
  ///
  /// Requires `process:<id>`. [envAllow] names the only environment variables
  /// the child receives; each name is resolved from the host secret store and
  /// requires `host.secret:<NAME>`. [cwd] sets the working directory. The start
  /// is journalled as a destructive host effect before the process runs
  /// (ADR-0033).
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  });

  /// Writes [data] to the standard input of the process [handle].
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data);

  /// Reads up to [maxBytes] of the standard output of [handle].
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  });

  /// Reads up to [maxBytes] of the standard error of [handle].
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  });

  /// Kills the process [handle].
  Future<void> processKill(ProcessHandle handle);

  /// Performs an HTTP request and returns the response [NetResponse] together
  /// with the [NetHandle] used to read or close the body.
  ///
  /// Requires `net:<host>`. When [stream] is `true` the response body is read
  /// incrementally through [netReadBody]; otherwise it is buffered fully and
  /// returned once the body is complete. A non-HTTPS request to a non-loopback
  /// host is rejected (ADR-0033, section 28.3).
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  });

  /// Reads up to [maxBytes] of the response body of [handle].
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536});

  /// Closes the response [handle] and releases its resources.
  Future<void> netClose(NetHandle handle);
}

/// An opaque handle to a process the extension started (ADR-0033).
///
/// The handle is JSON-native on the wire (a bare id string); it never carries a
/// core object across the host-call boundary.
final class ProcessHandle {
  /// Creates the handle for the process [id].
  const new(this.id);

  /// The host-assigned process identifier.
  final String id;
}

/// One chunk read from a process's standard output or error (ADR-0033).
///
/// [data] is the raw bytes read; [eof] is `true` once the stream is exhausted.
final class ProcessRead {
  /// Creates the read result from [data] and [eof].
  const new(this.data, this.eof);

  /// The bytes read.
  final List<int> data;

  /// Whether the stream has ended.
  final bool eof;
}

/// An opaque handle to an in-flight HTTP response (ADR-0033).
final class NetHandle {
  /// Creates the handle for the response [id].
  const new(this.id);

  /// The host-assigned response identifier.
  final String id;
}

/// The status line and headers of an HTTP response (ADR-0033).
final class NetResponse {
  /// Creates the response from [status] and [headers].
  const new(this.status, this.headers);

  /// The HTTP status code.
  final int status;

  /// The response headers, lower-cased names.
  final Map<String, String> headers;
}

/// One chunk read from an HTTP response body (ADR-0033).
final class NetRead {
  /// Creates the read result from [data] and [eof].
  const new(this.data, this.eof);

  /// The bytes read.
  final List<int> data;

  /// Whether the body has ended.
  final bool eof;
}
