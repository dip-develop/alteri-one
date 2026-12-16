# 0058. Web client, memory panes, and silent-stream status deferred to M11

- Status: Accepted
- Date: 2026-12-16

## Context

M10 was planned as desktop, then web, then mobile. The web client needs the
daemon to serve the build from the same origin and to issue the token as an
`HttpOnly`, `SameSite=Strict` cookie so browser JavaScript never holds the
owner token; the daemon does not do either today, and doing it touches the
token transport rather than the client. The memory panes need a memory API
that does not exist. The shell also cannot observe a silently stalled stream:
`alteri_one_client` owns the SSE stream and reconnects internally, so the
client only ever learns that a subscription it opened has ended.

## Decision

The web client, the `MemoryCubit` and memory API, and an automatic status for a
silently stalled stream are deferred to M11 by owner decision. M10 ships the
desktop shell (Linux, macOS, Windows) and the mobile lifecycle handling from
ADR-0057. The deferrals are recorded in `docs/plan/M10.md` and the tracking
issue, and the web sentence in section 20 stays true as a statement of the
target state.

## Alternatives

- **Serve the web build same-origin in M10.** Rejected: it is a change to the
  daemon's token transport (cookie issuance) and its static serving, outside
  the client milestone's scope and with no owner approval for the token
  mechanism.
- **Ship a memory pane that calls nothing.** Rejected: a placeholder screen
  that claims a feature does not exist.
- **A client-side health poll to detect a stalled stream.** Rejected for M10:
  a poll that runs while the stream reports `connected` races the client's
  internal reconnect; it belongs with the M11 deferral where the reconnect
  policy of `alteri_one_client` can be revisited.

## Consequences

- `docs/spec/roadmap.md` section 24.2 records web and mobile as deferred to
  M11; mobile lifecycle code nevertheless landed in M10 (ADR-0057), so the
  roadmap line is refined to say so.
- The browser client and the memory API start M11; the token cookie mechanism
  is a new ADR then.
- The shell reports `reconnecting` only when a subscription it opened ends;
  a silent stall is not surfaced until M11.
