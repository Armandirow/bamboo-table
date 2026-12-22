use std::sync::Arc;
use std::time::Instant;

use mysql_async::prelude::Queryable;
use mysql_async::{Conn, Row};
use tokio::time::timeout;

use super::session::{MariaSession, QUERY_TIMEOUT, State, closed, give_up, session_error};
use super::statements::{holds_transaction, split_statements};
use super::value::{Cell, ResultColumn, cell, column};
use crate::CoreError;

const ROW_CAP: usize = 10_000;
pub(crate) const PAGE_SIZE: u64 = 500;

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum Access {
    ReadOnly,
    ReadWrite,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Sort {
    pub column: String,
    pub descending: bool,
}

/// A finished result, held in the core and read in pages.
#[derive(uniffi::Object)]
pub struct ResultSet {
    pub(crate) columns: Vec<ResultColumn>,
    rows: Vec<Vec<Cell>>,
    capped: bool,
    affected_rows: u64,
    elapsed_ms: u64,
}

#[uniffi::export]
impl ResultSet {
    pub fn columns(&self) -> Vec<ResultColumn> {
        self.columns.clone()
    }

    pub fn row_count(&self) -> u64 {
        self.rows.len() as u64
    }

    pub fn rows(&self, offset: u64, limit: u64) -> Vec<Vec<Cell>> {
        self.rows.iter().skip(offset as usize).take(limit as usize).cloned().collect()
    }

    /// True when rows past the limit were thrown away.
    pub fn capped(&self) -> bool {
        self.capped
    }

    pub fn affected_rows(&self) -> u64 {
        self.affected_rows
    }

    pub fn elapsed_ms(&self) -> u64 {
        self.elapsed_ms
    }
}

impl ResultSet {
    pub(crate) fn cell(&self, row: u64, column: u32) -> Option<&Cell> {
        self.rows.get(row as usize)?.get(column as usize)
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl MariaSession {
    /// Runs exactly one statement.
    pub async fn run(&self, sql: String, access: Access) -> Result<Arc<ResultSet>, CoreError> {
        single_statement(&sql)?;
        if holds_transaction(&sql) {
            return Err(CoreError::InvalidInput {
                message: "Each statement runs on its own here: transactions and table locks aren't supported yet."
                    .into(),
            });
        }
        let mut state = self.state.lock().await;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        match access {
            Access::ReadWrite => collect(conn, &sql).await,
            Access::ReadOnly => read_only(conn, &sql).await,
        }
    }

    /// How many rows `browse` would page through. The server gives up after 20 s,
    /// before we would have to drop the connection.
    pub async fn count(&self, database: String, table: String, filter: Option<String>) -> Result<u64, CoreError> {
        let sql = format!("SELECT COUNT(*) FROM {}", from_where(&database, &table, filter));
        single_statement(&sql)?;
        let mut state = self.state.lock().await;
        prepare_alone(&mut state, &sql).await?;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        let result = read_only(conn, &format!("SET STATEMENT max_statement_time = 20 FOR {sql}")).await?;
        match result.cell(0, 0) {
            Some(Cell::Text { value, .. }) => value.parse().ok(),
            _ => None,
        }
        .ok_or_else(|| CoreError::Database { message: "The server did not say how many rows there are.".into() })
    }

    /// One page of a table. `filter` is what would follow `WHERE`.
    pub async fn browse(
        &self,
        database: String,
        table: String,
        filter: Option<String>,
        sort: Option<Sort>,
        offset: u64,
    ) -> Result<Arc<ResultSet>, CoreError> {
        // Ordering by the primary key as well keeps pages from overlapping.
        let keys: Vec<String> = self
            .catalogue(
                "SELECT COLUMN_NAME FROM information_schema.STATISTICS \
                 WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? AND INDEX_NAME = 'PRIMARY' ORDER BY SEQ_IN_INDEX",
                (&database, &table),
            )
            .await?;
        let mut sql = format!("SELECT * FROM {}", from_where(&database, &table, filter));
        let mut order: Vec<String> = sort
            .iter()
            .map(|s| format!("{} {}", quote(&s.column), if s.descending { "DESC" } else { "ASC" }))
            .collect();
        order.extend(keys.iter().filter(|k| sort.as_ref().is_none_or(|s| s.column != **k)).map(|k| quote(k)));
        if !order.is_empty() {
            sql.push_str(&format!(" ORDER BY {}", order.join(", ")));
        }
        sql.push_str(&format!(" LIMIT {PAGE_SIZE} OFFSET {offset}"));
        single_statement(&sql)?;

        let mut state = self.state.lock().await;
        prepare_alone(&mut state, &sql).await?;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        read_only(conn, &sql).await
    }

    /// Stops the statement that is running, if any.
    pub async fn cancel(&self) -> Result<(), CoreError> {
        let kill = async {
            let mut other = Conn::new(self.opts.clone()).await?;
            other.query_drop(format!("KILL QUERY {}", self.thread_id)).await?;
            other.disconnect().await
        };
        timeout(QUERY_TIMEOUT, kill)
            .await
            .map_err(|_| CoreError::Timeout)?
            .map_err(session_error)
    }
}

fn single_statement(sql: &str) -> Result<(), CoreError> {
    match split_statements(sql.to_string()).len() {
        1 => Ok(()),
        0 => Err(CoreError::InvalidInput { message: "Nothing to run".into() }),
        _ => Err(CoreError::InvalidInput { message: "Run one statement at a time".into() }),
    }
}

/// `table [WHERE filter]`.
fn from_where(database: &str, table: &str, filter: Option<String>) -> String {
    let table = format!("{}.{}", quote(database), quote(table));
    match filter.filter(|f| !f.trim().is_empty()) {
        // The newlines keep a trailing comment from swallowing the rest.
        Some(filter) => format!("{table} WHERE (\n{filter}\n)"),
        None => table,
    }
}

/// The server refuses to prepare more than one statement: a second guard on the filter.
async fn prepare_alone(state: &mut Option<State>, sql: &str) -> Result<(), CoreError> {
    let prepare = async {
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        let prepared = conn.prep(sql).await.map_err(session_error)?;
        conn.close(prepared).await.map_err(session_error)
    };
    let prepared = timeout(QUERY_TIMEOUT, prepare).await;
    prepared.unwrap_or_else(|_| Err(give_up(state)))
}

pub(crate) fn quote(identifier: &str) -> String {
    format!("`{}`", identifier.replace('`', "``"))
}

/// `START TRANSACTION` would silently commit one that is already open.
pub(crate) async fn ensure_no_transaction(conn: &mut Conn) -> Result<(), CoreError> {
    let open: Option<u8> = conn.query_first("SELECT @@in_transaction").await.map_err(session_error)?;
    if open == Some(1) {
        return Err(CoreError::Database {
            message: "A transaction is open on this connection. Run COMMIT or ROLLBACK in the query view first.".into(),
        });
    }
    Ok(())
}

async fn read_only(conn: &mut Conn, sql: &str) -> Result<Arc<ResultSet>, CoreError> {
    ensure_no_transaction(conn).await?;
    conn.query_drop("START TRANSACTION READ ONLY").await.map_err(session_error)?;
    let result = collect(conn, sql).await;
    let ended = conn.query_drop("ROLLBACK").await.map_err(session_error);
    let result = result?;
    ended?;
    Ok(result)
}

async fn collect(conn: &mut Conn, sql: &str) -> Result<Arc<ResultSet>, CoreError> {
    let start = Instant::now();
    let mut result = conn.query_iter(sql).await.map_err(session_error)?;
    let columns = result.columns().unwrap_or_default();
    let affected_rows = result.affected_rows();
    let mut rows = Vec::new();
    let mut capped = false;
    // Read to the end even past the cap, or the connection is left mid-result.
    while let Some(row) = result.next().await.map_err(session_error)? {
        if rows.len() == ROW_CAP {
            capped = true;
            continue;
        }
        rows.push(cells(row, &columns));
    }
    result.drop_result().await.map_err(session_error)?;
    Ok(Arc::new(ResultSet {
        columns: columns.iter().map(column).collect(),
        rows,
        capped,
        affected_rows,
        elapsed_ms: start.elapsed().as_millis() as u64,
    }))
}

fn cells(row: Row, columns: &[mysql_async::Column]) -> Vec<Cell> {
    row.unwrap().into_iter().zip(columns).map(|(value, c)| cell(value, c)).collect()
}
