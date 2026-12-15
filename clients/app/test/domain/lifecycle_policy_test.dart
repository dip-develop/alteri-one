// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/domain/lifecycle_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('decideLifecycleAction', () {
    const cases =
        <({bool isMobile, AppLifecyclePhase phase, LifecycleAction expected})>[
          (
            isMobile: true,
            phase: AppLifecyclePhase.resumed,
            expected: LifecycleAction.resume,
          ),
          (
            isMobile: true,
            phase: AppLifecyclePhase.inactive,
            expected: LifecycleAction.none,
          ),
          (
            isMobile: true,
            phase: AppLifecyclePhase.paused,
            expected: LifecycleAction.suspend,
          ),
          (
            isMobile: true,
            phase: AppLifecyclePhase.hidden,
            expected: LifecycleAction.suspend,
          ),
          (
            isMobile: true,
            phase: AppLifecyclePhase.detached,
            expected: LifecycleAction.suspend,
          ),
          (
            isMobile: false,
            phase: AppLifecyclePhase.resumed,
            expected: LifecycleAction.none,
          ),
          (
            isMobile: false,
            phase: AppLifecyclePhase.inactive,
            expected: LifecycleAction.none,
          ),
          (
            isMobile: false,
            phase: AppLifecyclePhase.paused,
            expected: LifecycleAction.none,
          ),
          (
            isMobile: false,
            phase: AppLifecyclePhase.hidden,
            expected: LifecycleAction.none,
          ),
          (
            isMobile: false,
            phase: AppLifecyclePhase.detached,
            expected: LifecycleAction.none,
          ),
        ];

    for (final case_ in cases) {
      test('${case_.isMobile ? 'mobile' : 'desktop'} ${case_.phase.name} '
          '-> ${case_.expected.name}', () {
        expect(
          decideLifecycleAction(isMobile: case_.isMobile, phase: case_.phase),
          case_.expected,
        );
      });
    }
  });
}
