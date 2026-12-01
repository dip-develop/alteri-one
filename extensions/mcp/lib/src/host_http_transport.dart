// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:mcp_dart/mcp_dart.dart';

// The transport takes named parameters that differ from the private field names,
// so initializing formals cannot be used.
// ignore_for_file: prefer_initializing_formals

/// A client [Transport] that speaks Streamable HTTP to an MCP server through the
/// host HTTP capability (ADR-0033, docs/spec/integrations-lsp-mcp.md §28.3).
///
/// The production extension must not touch `dart:io` or `package:http`
/// (extensions/AGENTS.md): every request goes through
/// [HostClient.netRequest] / `netReadBody` / `netClose`, and the host enforces
/// the `net:<host>` permission, exact-host matching, and the §28.3
/// loopback/TLS address rule before the request runs. This is the host-backed
/// counterpart of `mcp_dart`'s `StreamableHttpClientTransport`.
///
/// The transport POSTs one JSON-RPC message per request with
/// `Accept: application/json, text/event-stream`. A `text/event-stream`
/// response is parsed as Server-Sent Events; an `application/json` response is
/// dispatched directly. The negotiated `mcp-session-id` is echoed on later
/// requests and the negotiated `MCP-Protocol-Version` is sent as a header.
final class HostHttpTransport
    implements Transport, ProtocolVersionAwareTransport {
  /// Creates a transport that talks to [url] through [host].
  ///
  /// [id] is the `net:<host>` permission the host checks. [url] must be an
  /// absolute `http`/`https` URL without user info or a fragment; a non-loopback
  /// host requires `https` (docs/spec/integrations-lsp-mcp.md §28.3). The check
  /// is repeated host-side, which is authoritative.
  new({
    required HostClient host,
    required String url,
    String? id,
    int maxBodyBytes = defaultMaxBodyBytes,
  }) : _host = host,
       _url = Uri.parse(url),
       _id = id,
       _maxBodyBytes = maxBodyBytes {
    _validateAddress(_url);
  }

  final HostClient _host;
  final Uri _url;
  final String? _id;
  final int _maxBodyBytes;

  String? _sessionId;
  var _closed = false;

  @override
  void Function()? onclose;

  @override
  void Function(Error error)? onerror;

  @override
  void Function(JsonRpcMessage message)? onmessage;

  /// The session id assigned by the server, if any.
  @override
  String? get sessionId => _sessionId;

  /// The negotiated MCP protocol version, once known (set by the protocol layer).
  @override
  String? protocolVersion;

  @override
  Future<void> start() async {
    _closed = false;
  }

  @override
  Future<void> send(JsonRpcMessage message, {int? relatedRequestId}) async {
    if (_closed) {
      throw StateError('Cannot send: HostHttpTransport is closed');
    }
    final headers = <String, String>{
      'content-type': 'application/json',
      'accept': 'application/json, text/event-stream',
      'mcp-session-id': ?_sessionId,
      'MCP-Protocol-Version': ?protocolVersion,
    };
    final body = utf8.encode(jsonEncode(message.toJson()));

    final ({NetHandle handle, NetResponse response}) result;
    try {
      result = await _host.netRequest(
        'POST',
        _url.toString(),
        headers: headers,
        body: body,
        stream: true,
        id: _id,
      );
    } on Object catch (e, s) {
      final error = e is Error ? e : StateError('net.request failed: $e');
      _reportError(error);
      Error.throwWithStackTrace(error, s);
    }

    final handle = result.handle;
    final response = result.response;
    final status = response.status;

    // A server assigns a session id only on a successful response.
    final responseSession = response.headers['mcp-session-id'];
    if (responseSession != null && _sessionId == null) {
      _sessionId = responseSession;
    }

    if (status < 200 || status >= 300) {
      final text = await _readAll(handle);
      await _safeClose(handle);
      // A 404 with a session id means the session is gone; surface it clearly.
      throw McpError(0, 'Streamable HTTP request failed (HTTP $status): $text');
    }

    // 202 Accepted: no body to process.
    if (status == 202) {
      await _safeClose(handle);
      return;
    }

    final contentType = response.headers['content-type'];
    final mediaType = contentType?.split(';').first.trim().toLowerCase();

    if (mediaType == 'text/event-stream') {
      await _consumeSse(handle);
      return;
    }
    if (mediaType == 'application/json') {
      final text = await _readAll(handle);
      await _safeClose(handle);
      _dispatchJson(text);
      return;
    }
    // Unknown content type: drain and report.
    await _safeClose(handle);
    throw StreamableHttpError(-1, 'Unexpected content type: $contentType');
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    onclose?.call();
  }

  void _dispatchJson(String text) {
    if (text.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on Object catch (e) {
      _report('malformed JSON body: $e');
      return;
    }
    if (decoded is List) {
      for (final item in decoded) {
        _dispatchOne(item);
      }
      return;
    }
    _dispatchOne(decoded);
  }

  void _dispatchOne(Object? item) {
    if (item is! Map<String, dynamic>) {
      _report('JSON-RPC message is not an object');
      return;
    }
    final JsonRpcMessage message;
    try {
      message = JsonRpcMessage.fromJson(item);
    } on Object catch (e) {
      _report('invalid JSON-RPC message: $e');
      return;
    }
    try {
      onmessage?.call(message);
    } on Object catch (e) {
      _report('onmessage handler threw: $e');
    }
  }

  /// Consumes a `text/event-stream` body, dispatching each `data:` payload as a
  /// JSON-RPC message.
  Future<void> _consumeSse(NetHandle handle) async {
    final buffer = StringBuffer();
    while (true) {
      final NetRead read;
      try {
        read = await _host.netReadBody(handle);
      } on Object catch (e) {
        await _safeClose(handle);
        _report('net.read_body failed: $e');
        return;
      }
      if (read.data.isNotEmpty) {
        buffer.write(utf8.decode(read.data, allowMalformed: true));
        _drainSse(buffer);
      }
      if (read.eof) break;
      if (read.data.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }
    // Flush a final event that was not terminated by a blank line.
    _dispatchSseEvent();
    await _safeClose(handle);
  }

  final _sseEventName = <String?>[null];
  final _sseEventData = <String?>[null];

  void _drainSse(StringBuffer buffer) {
    final lines = buffer.toString().split('\n');
    // Keep the last (possibly partial) line buffered until more data arrives.
    final lastComplete = lines.length - 1;
    for (var i = 0; i < lastComplete; i++) {
      _processSseLine(lines[i].replaceAll('\r', ''));
    }
    buffer
      ..clear()
      ..write(lines.last);
  }

  void _processSseLine(String line) {
    if (line.isEmpty) {
      _dispatchSseEvent();
      return;
    }
    if (line.startsWith(':')) return;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        _sseEventName[0] = value;
      case 'data':
        final existing = _sseEventData[0];
        _sseEventData[0] = existing == null ? value : '$existing\n$value';
      case 'id' || 'retry':
        break;
    }
  }

  void _dispatchSseEvent() {
    final name = _sseEventName[0];
    final data = _sseEventData[0];
    _sseEventName[0] = null;
    _sseEventData[0] = null;
    if (name != null && name != 'message') return;
    if (data == null || data.trim().isEmpty) return;
    _dispatchJson(data);
  }

  Future<String> _readAll(NetHandle handle) async {
    final buffer = StringBuffer();
    while (true) {
      final NetRead read;
      try {
        read = await _host.netReadBody(handle, maxBytes: _maxBodyBytes);
      } on Object {
        break;
      }
      if (read.data.isNotEmpty) {
        buffer.write(utf8.decode(read.data, allowMalformed: true));
      }
      if (read.eof) break;
      if (read.data.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }
    return buffer.toString();
  }

  Future<void> _safeClose(NetHandle handle) async {
    try {
      await _host.netClose(handle);
    } on Object {
      // Closing is best-effort.
    }
  }

  void _report(String message) => onerror?.call(StateError(message));

  void _reportError(Error error) {
    try {
      onerror?.call(error);
    } on Object {
      // An error in the error handler must not mask the original failure.
    }
  }

  static void _validateAddress(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw ArgumentError.value(
        uri.toString(),
        'url',
        'must be an absolute http or https URL',
      );
    }
    if (uri.hasScheme == false || uri.host.isEmpty) {
      throw ArgumentError.value(uri.toString(), 'url', 'must have a host');
    }
    if (uri.userInfo.isNotEmpty || uri.hasFragment) {
      throw ArgumentError.value(
        uri.toString(),
        'url',
        'must not contain user info or a fragment',
      );
    }
    // Section 28.3: HTTPS is required for a non-loopback host; loopback may use
    // plain HTTP. The host repeats this check and is authoritative.
    if (uri.scheme == 'http' && !_isLoopbackHost(uri.host)) {
      throw ArgumentError.value(
        uri.toString(),
        'url',
        'HTTPS is required for a non-loopback host (docs/spec/'
            'integrations-lsp-mcp.md §28.3)',
      );
    }
  }

  /// Mirrors `mcp_dart`'s loopback semantics: `localhost`, `*.localhost`,
  /// `::1`, and `127.0.0.0/8`.
  static bool _isLoopbackHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' || lower.endsWith('.localhost')) return true;
    if (lower == '::1' || lower == '0:0:0:0:0:0:0:1') return true;
    final match = RegExp(r'^127\.(\d+)\.(\d+)\.(\d+)$').firstMatch(lower);
    if (match == null) return false;
    for (var i = 1; i <= 3; i++) {
      final value = int.tryParse(match.group(i)!);
      if (value == null || value < 0 || value > 255) return false;
    }
    return true;
  }
}

/// The default maximum number of bytes read from one HTTP response body.
const int defaultMaxBodyBytes = 10 * 1024 * 1024;
