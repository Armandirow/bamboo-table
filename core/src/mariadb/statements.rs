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

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum SqlKind {
    Read,
    /// Adds or changes data or structure.
    Change,
    /// An `UPDATE` of every row.
    WideUpdate,
    /// Loses rows, columns or whole tables.
    Removal,
    /// Not recognised, so it could do anything.
    Unknown,
}

/// What a statement can do, to decide how to ask about it.
#[derive(Debug, Clone, uniffi::Record)]
pub struct SqlReview {
    pub kind: SqlKind,
    /// The first word, in upper case.
    pub verb: String,
    /// What a `DROP`, `TRUNCATE` or `ALTER` is about, without its database, when that is one plain name.
    pub target: Option<String>,
    /// Whether the user should type the name of what is lost.
    pub needs_name: bool,
}

/// Like `classify`, this guards against mistakes: a procedure can still hide anything.
#[uniffi::export]
pub fn review_sql(sql: String) -> SqlReview {
    let tokens = meaningful(&sql);
    let words: Vec<String> =
        tokens.iter().filter(|t| t.0 == TokenKind::Word).map(|t| t.1.to_ascii_uppercase()).collect();
    let verb = words.first().cloned().unwrap_or_default();
    let is_clear = split_statements(sql.clone()).len() == 1
        && tokenize(&sql).iter().all(|t| t.terminated && t.kind != TokenKind::Executable);
    let has = |any: &[&str]| words.iter().any(|w| any.contains(&w.as_str()));
    let kind = match verb.as_str() {
        _ if classify(sql.clone()) == StatementKind::Read => SqlKind::Read,
        _ if !is_clear => SqlKind::Unknown,
        "DELETE" | "DROP" | "TRUNCATE" => SqlKind::Removal,
        // With IGNORE, rows that a new unique key finds twice are deleted.
        "ALTER" if has(&["DROP", "TRUNCATE", "DISCARD", "IGNORE"]) => SqlKind::Removal,
        "CREATE" if words.get(1).is_some_and(|w| w == "OR") => SqlKind::Removal,
        // It holds statements that run later.
        "CREATE" if creates_code(&words) => SqlKind::Unknown,
        "INSERT" | "REPLACE" | "CREATE" | "ALTER" => SqlKind::Change,
        "UPDATE" if filters_rows(&tokens) => SqlKind::Change,
        "UPDATE" => SqlKind::WideUpdate,
        _ => SqlKind::Unknown,
    };
    let needs_name = kind == SqlKind::Removal && matches!(verb.as_str(), "DROP" | "TRUNCATE" | "ALTER");
    let target = if needs_name { target(&tokens) } else { None };
    SqlReview { kind, verb, target, needs_name }
}

/// Whether the first kind of object a `CREATE` names is one with a body.
fn creates_code(words: &[String]) -> bool {
    const PLAIN: [&str; 9] =
        ["TABLE", "VIEW", "INDEX", "DATABASE", "SCHEMA", "SEQUENCE", "USER", "ROLE", "SERVER"];
    const CODE: [&str; 5] = ["EVENT", "TRIGGER", "PROCEDURE", "FUNCTION", "PACKAGE"];
    let kind = words.iter().find(|w| PLAIN.contains(&w.as_str()) || CODE.contains(&w.as_str()));
    kind.is_some_and(|w| CODE.contains(&w.as_str()))
}

/// Whether there is a `WHERE` of the statement's own, not of a subquery.
fn filters_rows(tokens: &[(TokenKind, &str)]) -> bool {
    let mut depth = 0;
    tokens.iter().any(|(kind, text)| {
        match *text {
            "(" => depth += 1,
            ")" => depth -= 1,
            _ => {}
        }
        depth == 0 && *kind == TokenKind::Word && text.eq_ignore_ascii_case("WHERE")
    })
}

