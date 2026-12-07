// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

/// The demo write tool's canonical name.
const String demoWriteToolName = 'save';

/// The name the scripted model calls; it matches the seeded profile's `tools`.
const String demoWriteToolLlmName = 'devd__save';

/// The path the demo tool reports as saved.
const String demoWriteToolPath = 'notes/demo.txt';

/// The input the `approval` scenario asks the tool to run with.
const Map<String, Object?> demoWriteToolInput = {
  'path': demoWriteToolPath,
  'content': 'hello from devd',
};

/// A specification for the demo write tool: risk `write`, so the seeded
/// profile's `write: ask` rule sends the call through `PolicyGate` to the
/// approval transport.
ToolSpec demoWriteToolSpec() => ToolSpec.defaults(
  name: demoWriteToolName,
  llmName: demoWriteToolLlmName,
  description: 'Save a note (write risk; exercises the approval flow).',
  risk: Risk.write,
  untrustedOutput: false,
  inputSchema: const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
      'content': {'type': 'string'},
    },
    'required': ['path', 'content'],
  },
);

/// The demo tool the scripted model calls.
///
/// It performs no I/O: the harness exercises the policy and approval path, not
/// the owner's files. [calls] lets a test assert the tool ran exactly once.
final class DemoWriteTool implements ToolPort {
  new(this.spec);

  @override
  final ToolSpec spec;

  /// Number of invocations so far.
  int calls = 0;

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    calls++;
    return <String, Object?>{
      'saved': input['path'] ?? demoWriteToolPath,
      'calls': calls,
    };
  }
}

/// A registry that serves the demo tools for every profile.
final class DemoToolRegistry implements ToolRegistry {
  new({List<ToolPort>? tools})
    : tools = List.unmodifiable(
        tools ?? <ToolPort>[DemoWriteTool(demoWriteToolSpec())],
      );

  /// The tools handed to every run.
  final List<ToolPort> tools;

  @override
  ToolSet snapshot(String profile) => ToolSet(tools);
}
