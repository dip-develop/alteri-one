// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The host-side seam an extension's host-calls are routed through
/// (docs/spec/extensions.md, section 11.7; ADR-0030, ADR-0033).
///
/// The concrete [HostApi] (application layer) implements this; the extension
/// transport (infrastructure) holds one per loaded extension and routes each
/// `host.request` frame to [dispatch]. Keeping the seam in the domain layer lets
/// the transport depend on an abstraction without importing the application
/// type. [dispatch] returns a JSON-native value only; an extension never
/// receives a core object.
abstract interface class HostCallPort {
  /// Runs the host operation [op] with [args] and returns a JSON-native result.
  ///
  /// Throws a host-call exception (`HostCallForbidden`, `InvalidPathException`,
  /// `InvalidRequestException`, `ShellRejectedException`) the transport maps to
  /// a `host.error` frame; an unknown [op] throws
  /// [InvalidRequestException].
  Future<Object?> dispatch(String op, Map<String, Object?> args);

  /// Releases every resource this port holds: spawned child processes are
  /// killed and open HTTP responses are closed (ADR-0033).
  ///
  /// The transport calls this when the extension is drained or killed, so a
  /// stopped extension leaves no orphaned child process or socket. Idempotent.
  void close();
}

/// An opaque handle to a child process the host started (ADR-0033).
///
/// The concrete process lives in the infrastructure layer; the application and
/// domain layers only pass the handle back to [HostProcess].
final class HostProcessHandle {
  /// Creates the handle for the process [id].
  const new(this.id);

  /// The host-assigned process identifier.
  final String id;
}

/// One chunk read from a child process's standard output or error (ADR-0033).
final class HostProcessRead {
  /// Creates the read result from [data] and [eof].
  const new(this.data, this.eof);

  /// The bytes read.
  final List<int> data;

  /// Whether the stream has ended.
  final bool eof;
}

/// Starts and drives a long-running child process on the host's behalf
/// (ADR-0033).
///
/// Seam: the production implementation is backed by `dart:io` `Process` and
/// lives in the infrastructure layer; the application layer depends on this
/// abstraction so it never imports `dart:io`. The child receives only the
/// environment the caller resolved (an allowlist), never the parent's full
/// environment.
abstract interface class HostProcess {
  /// Starts [argv] and returns its [HostProcessHandle].
  ///
  /// [env] is the complete child environment (already resolved from the secret
  /// store by the caller); [cwd] is the working directory, or `null` for the
  /// host default.
  Future<HostProcessHandle> start(
    List<String> argv, {
    Map<String, String> env = const {},
    String? cwd,
  });

  /// Writes [data] to the standard input of [handle].
  Future<void> writeStdin(HostProcessHandle handle, List<int> data);

  /// Reads up to [maxBytes] of the standard output of [handle].
  Future<HostProcessRead> readStdout(
    HostProcessHandle handle, {
    int maxBytes = 65536,
  });

  /// Reads up to [maxBytes] of the standard error of [handle].
  Future<HostProcessRead> readStderr(
    HostProcessHandle handle, {
    int maxBytes = 65536,
  });

  /// Kills the process [handle].
  Future<void> kill(HostProcessHandle handle);

  /// Kills every process this seam started. Idempotent.
  void close();
}

/// An opaque handle to an in-flight HTTP response (ADR-0033).
final class HostHttpHandle {
  /// Creates the handle for the response [id].
  const new(this.id);

  /// The host-assigned response identifier.
  final String id;
}

/// The status line and headers of an HTTP response (ADR-0033).
final class HostHttpResponse {
  /// Creates the response from [status] and [headers].
  const new(this.status, this.headers);

  /// The HTTP status code.
  final int status;

  /// The response headers, lower-cased names.
  final Map<String, String> headers;
}

/// One chunk read from an HTTP response body (ADR-0033).
final class HostHttpRead {
  /// Creates the read result from [data] and [eof].
  const new(this.data, this.eof);

  /// The bytes read.
  final List<int> data;

  /// Whether the body has ended.
  final bool eof;
}

/// Performs HTTP requests on the host's behalf (ADR-0033).
///
/// Seam: the production implementation is backed by `dart:io` `HttpClient` and
/// lives in the infrastructure layer. A streamed request returns once the
/// response headers arrive and buffers the body for [readBody]; a non-streamed
/// request buffers the whole body before returning.
abstract interface class HostHttpClient {
  /// Performs [method] against [uri] and returns the response handle and
  /// status.
  ///
  /// When [stream] is `true` the body is read incrementally through [readBody];
  /// otherwise it is buffered fully before this returns.
  Future<({HostHttpHandle handle, HostHttpResponse response})> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
  });

  /// Reads up to [maxBytes] of the response body of [handle].
  Future<HostHttpRead> readBody(HostHttpHandle handle, {int maxBytes = 65536});

  /// Closes the response [handle] and releases its resources.
  Future<void> close(HostHttpHandle handle);

  /// Closes every response this seam holds. Idempotent.
  void closeAll();
}
