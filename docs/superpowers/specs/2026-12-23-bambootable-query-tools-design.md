# BambooTable: query tools (MariaDB plan 3)

Date: 2026-12-23. Status: approved.
Items marked **(my call)** were filled in by Claude and not discussed.

## Intent

Make the query view quicker to work in, and make it easy to paste a few rows into a chat message or a prompt to an AI.

## Goals

- Copy a chosen set of rows to the clipboard in a form that reads well in chat.
- Keep useful queries as bookmarks, per connection.
- Suggest names while typing.
- Jump to a table of the current connection from ⌘K.

## Non-goals

- Exporting to a file, or exporting whole tables or results.
- History or bookmarks shared between connections.
- Tables of other connections in ⌘K.
- Completion of columns that come out of subqueries.
- AI completion (v2).

## Copying rows

Works on the selected rows, in both the Content and Query grids. Columns are in the order shown.

| Command | Gives |
|---|---|
| ⌘C, "Copy rows" | Unchanged: tab-separated, no column names |
| ⇧⌘C, "Copy for chat" | A fenced, padded Markdown table with column names |
| "Copy as JSON" | An array of objects |
| "Copy as CSV" | Comma-separated with a header line |

````
```
| id | email           | deleted_at |
|----|-----------------|------------|
| 42 | ana@example.com | NULL       |
```
````

- Copy for chat writes `NULL` as `NULL`. In cells, `|` is escaped and line breaks become `\n` **(my call)**.
- JSON: `NULL` is `null`; numeric columns are numbers with the server's digits kept exactly; everything else is a string **(my call)**. Repeated column names get a suffix (`id`, `id_2`) **(my call)**.
- CSV: standard quoting; `NULL` is an empty field, an empty string is `""` **(my call)**.
- Binary values are written as `<binary, N bytes>` (`null` in JSON) **(my call)**.
- If any copied value was cut off (over 10,000 characters) or is binary, the app says so.

## Bookmarks and history

The left column has a **Tables | Saved** switch. Opening the Query view selects Saved; Structure and Content show Tables. The user can flip back to Tables while in Query. The database menu stays above the switch.

Saved shows a filter field, then **Bookmarks**, then **History**.

- ⌘D, or a button next to Run, bookmarks the selection or the statement at the cursor and asks for a short name.
- Bookmarks can be renamed and deleted from a right-click menu **(my call)**.
- Choosing a bookmark or history entry puts it in the editor without running it. It is added after the existing text, so nothing typed is lost, and it is left selected, so ⌘↩ runs it **(my call)**.
- History keeps the last 100 statements run from the Query view, newest first, failed ones included. Running the same statement again moves it to the top **(my call)**.
- Statements that set a password are left out of history.
- Both belong to one connection, survive a restart, and are deleted with the connection.
- They are stored in their own file next to the workspace file. An unreadable file is set aside and reported, as the workspace file is **(my call)**.

## Completion and colouring

- A list appears under the cursor after two typed letters, or right after `table.` **(my call for the dot)**.
- Tab or Enter accepts, Esc dismisses. ⌘I shows it again, including after moving the cursor.
- With the list closed, Tab, Enter and ⌘↩ behave as now.
- It offers SQL keywords, table and view names of the current database, and columns of the tables the statement mentions, each labelled with its kind. Simple aliases (`FROM customers c`) resolve.
- Nothing is offered inside strings and comments **(my call)**.
- Names that need backticks are inserted with them **(my call)**.
- Names are loaded in the background when the database is selected, and again after a statement that changes the schema **(my call)**. Until then, keywords and table names still work.
- The editor colours keywords, strings, numbers and comments, in light and dark **(my call for the set)**.

## Tables in ⌘K

- Alongside groups and tabs, ⌘K lists the tables and views of the current tab's current database.
- Matching tables are listed first **(my call)**. Choosing one selects it in the current tab and opens its Content view.
- With no connected MariaDB tab, ⌘K works as it does now.

## Approaches to completion

| Approach | Gain | Cost |
|---|---|---|
| **A. Own popup, logic in Swift** | The behaviour above, easy to test | We write the popup and key handling |
| B. macOS built-in completion | Little code | Writes into the text while choosing, no kind labels, hard to show while typing |
| C. SQL parser in Rust | Understands subqueries | Much more work; half-typed SQL parses badly |

**Chosen: A.**

## Constraints

- Code is maintained by AI agents only: small modules, strong types, automated tests.
- Typing must never wait on the server.
- French AZERTY keyboard.

## Checking it

Swift tests for the copy formats, history rules, storage and what completion offers. Rust test for the column request against a `bambootable-test-*` MariaDB container. Screenshots of the real app in light and dark for the column, the popup and colouring.

## Left to the builder

Module layout, file format, popup size and visual details.
