//! Just enough SQL tokenizing to find statement boundaries and their words.
//! Assumes backslash escapes and "strings", which the session enforces.

#[derive(Debug, Clone, uniffi::Record)]
pub struct Statement {
    pub text: String,
    /// Offsets in UTF-16 units, as the editor counts.
    pub start: u32,
    pub end: u32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum Kind {
    /// A keyword or bare name.
    Word,
    /// A string or quoted identifier.
    Quoted,
    Comment,
    /// `/*! */` and `/*M! */`, which the server runs.
    Executable,
    Symbol,
    Space,
}

#[derive(Debug)]
pub(crate) struct Token {
    pub kind: Kind,
    pub start: usize,
    pub end: usize,
    pub terminated: bool,
}

/// Splits into tokens that cover the whole text, in byte offsets.
pub(crate) fn tokenize(sql: &str) -> Vec<Token> {
    let bytes = sql.as_bytes();
    let at = |i: usize| bytes.get(i).copied().unwrap_or(0);
    let mut tokens = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        let start = i;
        let mut terminated = true;
        let c = bytes[i];
        let kind = if matches!(c, b'\'' | b'"' | b'`') {
            i += 1;
            terminated = false;
            while i < bytes.len() {
                if bytes[i] == b'\\' && c != b'`' {
                    i += 2;
                } else if bytes[i] != c {
                    i += 1;
                } else if at(i + 1) == c {
                    i += 2;
                } else {
                    i += 1;
                    terminated = true;
                    break;
                }
            }
            Kind::Quoted
        } else if c == b'#' || (c == b'-' && at(i + 1) == b'-' && (i + 2 >= bytes.len() || at(i + 2) <= b' ')) {
            while i < bytes.len() && bytes[i] != b'\n' {
                i += 1;
            }
            Kind::Comment
        } else if c == b'/' && at(i + 1) == b'*' {
            let executable = at(i + 2) == b'!' || (at(i + 2) == b'M' && at(i + 3) == b'!');
            i += 2;
            terminated = false;
            while i < bytes.len() {
                if bytes[i] == b'*' && at(i + 1) == b'/' {
                    i += 2;
                    terminated = true;
                    break;
                }
                i += 1;
            }
            if executable { Kind::Executable } else { Kind::Comment }
        } else if c.is_ascii_whitespace() {
            while at(i).is_ascii_whitespace() {
                i += 1;
            }
            Kind::Space
        } else if c.is_ascii_alphanumeric() || c == b'_' || c == b'$' || c >= 0x80 {
            while at(i).is_ascii_alphanumeric() || matches!(at(i), b'_' | b'$') || at(i) >= 0x80 {
                i += 1;
            }
            Kind::Word
        } else {
            i += 1;
            Kind::Symbol
        };
        // A trailing backslash can step past the end.
        i = i.min(bytes.len());
        tokens.push(Token { kind, start, end: i, terminated });
    }
    tokens
}

/// The statements of a script, without their semicolons. Parts holding only comments are dropped.
#[uniffi::export]
pub fn split_statements(sql: String) -> Vec<Statement> {
    let tokens = tokenize(&sql);
    let is_separator = |t: &Token| t.kind == Kind::Symbol && &sql[t.start..t.end] == ";";
    let utf16 = |i: usize| sql[..i].encode_utf16().count() as u32;
    tokens
        .split(is_separator)
        .filter(|part| part.iter().any(|t| !matches!(t.kind, Kind::Space | Kind::Comment)))
        .filter_map(|part| {
            let mut kept = part.iter().skip_while(|t| t.kind == Kind::Space);
            let first = kept.next()?;
            let last = part.iter().rev().find(|t| t.kind != Kind::Space)?;
            Some(Statement {
                text: sql[first.start..last.end].to_string(),
                start: utf16(first.start),
                end: utf16(last.end),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn texts(sql: &str) -> Vec<String> {
        split_statements(sql.into()).into_iter().map(|s| s.text).collect()
    }

    #[test]
    fn split_ignores_semicolons_in_strings_and_comments() {
        assert_eq!(texts("SELECT 1; SELECT 2;"), ["SELECT 1", "SELECT 2"]);
        assert_eq!(texts(r#"SELECT 'a;b', "c;d", `e;f`"#).len(), 1);
        assert_eq!(texts(r"SELECT 'a\';b'").len(), 1);
        assert_eq!(texts("SELECT 'it''s;'").len(), 1);
        assert_eq!(texts("SELECT 1 -- ; no\n# ; no\n/* ; no */").len(), 1);
        assert_eq!(texts("SELECT `a\\`; SELECT 2").len(), 2);
        assert_eq!(texts("SELECT 1--1; SELECT 2").len(), 2);
        assert_eq!(texts("SELECT 'open; still open").len(), 1);
    }

    #[test]
    fn split_drops_empty_and_comment_only_parts() {
        assert_eq!(texts(" ;; -- nothing\n; SELECT 1 ; /* x */ "), ["SELECT 1"]);
        assert_eq!(texts(""), Vec::<String>::new());
        assert_eq!(texts("/*! SET @a = 1 */"), ["/*! SET @a = 1 */"]);
    }

    #[test]
    fn split_offsets_are_utf16() {
        let parts = split_statements("SELECT '🎋';\n SELECT 2".into());
        assert_eq!((parts[0].start, parts[0].end), (0, 11));
        assert_eq!((parts[1].start, parts[1].end), (14, 22));
    }
}
