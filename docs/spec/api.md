# 16. HTTP API and SSE

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 16.1 Server

- The public API is built on `shelf` directly. The `/v1` contract does not depend on how Genkit exposes endpoints.
- The listening address is determined by the mode (section 18.6). In local mode it is `127.0.0.1`. Remote mode is post-MVP ([ADR-0041](../adr/0041-remote-mode-post-mvp.md)).
- The web client is served by the daemon from the same origin, so CORS is not needed.
- The `Host` header is checked against an allowlist. Without this check, DNS rebinding is possible.
- Request body limits: 32 KB for run input, 256 KB for everything else. A body over the limit is `413`.

## 16.2 Authentication

- On first start the daemon creates the token file `~/.config/alterione/token` with mode `0600`. The CLI reads it automatically.
- `POST /v1/pair` exchanges a one-time code for a device token. A code is valid for 2 minutes and is single-use. The `alterione pair` command is post-MVP; the route is reachable by a client that has no token yet.
- Scopes: `read`, `read.io`, `run`, `approve`, `admin`. `read.io` gives access to tool inputs and outputs, which may contain personal data. Loading extensions and changing configuration require `admin`.
- A request with a missing or invalid token is `401`; a valid token without the required scope is `403`.
- The web client receives its token in an `HttpOnly` cookie with `SameSite=Strict`.

## 16.3 Resources

```text
GET    /v1/info                       protocol version, sdk, capabilities
GET    /v1/health
GET    /v1/doctor                     health report, scope read

POST   /v1/runs                       {profile, input, session_id, mode} → {run_id}
GET    /v1/runs?state=&limit=
GET    /v1/runs/{id}                  run state, steps (successful model calls), changed_files
POST   /v1/runs/{id}:cancel
POST   /v1/runs/{id}:pause
POST   /v1/runs/{id}:resume
GET    /v1/runs/{id}/checkpoints
POST   /v1/runs/{id}/checkpoints/{cid}:restore   scope run, requires confirmation
GET    /v1/runs/{id}/transcript                  scope read.io

GET    /v1/approvals                  lists pending approvals; the ?pending= filter is ignored
POST   /v1/approvals/{id}             {approved}; the first answer wins, later ones get 409

GET    /v1/extensions
POST   /v1/extensions/{id}:load       scope admin
POST   /v1/extensions/{id}:unload     scope admin

GET    /v1/triggers
PATCH  /v1/triggers/{id}              enable / disable, scope admin
POST   /v1/triggers/{id}/webhook      HMAC-signed (X-AlteriOne-Signature), starts a run

POST   /v1/pair                       code → device token
GET    /v1/events?since=              SSE
```

- `POST /v1/runs` accepts `profile`, `input`, an optional `session_id`, and an optional `mode` (`chat`, `task`, or `resident`; default `task`). It returns `200` with `{"run_id": "<id>"}`.
- `GET /v1/runs/{id}` returns the run state, `steps` (the number of successful model calls), and `changed_files` (the files the run changed). It does not return journal steps.
- A lifecycle action that conflicts with the run's state, a second approval decision, and a disabled webhook trigger are `409`.
- `POST /v1/triggers/{id}/webhook` verifies the `X-AlteriOne-Signature` HMAC-SHA256 over the raw body. It returns `202` when a run starts, `401` for a missing or invalid signature, `404` for an unknown trigger, `409` when the trigger is disabled, and `429` when the per-trigger rate limit drops the event.
- A run-mutating request while the daemon is shutting down is `503` (`shutting_down`).
- Budget exhaustion is a run state, not an HTTP status: an exhausted run moves to `budgetExceeded` and is reported through `GET /v1/runs/{id}`. It is never a `429`.
- `GET /v1/triggers` (scope `read`) and `PATCH /v1/triggers/{id}` (scope `admin`) expose the loaded triggers. A run blocked in `waitingApproval` is decided by `POST /v1/approvals/{id}`; the decision reaches the live approval channel and the run resumes.
- The API is the daemon's default interactive approval transport ([ADR-0045](../adr/0045-api-approval-transport.md)): an `ask` rule waits for `POST /v1/approvals/{id}` instead of denying. With no connected client the ask waits the full per-mode window and then refuses, journalled as `timeout`; it never hangs and is never silently denied.
- `GET /v1/approvals` (scope `read`) carries an additive `input` field on each pending approval: the tool input object, or `null` when the caller's token lacks `read.io` (section 16.2). Deciding needs scope `approve`. The input is not journalled, is not carried by the `approval.requested` SSE event (section 16.4), and is not included in an extension's state observation.
- `POST /v1/extensions/{id}:load` returns `200` with the intended state; the action is applied to the registry asynchronously. It rejects an id that is `loaded`, `draining`, or `crashed` (400 `invalid_request`) and an id with no module at `<data>/extensions/<id>.aot` (503 `extension_unavailable`). A `stopped` id can be loaded again: unloading leaves the last lifecycle in the registry for diagnostics, so the load is a fresh spawn rather than a duplicate ([section 11.3](extensions.md)). A load rejected by risk admission ([section 11.3](extensions.md)) settles as `crashed` in `GET /v1/extensions` and serves no tools.
- Tool input and output are available over the API through `GET /v1/runs/{id}/transcript` (scope `read.io`), which returns `entries[].tool_calls[].input` and `entries[].tool_results[].value`.
- `GET /v1/doctor` runs the `configuration`, `extension_trust`, `extension_signatures`, `providers`, `llama_tools`, and `distribution` checks. `extension_trust` is `ok` with the active `key_id`s and revoked count of `<config>/trust.yaml`, `warn` when the file is absent or has no active key (loaded extensions are rejected), and `fail` only when the file is present but invalid. `extension_signatures` reports a module the startup scan rejected with its id and reason as `warn`; only a loaded module that fails re-verification is `fail`.
- Post-MVP and not implemented: `GET /v1/memory?q=`, `POST /v1/memory`, `PATCH /v1/memory/{id}`, `DELETE /v1/memory/{id}`, and the per-invocation `GET /v1/runs/{id}/invocations/{seq}/io`.

## 16.4 SSE

- An event that changes state is written to the journal first, receives a `seq`, and is then published to the bus. Everything a client has seen is on disk.
- The SSE header is `id: {seq}`. On reconnect the client sends `Last-Event-ID` or `since`.
- Order inside `subscribeFrom`: subscribe to live events, replay from the journal, deduplicate by `seq`. Any other order loses events between the replay and the subscription.
- `run.delta` is ephemeral: it is not written to the journal and not replayed.
- A `: ping` comment is sent every 15 seconds so that proxies keep the connection open.
- A client loads a state snapshot through REST, then subscribes from the last `seq`.
- The stream forwards the `runs` and `approvals` topics. Forwarding `extensions` and `triggers` is post-MVP.

## 16.5 Versioning

The prefix is `/v1`. New fields are only added. A client reads `/v1/info` on connect and checks the major protocol version. A client skips an unknown event type (`UnknownEvent`).
