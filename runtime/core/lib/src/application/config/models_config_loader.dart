// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loads and validates the `models` configuration block
/// (docs/spec/providers.md, section 12.3).
///
/// The loader is file-free: it takes the merged `models` block (a plain
/// `Map<String, Object?>`, keyed by model id) and returns one [ModelConfig] per
/// entry. It runs the section 14.3 pipeline: substitute `${env:NAME}` before
/// validation, validate the shape against the schemantic schema (which rejects
/// an unknown key through `additionalProperties: false`), then apply the
/// semantic checks — a non-empty `provider`, `base_url`, and `model`, a
/// non-negative `timeout_seconds` and `retry.attempts`, and
/// `capabilities.native_tools` in `auto` / `true` / `false`. A malformed block
/// raises [ConfigurationException] and never repeats a substituted secret.
library;

import '../../config/models_schema.dart';
import '../../domain/model_config.dart';
import 'configuration_exception.dart';
import 'profile_loader.dart' show substituteEnvRefs;

/// The `capabilities.native_tools` tokens and the override each selects;
/// `auto` (`null`) lets the probe decide.
const Map<String, bool?> _nativeToolsValues = {
  'auto': null,
  'true': true,
  'false': false,
};

/// Loads [ModelConfig] entries from the `models` block (section 12.3).
final class ModelsConfigLoader {
  /// The variables `${env:NAME}` resolves to.
  final Map<String, String> env;

  /// Creates the loader over [env], the variables `${env:NAME}` resolves to.
  const new({this.env = const {}});

  /// Parses [modelsBlock] into one [ModelConfig] per configured model.
  ///
  /// An absent or empty block yields an empty map: the daemon then has no
  /// provider options, and the composition root fails closed if a profile names
  /// a model that is not configured.
  ///
  /// Throws [ConfigurationException] when the block fails schema validation, a
  /// `${env:NAME}` reference names an unset variable, or a semantic check
  /// fails.
  Future<Map<String, ModelConfig>> load(
    Map<String, Object?> modelsBlock,
  ) async {
    final Map<String, Object?> json = _deepPlain(modelsBlock);
    final Object? substituted = substituteEnvRefs(
      json,
      env,
      source: 'the models block',
    );
    if (substituted is! Map<String, Object?>) {
      throw const ConfigurationException('the models block must be a mapping');
    }

    final errors = await ModelsConfig.$schema.validate({'models': substituted});
    if (errors.isNotEmpty) {
      throw ConfigurationException(
        'invalid models block: '
        '${errors.map((error) => error.toErrorString()).join('; ')}',
      );
    }

    final ModelsConfig config = ModelsConfig.fromJson({'models': substituted});
    return {
      for (final MapEntry(key: id, value: entry) in config.models.entries)
        id: _map(id, entry),
    };
  }

  ModelConfig _map(String id, ModelEntryConfig entry) {
    if (id.trim().isEmpty) {
      throw const ConfigurationException('a model id must not be empty');
    }
    final provider = entry.provider.trim();
    if (provider.isEmpty) {
      throw ConfigurationException('model "$id" has an empty "provider"');
    }
    final baseUrl = entry.baseUrl.trim();
    if (baseUrl.isEmpty) {
      throw ConfigurationException('model "$id" has an empty "base_url"');
    }
    final Uri baseUri;
    try {
      baseUri = Uri.parse(baseUrl);
    } on FormatException {
      // Mirror the provider's normalizeBaseUrl: a malformed URL must fail here
      // rather than in a probe, and credentials must never reach doctor output
      // or a request (N5).
      throw ConfigurationException('model "$id" has an invalid "base_url"');
    }
    if (baseUri.userInfo.isNotEmpty) {
      throw ConfigurationException(
        'model "$id" has credentials in "base_url"; '
        'use the "api_key" option instead',
      );
    }
    final model = entry.model.trim();
    if (model.isEmpty) {
      throw ConfigurationException('model "$id" has an empty "model"');
    }

    final timeoutSeconds = entry.timeoutSeconds;
    if (timeoutSeconds != null && timeoutSeconds < 0) {
      throw ConfigurationException(
        'model "$id" has a negative "timeout_seconds"',
      );
    }
    final attempts = entry.retry?.attempts;
    if (attempts != null && attempts < 0) {
      throw ConfigurationException(
        'model "$id" has a negative "retry.attempts"',
      );
    }

    final nativeTools = entry.capabilities?.nativeTools;
    if (nativeTools != null && !_nativeToolsValues.containsKey(nativeTools)) {
      final expected = _nativeToolsValues.keys
          .map((token) => "'$token'")
          .join(', ');
      throw ConfigurationException(
        'model "$id" sets capabilities.native_tools to "$nativeTools"; '
        'expected $expected',
      );
    }
    final nativeToolsOverride = _nativeToolsValues[nativeTools];

    final apiKey = entry.apiKey?.trim();

    return ModelConfig(
      id: id,
      provider: provider,
      baseUrl: baseUrl,
      model: model,
      apiKey: (apiKey == null || apiKey.isEmpty) ? null : apiKey,
      timeout: timeoutSeconds == null
          ? const Duration(seconds: 300)
          : Duration(seconds: timeoutSeconds),
      retryAttempts: attempts ?? 2,
      nativeToolsOverride: nativeToolsOverride,
      parallelToolCalls: entry.capabilities?.parallelToolCalls ?? false,
    );
  }

  Map<String, Object?> _deepPlain(Map<Object?, Object?> document) => {
    for (final MapEntry(:key, :value) in document.entries)
      key.toString(): _deepValue(value),
  };

  Object? _deepValue(Object? value) {
    if (value is Map) {
      return _deepPlain(value);
    }
    if (value is List) {
      return [for (final Object? item in value) _deepValue(item)];
    }
    return value;
  }
}
