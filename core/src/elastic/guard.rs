//! Which requests only read. Anything not recognised here is never sent.

/// `path` is what follows the host, without the query string.
pub fn allowed(method: &str, path: &str) -> bool {
    let method = method.to_ascii_uppercase();
    let get = method == "GET" || method == "HEAD";
    let post = method == "POST";
    // Nothing that a URL parser could turn into another path.
    if !(get || post) || path.chars().any(|c| c.is_whitespace() || c.is_control() || "%#?\\".contains(c)) {
        return false;
    }
    let mut parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    if parts.iter().any(|p| *p == "." || *p == "..") {
        return false;
    }
    // A leading name that is not an endpoint is an index, or several of them.
    if parts.first().is_some_and(|p| !p.starts_with('_')) {
        parts.remove(0);
        if let [endpoint, _] = parts[..] {
            return match endpoint {
                "_doc" | "_source" => get,
                "_explain" | "_termvectors" => true,
                "_validate" => parts[1] == "query",
                "_mapping" | "_settings" | "_alias" | "_stats" => get,
                _ => false,
            };
        }
        if parts.is_empty() {
            return get;
        }
    }
    match parts[..] {
        [] => get,
        ["_search" | "_count" | "_analyze" | "_mget" | "_field_caps"] => true,
        ["_validate", "query"] => true,
        ["_cat" | "_nodes" | "_tasks" | "_alias" | "_aliases" | "_stats" | "_mapping" | "_settings", ..] => get,
        ["_segments" | "_recovery" | "_shard_stores" | "_resolve" | "_data_stream" | "_ilm", ..] => get,
        ["_index_template" | "_component_template" | "_template", ..] => get,
        ["_cluster", "health" | "state" | "stats" | "settings" | "pending_tasks", ..] => get,
        _ => false,
    }
}
