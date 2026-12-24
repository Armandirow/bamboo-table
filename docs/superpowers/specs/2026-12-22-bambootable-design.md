# BambooTable: design

Date: 2026-12-22. Status: awaiting approval.
Items marked **(proposed)** were filled in by Claude and not yet discussed.

## Intent

One Mac app to view and query MariaDB, Redis, ClickHouse and Elasticsearch. Today this takes several apps that are slow, ugly, and do not group tabs the way the user wants.

## Goals

- Fast to start, switch tabs and scroll large results.
- Intuitive, good-looking, with its own bamboo identity.
- It is obvious at a glance which group (for example local or production) you are in.
- Edit MariaDB data directly in the grid.

## Non-goals for v1

- Agent chat and AI tab completion (planned for v2).
- PostgreSQL or other databases.
- Data editing screens for Redis, ClickHouse and Elasticsearch.
- Schema design tools, migrations, importing connections from other apps, App Store release. **(proposed)**

## Anti-goals

- Feeling slow, or freezing while a query runs.
- Writing to production by accident.
- Cluttered headers. Connection type and safety details are not shown on group cards.

## Constraints

- macOS native. Code is maintained by AI agents only, so favour small modules, strong types and automated tests.
- macOS 26 or later, Apple silicon, built for direct use and not sandboxed (needed to run `ssh`). **(proposed)**

## Approaches

| Approach | Gain | Cost |
|---|---|---|
| A. SwiftUI and AppKit, Swift database libraries | One language | Weaker MariaDB library support |
| B. SwiftUI only | Quickest | Grid likely to lag, weak cell keyboard control |
| **C. Swift interface, Rust database core** | Mature database libraries, strict compiler | Two languages and a bridge |

**Chosen: C** (user's choice, because maintenance will be AI only). Claude had recommended A.

## Architecture

- **Swift app:** SwiftUI shell. AppKit `NSTableView` for the grid and `NSTextView` for the editor.
- **Rust core:** connections, SSH tunnels, queries, result paging, cancellation, write detection.
- **Bridge:** UniFFI, async calls. Results cross in pages, never as one large value. **(proposed)**
- **Libraries (proposed):** `mysql_async` for MariaDB (it reports each column's source table, needed for editing), `redis` for Redis, `reqwest` over HTTP for ClickHouse and Elasticsearch.

The core has one interface per engine for connect, list objects, run, cancel and classify (read or write). Engines do not depend on each other. Every run carries an access mode, so v2's agent can be limited to reads.

## Layout (decided)

```
┌─ 🎋 BambooTable ── Production / orders ───────────┐
│ ▸ Local        3 │                           │
│ ┏ PRODUCTION ━━┓ │   one tab at a time       │
│ ┃ [MDB] orders ┃ │                           │
│ ┃ [CH]  events ┃ │                           │
│ ┗━━━━━━━━━━━━━━┛ │                           │
│ ▸ Client X     1 │                           │
└──────────────────┴───────────────────────────┘
```

- Groups are user-named, collapsible cards containing their tabs.
- The active group's card is filled with its colour; others are outlines.
- The active tab's group themes the whole window.
- Coloured engine badges: MDB, CH, RDS, ES.

## Group settings

- Name, colour.
- Warning banner on or off.
- Confirm before write on or off. This also sets cell editing behaviour (below).

Each connection belongs to one group. Open tabs, their text and group state survive a restart. **(proposed)**

## Connections

- MariaDB: through an SSH tunnel for remote servers, direct for local.
- ClickHouse, Redis, Elasticsearch: direct. TLS and password (or API key for Elasticsearch) supported.
- Tunnels use the system `/usr/bin/ssh`, so `~/.ssh/config`, keys and agents work. The tunnel is generic, so any engine can use it. **(proposed)**
- Secrets are never in config files. Since 2026-12-24 they are in `passwords.vault`, beside the workspace: each is sealed with AES-GCM, under a key that only a Secure Enclave key of this Mac can open, with Touch ID or the Mac's password, once per launch. The Keychain asked again after every build, because the app is not signed by a developer.
- Passwords saved earlier in the Keychain are copied when first needed and stay there; removing a password removes both. A vault that cannot be opened (another Mac, damaged) is kept aside when a password is typed again.
- A dropped connection or tunnel shows an error in the tab with a reconnect button. Writes are never retried automatically. **(proposed)**

## Database views

Detailed layouts will be designed per engine later.

| Engine | Left panel | Editor | Results |
|---|---|---|---|
| MariaDB | databases, tables, views | see below | see below |
| ClickHouse | tables with engine and size | SQL | grid, simple chart, query statistics, cancel |
| Redis | key tree (using `SCAN`, never `KEYS`) | command console | key inspector with type and TTL |
| Elasticsearch | indices with health, count, size | requests like Kibana Dev Tools | table of hits or raw JSON |

Shared **(proposed)**: ⌘↩ runs, ⌘K jumps to a group, tab or table, query history, completion of keywords, table and column names, copy and export as CSV or JSON, results loaded in pages.

## MariaDB table views

Selecting a table gives three views:

- **Structure:** columns and indexes. View only. **(view only is proposed)**
- **Content:** the table's rows, editable, with filter and sort. **(filter and sort are proposed)**
- **Query:** SQL editor with results.

## MariaDB editing

- Edit cells, add rows, delete rows.
- **Enter** applies the edit, **Tab** applies and moves to the next cell, **Esc** cancels. No clicking outside.
- Confirm before write **off**: applying writes immediately.
- Confirm before write **on**: applying marks the change as pending; ⌘↩ (while the grid has focus) shows the SQL, then writes all pending changes in one transaction.
- Editable only when the rows come from one table and include its primary or unique key; otherwise the grid is read-only and says why. **(proposed)**
- A write must match exactly one row with its previous value. If the row changed in the meantime, nothing is written and the conflict is shown. **(proposed)**
- `NULL` and empty string are set and displayed differently. **(proposed)**

## Writes typed by hand

With confirm before write on, anything not recognised as a read asks first. **(proposed)**

- MariaDB: a short list of read statements, run in a read-only session.
- ClickHouse: sent with the server's `readonly` setting; a rejection asks to confirm.
- Redis: the server's command flags.
- Elasticsearch: a list of read methods and paths.

This guards against mistakes. It is not a security boundary; use a database user with limited rights for that.

## Identity (name decided, the rest proposed)

Name "BambooTable" (decided). A bamboo-node app icon, a green default palette, segmented bamboo motifs for dividers and progress, light and dark modes. Mockups are approved before this is built.

## Testing **(proposed)**

Rust core tested against real MariaDB, ClickHouse, Redis and Elasticsearch in containers, including editing conflicts, write detection and tunnels. Swift tests for group, tab and editing state.

## Build order

1. Shell: groups, tabs, theming, saved connections, Rust bridge.
2. MariaDB with SSH tunnel and editing.
3. Redis.
4. ClickHouse.
5. Elasticsearch.

Each step is usable on its own and gets its own implementation plan.

## Left to the builder

Module layout, exact library versions, config file format, page sizes, and visual details not listed above.
