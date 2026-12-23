//! Just enough SQL tokenizing to find statement boundaries and their words.
//! Assumes backslash escapes and "strings", which the session enforces.

#[derive(Debug, Clone, uniffi::Record)]
pub struct Statement {
    pub text: String,
    /// Offsets in UTF-16 units, as the editor counts.
    pub start: u32,
    pub end: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum TokenKind {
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
    pub kind: TokenKind,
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
            TokenKind::Quoted
        } else if c == b'#' || (c == b'-' && at(i + 1) == b'-' && (i + 2 >= bytes.len() || at(i + 2) <= b' ')) {
            while i < bytes.len() && bytes[i] != b'\n' {
                i += 1;
            }
            TokenKind::Comment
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
            if executable { TokenKind::Executable } else { TokenKind::Comment }
        } else if c.is_ascii_whitespace() {
            while at(i).is_ascii_whitespace() {
                i += 1;
            }
            TokenKind::Space
        } else if c.is_ascii_alphanumeric() || c == b'_' || c == b'$' || c >= 0x80 {
            while at(i).is_ascii_alphanumeric() || matches!(at(i), b'_' | b'$') || at(i) >= 0x80 {
                i += 1;
            }
            TokenKind::Word
        } else {
            i += 1;
            TokenKind::Symbol
        };
        // A trailing backslash can step past the end.
        i = i.min(bytes.len());
        tokens.push(Token { kind, start, end: i, terminated });
    }
    tokens
}

#[derive(Debug, uniffi::Record)]
pub struct SqlToken {
    pub kind: TokenKind,
    /// Offsets in UTF-16 units, as the editor counts.
    pub start: u32,
    pub end: u32,
    pub terminated: bool,
}

/// The tokens covering the whole text, for colouring and completion.
#[uniffi::export]
pub fn sql_tokens(sql: String) -> Vec<SqlToken> {
    let mut offset = 0;
    tokenize(&sql)
        .into_iter()
        .map(|t| {
            let start = offset;
            offset += sql[t.start..t.end].encode_utf16().count() as u32;
            SqlToken { kind: t.kind, start, end: offset, terminated: t.terminated }
        })
        .collect()
}

/// The statements of a script, without their semicolons. Parts holding only comments are dropped.
#[uniffi::export]
pub fn split_statements(sql: String) -> Vec<Statement> {
    let tokens = tokenize(&sql);
    let is_separator = |t: &Token| t.kind == TokenKind::Symbol && &sql[t.start..t.end] == ";";
    let utf16 = |i: usize| sql[..i].encode_utf16().count() as u32;
    tokens
        .split(is_separator)
        .filter(|part| part.iter().any(|t| !matches!(t.kind, TokenKind::Space | TokenKind::Comment)))
        .filter_map(|part| {
            let mut kept = part.iter().skip_while(|t| t.kind == TokenKind::Space);
            let first = kept.next()?;
            let last = part.iter().rev().find(|t| t.kind != TokenKind::Space)?;
            Some(Statement {
                text: sql[first.start..last.end].to_string(),
                start: utf16(first.start),
                end: utf16(last.end),
            })
        })
        .collect()
}

/// The words and quoted names of a statement, without comments and spacing.
fn meaningful(sql: &str) -> Vec<(TokenKind, &str)> {
    tokenize(sql)
        .into_iter()
        .filter(|t| !matches!(t.kind, TokenKind::Space | TokenKind::Comment))
        .map(|t| (t.kind, &sql[t.start..t.end]))
        .collect()
}

/// Statements that open or hold a transaction. `COMMIT` and `ROLLBACK` are not
/// among them: they are the way out of one.
pub(crate) fn holds_transaction(sql: &str) -> bool {
    let tokens = meaningful(sql);
    let words: Vec<String> =
        tokens.iter().filter(|t| t.0 == TokenKind::Word).map(|t| t.1.to_ascii_uppercase()).collect();
    match words.first().map(String::as_str) {
        Some("BEGIN" | "LOCK" | "XA" | "SAVEPOINT") => true,
        Some("START") => words.get(1).is_some_and(|w| w == "TRANSACTION"),
        Some("SET") => words.iter().any(|w| w == "AUTOCOMMIT"),
        _ => false,
    }
}

