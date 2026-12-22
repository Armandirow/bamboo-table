//! Changing rows. Each change names its row by key and states the values it
//! expects to find, so it never overwrites someone else's work.

use std::sync::Arc;

use mysql_async::prelude::Queryable;
use mysql_async::{Conn, Params, Value};
use tokio::time::timeout;

use super::query::{ResultSet, ensure_no_transaction, quote};
use super::session::{MariaSession, QUERY_TIMEOUT, closed, session_error};
use super::value::Cell;
use crate::CoreError;

#[derive(Debug, Clone, uniffi::Enum)]
pub enum EditTarget {
    /// `key` indexes the result columns that identify a row; `editable` has one entry per column.
    Editable { database: String, table: String, key: Vec<u32>, editable: Vec<bool> },
    ReadOnly { reason: String },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ColumnValue {
    pub column: String,
    /// `None` is NULL.
    pub value: Option<String>,
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum RowChange {
    Update { database: String, table: String, key: Vec<ColumnValue>, old: Vec<ColumnValue>, new: Vec<ColumnValue> },
    Insert { database: String, table: String, values: Vec<ColumnValue> },
    Delete { database: String, table: String, key: Vec<ColumnValue>, old: Vec<ColumnValue> },
}

const BINARY_TYPES: &[&str] = &[
    "binary", "varbinary", "tinyblob", "blob", "mediumblob", "longblob", "bit", "geometry", "point",
    "linestring", "polygon", "multipoint", "multilinestring", "multipolygon", "geometrycollection",
];

fn read_only(reason: impl Into<String>) -> Result<EditTarget, CoreError> {
    Ok(EditTarget::ReadOnly { reason: reason.into() })
}

#[uniffi::export(async_runtime = "tokio")]
impl MariaSession {
    /// Whether rows of this result can be changed, and how to find them again.
    pub async fn edit_target(&self, result: Arc<ResultSet>) -> Result<EditTarget, CoreError> {
        let columns = result.columns();
        let mut sources = columns.iter().filter_map(|c| c.source.as_ref());
        let Some(first) = sources.next() else {
            return read_only("These columns don't come from a table.");
        };
        if sources.any(|s| (&s.database, &s.table, &s.alias) != (&first.database, &first.table, &first.alias)) {
            return read_only("The rows combine several tables.");
        }
        let (database, table) = (first.database.clone(), first.table.clone());

        let kind: Vec<(String, Option<String>)> = self
            .catalogue(
                "SELECT t.TABLE_TYPE, e.TRANSACTIONS FROM information_schema.TABLES t \
                 LEFT JOIN information_schema.ENGINES e ON e.ENGINE = t.ENGINE \
                 WHERE t.TABLE_SCHEMA = ? AND t.TABLE_NAME = ?",
                (&database, &table),
            )
            .await?;
        match kind.first() {
            Some((kind, _)) if kind != "BASE TABLE" => return read_only("Only tables can be edited, not views."),
            Some((_, transactions)) if transactions.as_deref() != Some("YES") => {
                return read_only("This table has no transaction support, so a failed change could not be undone.");
            }
            Some(_) => {}
            None => return read_only("These columns don't come from a table."),
        }

        let described: Vec<(String, String, String, String)> = self
            .catalogue(
                "SELECT COLUMN_NAME, DATA_TYPE, IS_NULLABLE, EXTRA FROM information_schema.COLUMNS \
                 WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ?",
                (&database, &table),
            )
            .await?;
        let indexes: Vec<(String, String)> = self
            .catalogue(
                "SELECT INDEX_NAME, COLUMN_NAME FROM information_schema.STATISTICS \
                 WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? AND NON_UNIQUE = 0 \
                 ORDER BY INDEX_NAME <> 'PRIMARY', INDEX_NAME, SEQ_IN_INDEX",
                (&database, &table),
            )
            .await?;

        // The first result column showing each table column.
        let position = |name: &str| columns.iter().position(|c| c.source.as_ref().is_some_and(|s| s.column == name));
        let nullable = |name: &str| described.iter().any(|d| d.0 == name && d.2 == "YES");
        let key = indexes
            .chunk_by(|a, b| a.0 == b.0)
            // NULLs are not unique, so a nullable index cannot name a row.
            .filter(|index| index.iter().all(|(_, column)| !nullable(column)))
            .find_map(|index| {
                index.iter().map(|(_, column)| position(column).map(|i| i as u32)).collect::<Option<Vec<u32>>>()
            });
        let Some(key) = key else {
            return read_only("The result has no primary or unique key to identify rows by.");
        };
        let unusable_key = key.iter().any(|&i| {
            (0..result.row_count()).any(|r| {
                !matches!(result.cell(r, i), Some(Cell::Text { truncated: false, .. }))
            })
        });
        if unusable_key {
            return read_only("The key is binary or too long, so rows can't be identified by it.");
        }

        let editable = columns
            .iter()
            .enumerate()
            .map(|(i, c)| {
                c.source.as_ref().is_some_and(|s| {
                    position(&s.column) == Some(i)
                        && described.iter().any(|(name, data_type, _, extra)| {
                            *name == s.column
                                && !BINARY_TYPES.contains(&data_type.as_str())
                                && !extra.contains("GENERATED")
                        })
                })
            })
            .collect();
        Ok(EditTarget::Editable { database, table, key, editable })
    }

    /// Applies all changes in one transaction, or none of them.
    pub async fn apply(&self, changes: Vec<RowChange>) -> Result<u32, CoreError> {
        let mut state = self.state.lock().await;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        let outcome = timeout(QUERY_TIMEOUT, transaction(conn, &changes)).await;
        match outcome {
            Ok(result) => result,
            Err(_) => {
                // Dropping the connection is the only safe state after a half-finished exchange.
                *state = None;
                Err(CoreError::ConnectionLost {
                    message: "timed out while writing. The changes may or may not have been applied; reconnect and check."
                        .into(),
                })
            }
        }
    }
}

async fn transaction(conn: &mut Conn, changes: &[RowChange]) -> Result<u32, CoreError> {
    ensure_no_transaction(conn).await?;
    // Strict mode makes the server refuse values it would otherwise cut or convert.
    for sql in [
        "SET @bamboo_sql_mode = @@sql_mode",
        "SET SESSION sql_mode = CONCAT(@@sql_mode, ',STRICT_ALL_TABLES'), innodb_lock_wait_timeout = 10",
        "START TRANSACTION",
    ] {
        conn.query_drop(sql).await.map_err(session_error)?;
    }
    let outcome = write(conn, changes).await;
    let end = if outcome.is_ok() { "COMMIT" } else { "ROLLBACK" };
    let ended = conn.query_drop(end).await.map_err(session_error);
    // The write's own error says more than a failed rollback; a failed commit is an error.
    let outcome = outcome.and_then(|applied| ended.map(|()| applied));
    // Restoring the mode is cosmetic: a broken connection will be replaced anyway.
    let _ = conn.query_drop("SET SESSION sql_mode = @bamboo_sql_mode").await;
    outcome
}

async fn write(conn: &mut Conn, changes: &[RowChange]) -> Result<u32, CoreError> {
    for change in changes {
        let (sql, params) = statement(change);
        conn.exec_drop(sql, params).await.map_err(session_error)?;
        // With CLIENT_FOUND_ROWS this counts matched rows, changed or not.
        if !matches!(change, RowChange::Insert { .. }) && conn.affected_rows() != 1 {
            return Err(CoreError::Conflict {
                message: "A row was changed or deleted since it was loaded. Nothing was written.".into(),
            });
        }
    }
    Ok(changes.len() as u32)
}

fn statement(change: &RowChange) -> (String, Params) {
    let mut params = Vec::new();
    let sql = render(change, |value| {
        params.push(value.map_or(Value::NULL, |v| Value::Bytes(v.as_bytes().to_vec())));
        "?".to_string()
    }, true);
    let params = if params.is_empty() { Params::Empty } else { Params::Positional(params) };
    (sql, params)
}

/// The SQL of a change, with `bind` standing in for each value.
/// `guarded` adds the conditions that detect other people's changes.
fn render(change: &RowChange, mut bind: impl FnMut(Option<&str>) -> String, guarded: bool) -> String {
    let name = |database: &str, table: &str| format!("{}.{}", quote(database), quote(table));
    match change {
        RowChange::Update { database, table, key, old, new } => {
            // Parameters are positional, so SET is bound before WHERE.
            let set: Vec<String> =
                new.iter().map(|v| format!("{} = {}", quote(&v.column), bind(v.value.as_deref()))).collect();
            let found = condition(key, old, &mut bind, guarded);
            format!("UPDATE {} SET {} WHERE {found}", name(database, table), set.join(", "))
        }
        RowChange::Insert { database, table, values } => {
            let columns: Vec<String> = values.iter().map(|v| quote(&v.column)).collect();
            let marks: Vec<String> = values.iter().map(|v| bind(v.value.as_deref())).collect();
            format!("INSERT INTO {} ({}) VALUES ({})", name(database, table), columns.join(", "), marks.join(", "))
        }
        RowChange::Delete { database, table, key, old } => {
            let found = condition(key, old, &mut bind, guarded);
            format!("DELETE FROM {} WHERE {found}", name(database, table))
        }
    }
}

fn condition(
    key: &[ColumnValue],
    old: &[ColumnValue],
    bind: &mut impl FnMut(Option<&str>) -> String,
    guarded: bool,
) -> String {
    // A change without a key must match nothing, not everything.
    if key.is_empty() {
        return "FALSE".to_string();
    }
    // Uses the index; the exact comparisons below settle precision and collation.
    let mut parts: Vec<String> =
        key.iter().map(|k| format!("{} = {}", quote(&k.column), bind(k.value.as_deref()))).collect();
    if guarded {
        for o in key.iter().chain(old) {
            parts.push(format!(
                "CAST(CAST({} AS CHAR) AS BINARY) <=> CAST({} AS BINARY)",
                quote(&o.column),
                bind(o.value.as_deref())
            ));
        }
    }
    parts.join(" AND ")
}

/// The changes as readable SQL, to review before applying.
#[uniffi::export]
pub fn preview_sql(changes: Vec<RowChange>) -> Vec<String> {
    let literal = |value: Option<&str>| match value {
        None => "NULL".to_string(),
        Some(v) => format!("'{}'", v.replace('\\', "\\\\").replace('\'', "\\'")),
    };
    changes.iter().map(|c| format!("{};", render(c, literal, false))).collect()
}
