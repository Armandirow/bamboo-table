//! Which requests only read. Anything not recognised here is never sent.

/// `path` is what follows the host, without the query string.
pub fn allowed(method: &str, path: &str) -> bool {
    let method = method.to_ascii_uppercase();
    let get = method == "GET" || method == "HEAD";
    let post = method == "POST";
    // Nothing that a URL parser could turn into another path.
    if !(get || post) || path.contains("//") || path.chars().any(|c| c.is_whitespace() || c.is_control() || "%#?\\".contains(c)) {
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

/// Parameters that only shape a read. `scroll` keeps state on the server and `refresh` makes it work,
/// so what is not named here is not sent.
const PARAMETERS: &str = "_source _source_excludes _source_includes actions active_only allow_no_indices \
    allow_partial_search_results analyze_wildcard analyzer bytes default_operator detailed df docvalue_fields \
    expand_wildcards explain fields filter_path flat_settings format from group_by h health help human \
    ignore_unavailable include_defaults include_segment_file_sizes include_type_name include_unmapped \
    include_yes_decisions lenient level local master_timeout nodes parent_task_id preference pretty profile q \
    realtime request_cache rest_total_hits_as_int routing s search_type seq_no_primary_term size sort \
    stored_fields terminate_after time timeout track_scores track_total_hits ts typed_keys v version";

/// `query` is what follows the `?`.
pub fn allowed_query(query: &str) -> bool {
    // Elasticsearch also splits on `;`, and `#` would cut off what was checked.
    !query.contains([';', '#'])
        && query.split('&').filter(|p| !p.is_empty()).all(|parameter| {
            let name = parameter.split('=').next().unwrap_or_default();
            PARAMETERS.split_whitespace().any(|known| known == name)
        })
}
