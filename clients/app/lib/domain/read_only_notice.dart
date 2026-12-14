// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The notice a pane shows instead of an error dialog when a REST call needs a
/// scope the client's token does not carry.
const String readOnlyNotice = 'read-only: this token lacks the required scope';

/// The notice the triggers pane shows when the token lacks the `admin` scope
/// `PATCH /v1/triggers/{id}` needs.
const String triggerAdminReadOnlyNotice =
    'read-only: enabling triggers needs admin';

/// The notice the approvals pane shows when the token lacks the `approve`
/// scope `POST /v1/approvals/{id}` needs.
const String approvalApproveReadOnlyNotice =
    'read-only: deciding approvals needs approve';
