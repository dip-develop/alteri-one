// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import 'runs_bloc.dart';

/// The start form: a profile chooser, an input field, and the Run button.
///
/// The button is disabled while the input is empty or a start is in flight.
final class RunForm extends StatefulWidget {
  /// Creates the start form.
  const new({super.key});

  @override
  State<RunForm> createState() => _RunFormState();
}

final class _RunFormState extends State<RunForm> {
  static const List<String> _profiles = <String>['assistant'];

  final TextEditingController _input = TextEditingController();
  String _profile = _profiles.first;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    final String input = _input.text.trim();
    if (input.isEmpty) return;
    context.read<RunsBloc>().add(
      RunsStartRequested(profile: _profile, input: input),
    );
    _input.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<RunsBloc, RunsState>(
      builder: (context, state) {
        final bool canRun = _input.text.trim().isNotEmpty && !state.starting;
        return Row(
          children: <Widget>[
            DropdownButton<String>(
              value: _profile,
              onChanged: (String? value) {
                if (value != null) {
                  setState(() {
                    _profile = value;
                  });
                }
              },
              items: <DropdownMenuItem<String>>[
                for (final String profile in _profiles)
                  DropdownMenuItem<String>(
                    value: profile,
                    child: Text(profile),
                  ),
              ],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _input,
                decoration: const InputDecoration(hintText: 'Input'),
                onChanged: (String value) {
                  setState(() {});
                },
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: canRun ? _submit : null,
              child: Text(state.starting ? 'Starting...' : 'Run'),
            ),
          ],
        );
      },
    );
  }
}
