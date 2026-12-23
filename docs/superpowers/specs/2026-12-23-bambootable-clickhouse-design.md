# BambooTable: ClickHouse, read only

Date: 2026-12-23. Status: decided by Claude at the user's request ("decide and go").

## Intent

Browse ClickHouse tables and query them, with the rows easy to copy, like the other engines.

## Decisions

- **Read only.** Only statements starting SELECT, WITH, SHOW, DESCRIBE, DESC, EXPLAIN or EXISTS are sent, and each carries `readonly=1`. Both are needed: tried on 26.8, `readonly` alone lets an administrator run SYSTEM, KILL and BACKUP. The strictest value also blocks `url()` and file access, at the price of no SETTINGS clause in queries. The word `parallel` is refused anywhere, as `PARALLEL WITH` runs a second statement. An account whose profile says `readonly=2` cannot be tightened and keeps its own rights, `url()` included. The original design's "confirm and run a write" is dropped.
- **Left:** tables with engine, row count and size; a filter; bookmarks and history.
- **Data:** 100 rows a page, sort by clicking a column. **Columns:** names, types, sorting key.
- **Query:** the MariaDB editor (colouring, completion, ⌘↩, ⌘D), the same grid with copy for chat, JSON and CSV, rows read and bytes read, Cancel.
- **Chart:** a result with a number column can be shown as bars, or a line over time; at most 500 points.
- **Limits:** 10 000 rows, 20 MB, 5 minutes.
- **Connections:** HTTP or HTTPS (certificates verified), user and password, default database, SSH tunnel.
- ⌘R refreshes, ⌘K lists the tables.

## Approaches

The HTTP interface (chosen) reuses what Elasticsearch needed: tunnel, TLS, limits. The native protocol adds a library for no gain here.

## Not now

Writing of any kind, data editing, several statements at once.
