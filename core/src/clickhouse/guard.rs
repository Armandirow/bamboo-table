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
    let (word, after) = split_word(rest);
    let describes = word.eq_ignore_ascii_case("DESCRIBE") || word.eq_ignore_ascii_case("DESC");
    READS.iter().any(|read| word.eq_ignore_ascii_case(read))
        && !says_parallel(sql)
        && (!describes || names_a_table(after))
}

fn split_word(text: &str) -> (&str, &str) {
    text.split_at(text.find(|c: char| !(c.is_alphanumeric() || c == '_')).unwrap_or(text.len()))
}

/// `DESCRIBE` of a table function reaches other servers even while reading only, so nothing but a
/// table's name may follow.
fn names_a_table(after: &str) -> bool {
    let mut rest = after.trim();
    rest = rest.strip_suffix(';').unwrap_or(rest).trim_end();
    let (word, past) = split_word(rest);
    if word.eq_ignore_ascii_case("TABLE") && past.starts_with(|c: char| c.is_ascii_whitespace()) {
        rest = past.trim_start();
    }
    let Some(mut left) = past_name(rest) else { return false };
    if let Some(table) = left.strip_prefix('.') {
        let Some(after_table) = past_name(table) else { return false };
        left = after_table;
    }
    left.is_empty()
}

/// Past one plain or quoted name. Quoted ones with escapes are not understood, so refused.
fn past_name(text: &str) -> Option<&str> {
    if let Some(quote) = text.chars().next().filter(|c| matches!(c, '`' | '"')) {
        let (name, after) = text[1..].split_once(quote)?;
        return (!name.is_empty() && !name.contains('\\')).then_some(after);
    }
    let (name, after) = split_word(text);
    (!name.is_empty()).then_some(after)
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
