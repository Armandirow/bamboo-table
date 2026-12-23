# BambooTable: Elasticsearch, read only

Date: 2026-12-23. Status: decided by Claude at the user's request ("decide all and go directly").

## Intent

Look into Elasticsearch without knowing its API: which indices exist, what is in them, and, when needed, a Dev Tools style request.

## Decisions

- **Read only.** The core sends only requests on a fixed list of read endpoints; anything else is refused before it leaves the Mac. Query parameters are on a list too: no scroll or point-in-time, which create state on the server, and no refresh.
- **Left:** cluster health, indices with health, document count and size, a name filter, system indices hidden.
- **Documents:** a search box taking Lucene query syntax (`status:failed AND city:lyon`), 50 hits a page up to 10 000, shown in the same grid as MariaDB (so copy for chat works), the whole document on click.
- **Mapping:** field names and types.
- **Request:** `GET index/_search` on the first line and a JSON body under it, ⌘↩ runs, the answer indented and cut at 5 MB. The text is kept with the tab.
- **Connections:** HTTP or HTTPS, user and password or an API key (no user), SSH tunnel. Certificates are always verified.
- ⌘R refreshes, ⌘K also lists the indices.
- **Version:** tested against 7.17, which the user runs.

## Approaches

Purpose-built screens plus a request editor (chosen) serve both looking around and exact queries. A request editor alone needs API knowledge; screens alone cannot answer unusual questions.

## Not now

Writing of any kind, aggregation charts, request history and bookmarks, completion in the request editor.