/// The database a `USE` statement switches to.
#[uniffi::export]
pub fn used_database(sql: String) -> Option<String> {
    match meaningful(&sql)[..] {
        [(TokenKind::Word, verb), (kind, name), ..] if verb.eq_ignore_ascii_case("use") => match kind {
            TokenKind::Word => Some(name.to_string()),
            TokenKind::Quoted if name.len() > 1 && name.starts_with('`') => {
                Some(name[1..name.len() - 1].replace("``", "`"))
            }
            _ => None,
        },
        _ => None,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum StatementKind {
    Read,
    Write,
}

/// `Read` only when the statement is recognisably one. This guards against mistakes;
/// it is not a security boundary.
#[uniffi::export]
pub fn classify(sql: String) -> StatementKind {
    if split_statements(sql.clone()).len() != 1 {
        return StatementKind::Write;
    }
    let tokens = tokenize(&sql);
    if tokens.iter().any(|t| !t.terminated || t.kind == TokenKind::Executable) {
        return StatementKind::Write;
    }
    let words: Vec<String> = tokens
        .iter()
        .filter(|t| t.kind == TokenKind::Word)
        .map(|t| sql[t.start..t.end].to_ascii_uppercase())
        .collect();
    let has = |any: &[&str]| words.iter().any(|w| any.contains(&w.as_str()));
    // Words that make even a SELECT change something.
    if has(&["INTO", "ANALYZE", "NEXTVAL", "SETVAL"]) || words.windows(2).any(|w| w == ["NEXT", "VALUE"]) {
        return StatementKind::Write;
    }
    match words.first().map(String::as_str) {
        Some("SELECT" | "SHOW" | "DESCRIBE" | "DESC" | "EXPLAIN") => StatementKind::Read,
        Some("WITH") if !has(&["INSERT", "UPDATE", "DELETE", "REPLACE"]) => StatementKind::Read,
        _ => StatementKind::Write,
    }
}

/// Whether a statement may carry a password, so that it is not kept in the history.
/// It errs on the side of yes.
#[uniffi::export]
pub fn sets_password(sql: String) -> bool {
    let writes = classify(sql.clone()) == StatementKind::Write;
    let tokens: Vec<(TokenKind, String)> =
        meaningful(&sql).into_iter().map(|(kind, text)| (kind, text.to_ascii_uppercase())).collect();
    tokens.iter().enumerate().any(|(i, (kind, text))| {
        let name = *kind == TokenKind::Word || (*kind == TokenKind::Quoted && text.starts_with('`'));
        let password = text.contains("PASSWORD");
        let secret = password || text.contains("IDENTIFIED");
        match kind {
            TokenKind::Executable => secret,
            _ if !name => false,
            _ => (writes && secret) || (password && tokens.get(i + 1).is_some_and(|next| next.1 == "(")),
        }
    })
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

    #[test]
    fn finds_password_statements() {
        for sql in [
            "CREATE USER a IDENTIFIED BY 'x'", "GRANT SELECT ON *.* TO a IDENTIFIED BY 'x'",
            "SET PASSWORD = 'x'", "ALTER USER a IDENTIFIED VIA mysql_native_password USING 'h'",
            "CHANGE MASTER TO MASTER_PASSWORD='x'", "SELECT PASSWORD('x')",
            "UPDATE users SET `password_hash` = 'x'", "/*! SET PASSWORD = 'x' */",
        ] {
            assert!(sets_password(sql.into()), "{sql}");
        }
        for sql in ["SELECT password FROM users", "SELECT 'identified by'", "DELETE FROM t -- password"] {
            assert!(!sets_password(sql.into()), "{sql}");
        }
    }

    #[test]
    fn tokens_count_in_utf16() {
        let tokens: Vec<_> = sql_tokens("'🎋' x".into()).into_iter().map(|t| (t.kind, t.start, t.end)).collect();
        assert_eq!(tokens, [(TokenKind::Quoted, 0, 4), (TokenKind::Space, 4, 5), (TokenKind::Word, 5, 6)]);
    }

    #[test]
    fn classifies() {
        for sql in [
            "SELECT 1", "select * from t", "  SHOW TABLES", "DESCRIBE t", "desc t", "EXPLAIN SELECT 1",
            "WITH a AS (SELECT 1) SELECT * FROM a", "-- DROP\nSELECT 1", "/* x */ SELECT 1;",
            "SELECT 'into'", "SELECT `into` FROM t", "(SELECT 1) UNION (SELECT 2)",
        ] {
            assert_eq!(classify(sql.into()), StatementKind::Read, "{sql}");
        }
        for sql in [
            "", "-- only a comment", "DELETE FROM t", "update t set a = 1", "DROP TABLE t", "CALL p()",
            "SET @a = 1", "USE db", "ANALYZE TABLE t", "ANALYZE SELECT 1", "EXPLAIN ANALYZE SELECT 1",
            "SELECT 1 INTO OUTFILE '/tmp/x'", "SELECT a INTO @v FROM t",
            "WITH a AS (SELECT 1) DELETE FROM t", "SELECT 1 /*! , SLEEP(1) */", "SELECT /*M! 1 */ 2",
            "SELECT NEXTVAL(s)", "SELECT SETVAL(s, 1)", "SELECT NEXT VALUE FOR s", "SELECT 'open",
            "SELECT 1; DELETE FROM t", "FLUSH TABLES", "whatever",
        ] {
            assert_eq!(classify(sql.into()), StatementKind::Write, "{sql}");
        }
    }
}
