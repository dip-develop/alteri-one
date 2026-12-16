# 0057. Mobile lifecycle suspends the SSE subscription only

- Status: Accepted
- Date: 2026-12-16

## Context

On iOS and Android a backgrounded app must not keep an SSE connection open;
the operating system suspends the process and a held socket is dropped anyway.
On desktop the app stays alive when it loses focus, and the `inactive`
lifecycle state fires on routine focus loss — suspending there would churn a
full reconnect on every window switch. The client also shares one
`AlteriOneClient` (and its HTTP client) across every repository, so closing the
client on background would break REST calls that are still pending or queued.

## Decision

The client handles lifecycle only on mobile, behind an `AppConfig.isMobile`
seam (`Platform.isAndroid || Platform.isIOS` in the IO config source, default
`false`; web stays `false`). A pure policy maps mobile `paused`, `hidden`,
and `detached` to suspend, mobile `resumed` to resume, and ignores `inactive`
everywhere. Suspending cancels the SSE subscription only — generation-guarded
so a late probe or stream callback cannot undo it — and never closes the shared
client; the status shows `Suspended` and keeps the last info, health, and
events. Resuming reuses `connect()`: probe info, protocol version, and health,
then resubscribe from the last `seq`, so journalled events replay and the
shell's existing connected listener reloads chat and approvals. Approval
deadlines stay server-side with no client timer.

## Alternatives

- **Close the client on background.** Rejected: it is shared, and closing it
  breaks every other repository.
- **Suspend on `inactive` / on desktop focus loss.** Rejected: iOS
  interruptions and desktop focus changes would churn the connection.
- **A separate resume path that reconnects without probing.** Rejected: the
  version check and the health probe must run again after a gap, and one
  reconnect path is simpler to guard.
- **A client-side approval countdown that disables the card.** Rejected: the
  server owns the deadline; a client timer could only disagree with it.

## Consequences

- `ConnectionCubit` gains `suspend()`/`resume()` and a generation counter;
  `ConnectionStatus` gains `suspended`.
- A suspended gap is recovered by replayed journalled events plus the existing
  REST reload; an unjournalled event published during the gap is lost, which
  the spec already accepts.
- The manual device gate (background, foreground, status transitions) is
  documented in `clients/app/README.md` and not yet run: the dev container has
  no device, and CI does not build mobile. Cancelling `readEventStream` closing
  the socket on a real device is the residual risk that gate must confirm.
