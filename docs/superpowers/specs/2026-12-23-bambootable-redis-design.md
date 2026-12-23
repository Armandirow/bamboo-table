# BambooTable: Redis, read only

Date: 2026-12-23. Status: awaiting approval.
Items marked **(Claude's call)** were not discussed.

## Intent

See what is going on in Redis without typing Redis commands: cache keys, and the state of Bull queues. The user finds Redis hard to use and rarely queries it today for that reason.

## Goals

- Every queue visible with its counts, failed jobs standing out.
- A job readable in one click: data, error, stack trace, attempts, timings.
- Cache keys browsable by name, with their value and time to live.
- Easy for someone who does not know Redis commands.

## Non-goals

- Changing anything: no retry, remove, promote, pause, delete, expire or edit.
- A command console. It was in the first design; it is left for later.
- Redis Cluster and Sentinel. **(Claude's call)**
- Queues other than Bull and BullMQ.

## Anti-goals

- Slowing or blocking a production server: `KEYS` is never sent, and nothing is read without a limit.
- Any command that writes. The core sends only a fixed list of read commands.

## Approaches

| Approach | Gain | Cost |
|---|---|---|
| A. Command console and raw key tree, as first planned | Small, works for any data | Needs Redis knowledge; queues stay scattered across keys |
| **B. Screens for queues and keys, typed calls in the Rust core** | Shows what is going on directly | Has to follow Bull's key layout |
| C. Embed an existing Bull dashboard (bull-board) | Little to build | Needs a Node server, foreign look, no cache keys |

**Chosen: B.** The user asked for something easy to read and looking only.

## Screens

```
┌ db 0 ▾ ────────┬ emails   waiting 12 · active 2 · delayed 4 · completed 90 · failed 3 ┐
│ Queues | Keys  │ #481  send-welcome   2 min ago   3 attempts                          │
│ emails      3● │       SMTP connection refused                                        │
│ invoices       │ #479  send-invoice   1 h ago     3 attempts                          │
│ thumbnails     ├──────────────────────────────────────────────────────────────────────┤
│                │ #481: data (JSON) · options · error · stack trace · timings          │
└────────────────┴──────────────────────────────────────────────────────────────────────┘
```

**Queues** (opens first)
- Left: queues by name, with a red count of failed jobs.
- Top: one button per state with its count: waiting, active, delayed, completed, failed; also paused, prioritized and waiting on children when not empty. Failed is selected first when it is not empty.
- List: jobs of that state, 50 per page, newest first for completed and failed, next to run first for waiting and delayed. Each row: id, name, when, attempts, and the error's first line for failed jobs.
- Detail: data, options, progress, return value, failure reason, stack trace, created, started and finished times, duration, and for delayed jobs when they will run.
- A job that disappears while being read (Bull can remove finished jobs) says so.

**Keys**
- Left: folders split on `:`, with a filter box. Opening or filtering scans the server in steps; past 10 000 keys it stops and offers to continue. **(Claude's call)**
- Right: type, time to live, size, value. String (formatted when it is JSON), hash, list, set, sorted set and stream are shown; other types show their name only.
- Long values are cut, and say so: 200 items, 1 MB of text. **(Claude's call)**
- Bytes that are not text are shown as such.

**Both**
- ⌘R refreshes. A switch refreshes queue counts every 5 seconds; off by default. **(Claude's call)**
- Copy a value or a whole job as JSON, to paste into a chat or an AI prompt. **(Claude's call)**
- Times are shown in the Mac's time zone, as "2 min ago" with the exact time on hover. **(Claude's call)**

## Connections

- Host, port, user, password, TLS, database number (0 by default).
- SSH tunnel, as for MariaDB. **(Claude's call: the first design assumed Redis is reached directly)**
- Queue prefix, `bull` by default. **(Claude's call)**
- "Test connection" logs in.

## Queue layout

Queues are found by scanning for `<prefix>:<name>:id` and `<prefix>:<name>:meta`. Bull and BullMQ are both read; which one a queue uses is not asked. Tests create their queues with the real Bull and BullMQ libraries in a container, so the app is checked against what they write, not against our reading of their documentation.

## Errors

A lost connection or tunnel shows in the tab with a reconnect button, as for MariaDB. A command refused by the server's access rules shows the server's message; the rest of the screen keeps working.

## Testing

Rust core against a real Redis in a `bambootable-test-*` container, including a check that only the listed read commands are sent. Swift tests for the folder tree, job and value presentation, and tab state.

## Left to the builder

Module layout, library versions, scan step size, visual details following the bamboo identity.
