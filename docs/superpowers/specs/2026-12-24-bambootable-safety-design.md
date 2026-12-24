# BambooTable: connections, confirmations and running queries

Date: 2026-12-24. Status: approved by the user on 2026-12-24.

## Intent

A colleague tried the app and asked for three things: connections that really close, nothing destructive without a double confirmation, and a way to see and kill a slow query. The user added an idle timeout, confirmation levels per group, and an agent that can make changes the user accepts but can never remove anything.

An anti-goal: data lost through a slip of the finger, or because the agent decided to.

## Today

- Closing a tab closes its connection. Quitting does not: `AppModel.closeSessions()` has no caller.
- "Confirm before write" is off by default. Then one row is deleted on the Delete key, and a typed `DROP` runs on ⌘↩, both without asking.
- The Claude panel only reads, and asks before each read when "Confirm before write" is on.
- Cancel sends a real `KILL QUERY`, but a cancel that fails is silent.

## 1. Connections

- **Quitting** stops running queries, then closes connections, SSH tunnels and Claude. It takes 3 seconds at most, then the app quits anyway. If a write is running, the app asks first. ssh is ended with SIGKILL, because it inherits blocked signals from the system's threads and would outlive the app.
- **Idle timeout**, for the whole app, in a new Settings window (⌘,): Never, 5, 15, 30 or 60 minutes. Default 5.
- **Dot**: each tab in the sidebar shows how its own connection is. Green: open. Grey: not opened yet, being opened, or closed for inactivity. Red: it could not be opened, or was lost. Claude's connection does not count.
- Each tab has its own clock; Claude's connection has another. Any request restarts it, Redis auto-refresh included.
- Nothing closes while a request runs. Unwritten edits, results and editor text stay.
- The next action reconnects by itself, on the same database, then runs once. Session variables and temporary tables are lost, and the tab says it was closed for inactivity. A connection with an open transaction, which a procedure can leave, is never closed for inactivity: that would undo it.
- A connection lost for any other reason behaves as today. Writes are never retried.

## 2. Kinds of statement

The core sorts each statement by its words and its form:

| Kind | What |
|---|---|
| Read | what `classify` recognises today |
| Change | `INSERT`, `REPLACE`, `UPDATE` with `WHERE`, `CREATE`, `ALTER` without `DROP` |
| Wide update | `UPDATE` without `WHERE` |
| Removal | `DELETE`, `DROP`, `TRUNCATE`, `ALTER … DROP`, `ALTER IGNORE` (it deletes duplicates), `CREATE OR REPLACE` |
| Unknown | everything else: `CALL`, `EXECUTE`, `SET`, `GRANT`, executable comments, creating an event, trigger or routine… |

`USE` keeps working without a question. Several statements at once, and transactions, stay refused.

## 3. Confirmation levels, per group

Group settings replace "Confirm before write" with two sets, You and Agent, which can differ:

| | You | Agent |
|---|---|---|
| Reads | None (default), Once, Twice | None (default), Once, Twice |
| Changes | None, Once, Twice | Once (default), Twice |
| Wide updates | always twice | always twice |
| Removals | always twice | never run |
| Unknown | always twice | asks: once, or twice if Changes is Twice |

- Your default for Changes follows the old switch: on becomes Once, off becomes None. New groups start at None, as today. Existing workspace files must load.
- The read level covers the query editor and the agent's queries, not clicking through tables.
- The first confirmation shows the SQL and the database. The second is a separate dialog, whose default button is Cancel. What the agent proposes runs on the database it was proposed for, even if the tab has moved on.
- For `DROP`, `TRUNCATE` and `ALTER … DROP`, the second asks to type the target's name. If the app cannot read the name, it asks for the verb.
- **Grid:** with Changes at None, edits are written at once. Otherwise they wait, and the review sheet is the first confirmation. Deleting rows, even one, always takes two: with the SQL shown, then a dialog counting the rows. That includes applying a mixed set of pending changes.

ClickHouse, Redis and Elasticsearch stay read-only. Only the read level applies to ClickHouse.

## 4. Agent

- `run_query` still runs in a read-only transaction and accepts only reads.
- A new tool, `run_change`, on MariaDB only, takes changes, wide updates and unknown statements. The panel shows the SQL with Run and Don't run, and a warning when the app does not recognise the statement.
- **Removals are refused in code**, in every tool, with no button to allow them. For the agent, the words `DELETE`, `DROP` and `TRUNCATE` are enough to refuse, wherever they stand, strings and comments included. So are `CREATE OR REPLACE`, `ALTER IGNORE` and `ALTER … DISCARD`, and `PREPARE` and `EXECUTE`, whose strings can spell anything. A harmless statement may be refused; that is the safe side.
- The prompt says so too: never run a removal, write it in a ```sql block. The existing Copy and To editor buttons take it from there, and the user's own confirmations apply.
- An accepted statement runs once. If the connection drops, Claude is told that it may have run.

Known limit: a procedure can hide a `DROP` that the app cannot see. An agent's `CALL` therefore always asks, with the warning. Only a restricted MariaDB account would close this completely.

## 5. Running query

After 1 second, a panel opens over the results of the MariaDB or ClickHouse query view: the SQL, the time elapsed, and Kill. It closes when the query ends. It replaces the small spinner and Cancel.

After Kill it says "Stopping…". A Kill that fails shows the error, and the panel stays with Kill available again. A killed query is shown as stopped, not as an error.

## Approaches

For holding the agent back:

- **A separate write tool and an allowlist in code (chosen).** Reads keep the server's read-only transaction, and what is not recognised asks.
- **Only the prompt.** Simple, but no guarantee. Kept as an addition.
- **A restricted MariaDB account.** The strongest, but it must be set up on every server. Users can add it.

## Tests

- Core: a table of statements and their kinds, with comments, strings, case and executable comments. Kill and close against the test containers.
- App: every level for both sets; no removal by the agent reaches the service; one-row deletion asks twice; old workspace files load; idle closing, reconnection and quitting with a hung connection, using a fake clock.
- Only `bambootable-test-*` containers are used.

## Not now

Writes to other engines, transactions in the editor, a different timeout per group.
