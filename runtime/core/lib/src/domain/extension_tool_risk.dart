// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

/// The risk every tool of a loaded extension declares until the manifest
/// carries a per-tool risk (docs/spec/extensions.md, section 11.5;
/// docs/plan/M5.md Step 2).
const Risk loadedExtensionToolRisk = Risk.external;

/// The canonical declared risks of every tool [manifest] provides, keyed
/// `{extId}.{name}` (docs/spec/prompts-config.md, section 14.3).
Map<String, Risk> declaredToolRisks(ExtensionManifest manifest) => {
  for (final name in manifest.provides.tools)
    '${manifest.id}.$name': loadedExtensionToolRisk,
};