/// The name after `DROP TABLE IF EXISTS` and the like, unless there are several.
fn target(tokens: &[(TokenKind, &str)]) -> Option<String> {
    const BEFORE: [&str; 17] = [
        "TEMPORARY", "ONLINE", "IGNORE", "TABLE", "DATABASE", "SCHEMA", "VIEW", "INDEX", "PROCEDURE", "FUNCTION",
        "TRIGGER", "EVENT", "SEQUENCE", "PACKAGE", "USER", "ROLE", "SERVER",
    ];
    let word = |t: &(TokenKind, &str), any: &[&str]| {
        t.0 == TokenKind::Word && any.iter().any(|w| t.1.eq_ignore_ascii_case(w))
    };
    let mut rest = tokens.get(1..)?;
    while rest.first().is_some_and(|t| word(t, &BEFORE)) {
        rest = &rest[1..];
    }
    if rest.len() > 2 && word(&rest[0], &["IF"]) && word(&rest[1], &["EXISTS"]) {
        rest = &rest[2..];
    }
    loop {
        let name = match *rest.first()? {
            (TokenKind::Word, name) => name.to_string(),
            (TokenKind::Quoted, name) if name.starts_with('`') => name[1..name.len() - 1].replace("``", "`"),
            _ => return None,
        };
        match rest.get(1) {
            Some((_, ".")) => rest = &rest[2..],
            Some((_, ",")) => return None,
            _ => return Some(name),
        }
    }
}

/// Every word in upper case, those of strings and comments included. The version that opens an
/// executable comment can touch the first one: `/*!50000DROP`.
fn all_words(sql: &str) -> Vec<String> {
    sql.split(|c: char| !(c.is_alphanumeric() || c == '_'))
        .map(|word| word.trim_start_matches(|c: char| c.is_ascii_digit()).to_ascii_uppercase())
        .filter(|word| !word.is_empty())
        .collect()
}

/// Whether words that remove data stand anywhere, strings and comments included. It errs on the side of yes.
#[uniffi::export]
pub fn names_removal(sql: String) -> bool {
    let words = all_words(&sql);
    // These, in this order, whatever stands between them.
    let has = |wanted: &[&str]| {
        let mut words = words.iter();
        wanted.iter().all(|w| words.any(|word| word == w))
    };
    has(&["DELETE"]) || has(&["DROP"]) || has(&["TRUNCATE"])
        || has(&["CREATE", "OR", "REPLACE"]) || has(&["ALTER", "IGNORE"]) || has(&["ALTER", "DISCARD"])
}

