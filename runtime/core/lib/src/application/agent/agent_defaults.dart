// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:developer' as developer;
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_prompts/alteri_one_prompts.dart';

import '../../domain/context.dart';
import '../../domain/messages.dart';
import '../../domain/profile.dart';
import '../../domain/run.dart';
import '../../domain/skill.dart';
import '../skill_registry.dart';
import 'approval_service.dart';
import 'context_builder.dart';
import 'tool_set.dart';
import 'untrusted_wrap.dart';

/// Fail-closed placeholders for the agent-loop collaborators
/// (docs/spec/domain.md, section 9).
///
/// They keep the composition root resolvable before the matching features
/// land: prompt rendering (section 13) and extensions (M5). The interactive
/// approval channel exists (`ChannelApprovalService`, `StdinApprovalChannel`),
/// so the approval default below is what stays when no channel is registered.
/// Each one refuses or narrows rather than guessing, in line with the
/// fail-closed defaults of the rest of the core. The `AgentConfig` default is
/// `FailClosedAgentConfig` (`profile_agent_config.dart`), which keeps every
/// tool at its declared risk.

/// A diagnostics sink for a prompt file the core could not use.
typedef PromptWarning = void Function(String message);

/// The default [PromptWarning]: reports through `dart:developer`.
void logPromptWarning(String message) =>
    developer.log(message, name: 'alteri_one_core.prompts');

/// An [ApprovalService] that refuses every request.
///
/// The deliberate fail-closed default of the composition root: when
/// `registerProfile` is given no `ApprovalChannel`, no one can be asked and an
/// `ask` decision always ends as `not_approved` (docs/spec/domain.md,
/// section 8.8). Registering a channel replaces this service, so the default
/// never silently swallows a request that a human could have answered.
final class DenyAllApprovals implements ApprovalService {
  /// Creates the defaults.
  const new();

  @override
  Future<bool> ask(Run run, ToolSpec tool, Map<String, Object?> input) =>
      Future.value(false);
}

/// The starting [ContextBuilder] for a run.
///
/// When the installed profile names a `.prompt` file that exists under
/// [promptDirectory], the builder renders it through `alteri_one_prompts`
/// (docs/spec/prompts-config.md, section 13) and returns the rendered
/// messages. The trusted inputs are [inputs] plus `profile_id`, `model` and
/// `mode`; every context fragment is passed under
/// [untrustedVariableName], and an untrusted one is wrapped by the core with
/// the run's [UntrustedBoundary] before rendering.
///
/// The run prompt is external content: it is exposed only as
/// `untrusted_prompt`, wrapped exactly once by [wrapUntrusted]. A template must
/// never place it as a trusted variable, because a webhook trigger puts the
/// request body in `Run.prompt`. Rendering a prompt file therefore requires a
/// boundary; without one the builder falls back.
///
/// Without a profile, a prompt directory, or a usable prompt file, it keeps
/// the original behaviour: the owner prompt is the conversation, preceded by
/// the approved-skills listing when a [SkillRegistry] is given
/// (docs/spec/domain.md, section 8.9). A missing, unparsable, or
/// schema-invalid file, or one that cannot be rendered, is reported through
/// [onWarning] and never fails the run.
///
/// Only the `name` and `description` of each approved skill enter the
/// fallback prompt; the body is loaded on demand by the `skill.load` tool. An
/// unapproved skill is not in the registry and so never appears here.
final class PromptContextBuilder implements ContextBuilder {
  /// Creates the builder.
  ///
  /// [profileReader] returns the installed profile, or `null` before one is
  /// registered. [promptDirectory] is the configuration `prompts/` directory
  /// (section 14.1); both must be set for the prompt file path to be used.
  ///
  /// [inputs] are additional trusted values a template may reference; they
  /// keep their plain names. [onWarning] receives one message when a prompt
  /// file is skipped; the default reports through `dart:developer`.
  const new({
    this.skills,
    this.profileReader,
    this.promptDirectory,
    this.inputs = const {},
    this.onWarning = logPromptWarning,
  });

  /// The approved skills to list, or `null` to start from the prompt alone.
  final SkillRegistry? skills;

  /// Returns the installed profile, or `null` before `registerProfile`.
  final Profile? Function()? profileReader;

  /// The directory holding the profile `.prompt` files, or `null` when the
  /// composition root did not install one.
  final String? promptDirectory;

  /// Additional trusted inputs of the template, under their plain names.
  final Map<String, Object?> inputs;

  /// Receives the diagnostic warning of a prompt file the builder skipped.
  final PromptWarning onWarning;

  /// A profile prompt id is a file name, not a path: no separators, no `..`.
  static final RegExp _promptId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

