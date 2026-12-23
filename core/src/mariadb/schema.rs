use mysql_async::prelude::{FromRow, Queryable};
use mysql_async::Params;
use tokio::time::timeout;

use super::session::{MariaSession, QUERY_TIMEOUT, closed, session_error, give_up};
use crate::CoreError;

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum TableKind {
    Table,
    View,
}

#[derive(Debug, uniffi::Record)]
pub struct TableInfo {
    pub name: String,
    pub kind: TableKind,
    pub engine: Option<String>,
    pub approx_rows: Option<u64>,
}

#[derive(Debug, uniffi::Record)]
pub struct ColumnInfo {
    pub name: String,
    pub type_name: String,
    pub nullable: bool,
    pub default: Option<String>,
    pub extra: String,
}

#[derive(Debug, uniffi::Record)]
pub struct IndexInfo {
    pub name: String,
    pub columns: Vec<String>,
    pub unique: bool,
    pub primary: bool,
}

#[derive(Debug, uniffi::Record)]
pub struct TableStructure {
    pub columns: Vec<ColumnInfo>,
    pub indexes: Vec<IndexInfo>,
}

#[derive(Debug, uniffi::Record)]
pub struct TableColumns {
    pub table: String,
    pub columns: Vec<String>,
}

impl MariaSession {
    /// Runs one of the core's own catalogue queries.
    pub(crate) async fn catalogue<T>(&self, sql: &str, params: impl Into<Params> + Send) -> Result<Vec<T>, CoreError>
    where
        T: FromRow + Send + 'static,
    {
        let mut state = self.state.lock().await;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        match timeout(QUERY_TIMEOUT, conn.exec(sql, params.into())).await {
            Ok(rows) => rows.map_err(session_error),
            Err(_) => Err(give_up(&mut state)),
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl MariaSession {
    pub async fn databases(&self) -> Result<Vec<String>, CoreError> {
        self.catalogue("SELECT SCHEMA_NAME FROM information_schema.SCHEMATA ORDER BY SCHEMA_NAME", ())
            .await
    }

    pub async fn tables(&self, database: String) -> Result<Vec<TableInfo>, CoreError> {
        let rows: Vec<(String, String, Option<String>, Option<u64>)> = self
            .catalogue(
                "SELECT TABLE_NAME, TABLE_TYPE, ENGINE, TABLE_ROWS FROM information_schema.TABLES \
                 WHERE TABLE_SCHEMA = ? ORDER BY TABLE_NAME",
                (database,),
            )
            .await?;
        Ok(rows
            .into_iter()
            .map(|(name, kind, engine, approx_rows)| TableInfo {
                name,
                kind: if kind.ends_with("VIEW") { TableKind::View } else { TableKind::Table },
                engine,
                approx_rows,
            })
            .collect())
    }

    /// The column names of every table and view, for completion.
    pub async fn columns(&self, database: String) -> Result<Vec<TableColumns>, CoreError> {
        let rows: Vec<(String, String)> = self
            .catalogue(
                "SELECT TABLE_NAME, COLUMN_NAME FROM information_schema.COLUMNS \
                 WHERE TABLE_SCHEMA = ? ORDER BY TABLE_NAME, ORDINAL_POSITION",
                (database,),
            )
            .await?;
        let mut tables: Vec<TableColumns> = Vec::new();
        for (table, column) in rows {
            match tables.last_mut() {
                Some(last) if last.table == table => last.columns.push(column),
                _ => tables.push(TableColumns { table, columns: vec![column] }),
            }
        }
        Ok(tables)
    }

    pub async fn structure(&self, database: String, table: String) -> Result<TableStructure, CoreError> {
        let columns: Vec<(String, String, String, Option<String>, String)> = self
            .catalogue(
                "SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT, EXTRA \
                 FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? \
                 ORDER BY ORDINAL_POSITION",
                (&database, &table),
            )
            .await?;
        let parts: Vec<(String, u8, Option<String>)> = self
            .catalogue(
                "SELECT INDEX_NAME, NON_UNIQUE, COLUMN_NAME FROM information_schema.STATISTICS \
                 WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? \
                 ORDER BY INDEX_NAME <> 'PRIMARY', INDEX_NAME, SEQ_IN_INDEX",
                (&database, &table),
            )
            .await?;

        let mut indexes: Vec<IndexInfo> = Vec::new();
        for (name, non_unique, column) in parts {
            if indexes.last().is_none_or(|i| i.name != name) {
                indexes.push(IndexInfo {
                    primary: name == "PRIMARY",
                    unique: non_unique == 0,
                    columns: Vec::new(),
                    name,
                });
            }
            if let (Some(index), Some(column)) = (indexes.last_mut(), column) {
                index.columns.push(column);
            }
        }
        Ok(TableStructure {
            columns: columns
                .into_iter()
                .map(|(name, type_name, nullable, default, extra)| ColumnInfo {
                    name,
                    type_name,
                    nullable: nullable == "YES",
                    // MariaDB reports "no default" for nullable columns as the text NULL.
                    default: default.filter(|d| d != "NULL"),
                    extra,
                })
                .collect(),
            indexes,
        })
    }
}