/// Whether a statement may run SQL built from a string, which can spell anything.
#[uniffi::export]
pub fn names_dynamic_sql(sql: String) -> bool {
    all_words(&sql).iter().any(|w| w == "PREPARE" || w == "EXECUTE")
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

    #[test]
    fn reviews_statements() {
        let kinds: [(SqlKind, &[&str]); 5] = [
            (SqlKind::Read, &["SELECT 1", "-- DROP\nSELECT 1"]),
            (SqlKind::Change, &[
                "INSERT INTO t VALUES (1)", "REPLACE INTO t VALUES (1)", "update t set a=1 where id=1",
                "CREATE TABLE t (a int)", "ALTER TABLE t ADD b int", "ALTER TABLE t ADD `drop` int",
                "CREATE TABLE t (event int, `trigger` int)", "CREATE UNIQUE INDEX i ON t (a)",
            ]),
            (SqlKind::WideUpdate, &[
                "UPDATE t SET a=1", "UPDATE t SET a=(SELECT b FROM u WHERE u.id=1)", "UPDATE t SET a=1 -- WHERE",
            ]),
            (SqlKind::Removal, &[
                "DELETE FROM t WHERE id=1", "DROP TABLE t", "TRUNCATE t", "ALTER TABLE t DROP COLUMN a",
                "ALTER TABLE t TRUNCATE PARTITION p", "ALTER TABLE t DISCARD TABLESPACE",
                "CREATE OR REPLACE TABLE t (a int)", "ALTER IGNORE TABLE t ADD UNIQUE (a)",
            ]),
            (SqlKind::Unknown, &[
                "CALL p()", "SET @a=1", "GRANT ALL ON *.* TO a", "EXECUTE IMMEDIATE 'x'", "ANALYZE UPDATE t SET a=1",
                "/*! DROP TABLE t */", "SELECT 1; SELECT 2", "", "UPDATE t SET a='open",
                "CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO DELETE FROM t", "CREATE FUNCTION f() RETURNS int RETURN 1",
                "CREATE DEFINER=a@b TRIGGER g AFTER INSERT ON t FOR EACH ROW DELETE FROM u", "CREATE PROCEDURE p() DROP TABLE t",
            ]),
        ];
        for (kind, statements) in kinds {
            for sql in statements {
                assert_eq!(review_sql(sql.to_string()).kind, kind, "{sql}");
            }
        }
    }

    #[test]
    fn finds_targets() {
        for (sql, target) in [
            ("DROP TABLE IF EXISTS `shop`.`people`", Some("people")), ("DROP DATABASE shop", Some("shop")),
            ("TRUNCATE TABLE t", Some("t")), ("truncate t", Some("t")),
            ("ALTER TABLE a.b DROP COLUMN c", Some("b")), ("DROP TEMPORARY TABLE `a``b`", Some("a`b")),
            ("DROP TABLE a, b", None), ("DROP USER 'a'@'b'", None),
        ] {
            let review = review_sql(sql.into());
            assert_eq!((review.target.as_deref(), review.needs_name), (target, true), "{sql}");
        }
        assert_eq!(review_sql("drop table a, b".into()).verb, "DROP");
        for sql in ["DELETE FROM t", "CREATE OR REPLACE TABLE t (a int)", "SELECT 1"] {
            assert!(!review_sql(sql.into()).needs_name, "{sql}");
        }
    }

    #[test]
    fn finds_removal_words() {
        for sql in ["SELECT 'drop'", "/* Delete */ SELECT 1", "EXECUTE IMMEDIATE 'DROP TABLE t'", "TRUNCATE t",
            "/*!50000DROP TABLE t */", "/*M!100000DELETE FROM t */",
            "SET STATEMENT max_statement_time=5 FOR CREATE OR REPLACE TABLE t (id INT)",
            "CREATE /*!OR REPLACE*/ TABLE t (id INT)", "CREATE OR /*!50000 REPLACE*/ TABLE t (id INT)",
            "CREATE OR /* x */ REPLACE TABLE t (id INT)", "CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO CREATE OR REPLACE TABLE t (a int)",
            "ALTER /*!IGNORE*/ TABLE t ADD UNIQUE (a)", "ALTER TABLE t /*!DISCARD*/ TABLESPACE",
        ] {
            assert!(names_removal(sql.into()), "{sql}");
        }
        for sql in ["SELECT is_deleted, dropped FROM t", "SELECT delete_at FROM t", "SELECT é FROM t",
            "REPLACE INTO t VALUES (1)", "INSERT IGNORE INTO t VALUES (1)", "SELECT REPLACE(a, 'b', 'c') FROM t WHERE a OR b",
            "CREATE TABLE t (a int)",
        ] {
            assert!(!names_removal(sql.into()), "{sql}");
        }
    }

    #[test]
    fn finds_dynamic_sql() {
        for sql in [
            r"EXECUTE IMMEDIATE 'DR\OP TABLE t'", "PREPARE s FROM @a", "execute s", "/*!50000EXECUTE IMMEDIATE @a */",
            "CREATE PROCEDURE p() EXECUTE IMMEDIATE @a",
        ] {
            assert!(names_dynamic_sql(sql.into()), "{sql}");
        }
        for sql in ["CALL p()", "SELECT executed, prepare_time FROM t"] {
            assert!(!names_dynamic_sql(sql.into()), "{sql}");
        }
    }
}