  @override
  Future<List<Message>> build(
    Run run, {
    UntrustedBoundary? boundary,
    List<ContextFragment> fragments = const [],
  }) async {
    try {
      final Profile? profile = profileReader?.call();
      final String? directory = promptDirectory;
      if (profile == null || directory == null) return _fallback(run);
      final List<Message>? rendered = await _render(
        profile,
        directory,
        run,
        boundary,
        fragments,
      );
      return rendered ?? _fallback(run);
    } on Exception catch (error) {
      onWarning(
        'the prompt file for profile "${run.profile}" was not used: $error',
      );
      return _fallback(run);
    }
  }

  /// Renders the profile prompt file, or returns `null` when it is absent,
  /// unparsable, schema-invalid, or names a role the opening context cannot
  /// carry.
  Future<List<Message>?> _render(
    Profile profile,
    String directory,
    Run run,
    UntrustedBoundary? boundary,
    List<ContextFragment> fragments,
  ) async {
    final String id = profile.prompt;
    if (!_promptId.hasMatch(id)) {
      onWarning(
        'prompt "$id" for profile "${profile.id}" is not a file name; using '
        'the built-in context instead',
      );
      return null;
    }
    final File file = File('$directory${Platform.pathSeparator}$id.prompt');
    if (!await file.exists()) {
      onWarning(
        'prompt file "${file.path}" for profile "${profile.id}" does not '
        'exist; using the built-in context instead',
      );
      return null;
    }

    final Map<String, Object?>? input = _input(
      profile,
      run,
      fragments,
      boundary,
    );
    if (input == null) return null;

    final PromptFile parsed = PromptFile.parse(await file.readAsString());
    final List<RenderedMessage> rendered = await const PromptRenderer().render(
      parsed,
      input,
    );
    final messages = <Message>[];
    for (final message in rendered) {
      final Message? mapped = _message(message);
      if (mapped == null) {
        onWarning(
          'prompt "${file.path}" rendered role "${message.role}", which an '
          'opening conversation cannot carry; using the built-in context '
          'instead',
        );
        return null;
      }
      messages.add(mapped);
    }
    if (messages.isEmpty) {
      onWarning(
        'prompt "${file.path}" rendered no messages; using the built-in '
        'context instead',
      );
      return null;
    }
    return messages;
  }

  /// Builds the template input from the trusted values, the run prompt and
  /// the run's fragments, or `null` when it cannot be rendered safely.
  Map<String, Object?>? _input(
    Profile profile,
    Run run,
    List<ContextFragment> fragments,
    UntrustedBoundary? boundary,
  ) {
    for (final key in inputs.keys) {
      // The prefix marks values the renderer must place raw; a trusted input
      // under it would bypass the core boundary.
      if (key.startsWith('untrusted_')) {
        onWarning(
          'trusted input "$key" uses the untrusted_ prefix; using the '
          'built-in context instead',
        );
        return null;
      }
    }

    final UntrustedBoundary? runBoundary = boundary;
    if (runBoundary == null) {
      onWarning(
        'the run prompt has no boundary; using the built-in context instead',
      );
      return null;
    }

    final input = <String, Object?>{
      ...inputs,
      'profile_id': profile.id,
      'model': profile.model,
      'mode': run.mode.name,
      // A webhook makes the request body the run prompt, so it is external
      // content and only ever enters the template wrapped (ADR-0017).
      'untrusted_prompt': wrapUntrusted(runBoundary, run.prompt),
    };
    final names = <String>{'untrusted_prompt'};
    for (final fragment in fragments) {
      final String name = untrustedVariableName(fragment.source);
      if (!names.add(name)) {
        onWarning(
          'two context fragments map to the template variable "$name"; using '
          'the built-in context instead',
        );
        return null;
      }
      if (!fragment.untrusted) {
        input[name] = fragment.text;
        continue;
      }
      input[name] = wrapUntrusted(runBoundary, fragment.text);
    }
    return input;
  }

  static Message? _message(RenderedMessage message) => switch (message.role) {
    'system' => Message.system(message.text),
    'user' => Message.user(message.text),
    'model' || 'assistant' => Message.assistant(message.text),
    _ => null,
  };

  List<Message> _fallback(Run run) {
    final messages = <Message>[];
    final SkillRegistry? registry = skills;
    if (registry != null) {
      final String? listing = _skillsListing(registry.approved);
      if (listing != null) messages.add(Message.system(listing));
    }
    messages.add(Message.user(run.prompt));
    return messages;
  }

  /// The system-prompt listing of [skills], or `null` when there are none.
  ///
  /// Each line is `- {name}: {description}`; the body is never included.
  static String? _skillsListing(List<Skill> skills) {
    if (skills.isEmpty) return null;
    final buffer = StringBuffer('Available skills:');
    for (final skill in skills) {
      buffer.write('\n- ${skill.name}: ${skill.description}');
    }
    return buffer.toString();
  }
}

/// A [ToolRegistry] without tools.
///
/// Extensions land in M5; an empty snapshot makes every tool call fail as
/// `tool_unavailable` instead of running something unconfigured.
final class EmptyToolRegistry implements ToolRegistry {
  /// Creates the defaults.
  const new();

  @override
  ToolSet snapshot(String profile) => ToolSet(const []);
}
