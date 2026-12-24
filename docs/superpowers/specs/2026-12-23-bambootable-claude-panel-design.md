# BambooTable: Claude panel

Date: 2026-12-23. Status: decided by Claude at the user's request ("you can decide and build"). Replaces the v2 agent roadmap for now.

## Intent

A panel on the right where the user asks Claude about the database in front of them: "stats on this table", "join these two". Signed in with the user's own Claude account, no API key.

## Decisions

- **Claude Code does the talking.** The app runs the installed `claude` and leaves sign-in to it. BambooTable never sees the login and builds no claude.ai sign-in of its own.
- **Locked down.** No built-in tools (no shell, files or web), none of the user's settings, hooks, plugins or MCP servers, no saved transcripts. Its only tools are three served by the app: list_tables, describe_table, run_query.
- **Reads only.** This holds for run_query. Changes go through run_change, and removals never run: see [the safety design](2026-12-24-bambootable-safety-design.md). run_query passes the app's statement check and runs read-only: MariaDB in a read-only transaction, ClickHouse as the ClickHouse tab does. On its own connection, so the tab is not disturbed.
- **Asking first.** Each group sets how many times to ask before Claude reads or changes data: see [the safety design](2026-12-24-bambootable-safety-design.md). Schema never asks.
- **What leaves the Mac:** the questions, table and column names, the open table and editor text, and up to 100 rows of each query Claude runs. The panel says so.
- **Panel:** ⌘J. One conversation per tab. Stop, and New conversation. SQL blocks have Copy and To editor. Links are not clickable.
- **Engines:** MariaDB and ClickHouse.

## Approaches

A chat panel over `claude` in stream-JSON mode (chosen): native look, and the app controls every tool. A terminal showing `claude` itself would need a terminal library and could not keep it to reads. Calling the API directly would need an API key.

## Not now

Redis and Elasticsearch, writes of any kind, saved conversations, choosing the model.
