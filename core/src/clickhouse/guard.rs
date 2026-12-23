//! Which statements only read. `readonly` alone does not stop SYSTEM, KILL or BACKUP.

const READS: [&str; 7] = ["SELECT", "WITH", "SHOW", "DESCRIBE", "DESC", "EXPLAIN", "EXISTS"];

/// Whether the first word, past any comments, is one that reads. The server takes one statement.
pub fn reads(sql: &str) -> bool {
    let mut rest = sql;
    loop {
        rest = rest.trim_start_matches(|c: char| c.is_ascii_whitespace());
        if rest.starts_with("--") || rest.starts_with("# ") || rest.starts_with("#!") {
            // Only a new line ends it for the server.
            rest = rest.split_once('\n').map_or("", |(_, after)| after);
        } else if rest.starts_with("/*") {
            let Some(after) = past_block_comment(rest) else { return false };
            rest = after;
        } else {
            break;
        }
    }
    let end = rest.find(|c: char| !(c.is_alphanumeric() || c == '_')).unwrap_or(rest.len());
    READS.iter().any(|word| rest[..end].eq_ignore_ascii_case(word)) && !says_parallel(sql)
}

/// `PARALLEL WITH` chains another statement, which the server runs even as it reports an error. Refused
/// wherever the word stands, strings and comments too: telling those apart could differ from the server.
fn says_parallel(sql: &str) -> bool {
    let bytes = sql.as_bytes();
    bytes.windows(8).enumerate().any(|(at, word)| {
        word.eq_ignore_ascii_case(b"parallel")
            && !at.checked_sub(1).is_some_and(|i| bytes[i].is_ascii_alphabetic() || bytes[i] == b'_')
            && !bytes.get(at + 8).is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_')
    })
}

/// The server's block comments nest.
fn past_block_comment(text: &str) -> Option<&str> {
    let bytes = text.as_bytes();
    let (mut depth, mut at) = (0, 0);
    while at + 1 < bytes.len() {
        match &bytes[at..at + 2] {
            b"/*" => (depth, at) = (depth + 1, at + 2),
            b"*/" => {
                (depth, at) = (depth - 1, at + 2);
                if depth == 0 {
                    return Some(&text[at..]);
                }
            }
            _ => at += 1,
        }
    }
    None
}
