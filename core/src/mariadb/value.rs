use mysql_async::consts::ColumnType;
use mysql_async::{Column, Value};

const TEXT_LIMIT: usize = 10_000;
/// The character set MariaDB reports for bytes that are not text.
const BINARY_CHARSET: u16 = 63;

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum Cell {
    Null,
    /// The server's own text for the value. `truncated` values must never be written back.
    Text { value: String, truncated: bool },
    Binary { bytes: u64 },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ColumnSource {
    pub database: String,
    pub table: String,
    /// The name the query gave the table.
    pub alias: String,
    pub column: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ResultColumn {
    pub name: String,
    pub type_name: String,
    /// Absent for expressions.
    pub source: Option<ColumnSource>,
}

pub(crate) fn column(column: &Column) -> ResultColumn {
    let (table, name) = (column.org_table_str(), column.org_name_str());
    ResultColumn {
        name: column.name_str().into_owned(),
        type_name: format!("{:?}", column.column_type())
            .trim_start_matches("MYSQL_TYPE_")
            .to_lowercase(),
        source: (!table.is_empty() && !name.is_empty()).then(|| ColumnSource {
            database: column.schema_str().into_owned(),
            table: table.into_owned(),
            alias: column.table_str().into_owned(),
            column: name.into_owned(),
        }),
    }
}

fn is_binary(column: &Column) -> bool {
    use ColumnType::*;
    match column.column_type() {
        MYSQL_TYPE_BIT | MYSQL_TYPE_GEOMETRY => true,
        MYSQL_TYPE_TINY_BLOB | MYSQL_TYPE_MEDIUM_BLOB | MYSQL_TYPE_LONG_BLOB | MYSQL_TYPE_BLOB
        | MYSQL_TYPE_STRING | MYSQL_TYPE_VAR_STRING | MYSQL_TYPE_VARCHAR => column.character_set() == BINARY_CHARSET,
        _ => false,
    }
}

/// Converts a text protocol value.
pub(crate) fn cell(value: Value, column: &Column) -> Cell {
    let bytes = match value {
        Value::NULL => return Cell::Null,
        Value::Bytes(bytes) => bytes,
        // The text protocol sends nothing else.
        other => return Cell::Text { value: other.as_sql(true), truncated: false },
    };
    if is_binary(column) {
        return Cell::Binary { bytes: bytes.len() as u64 };
    }
    match String::from_utf8(bytes) {
        Err(e) => Cell::Binary { bytes: e.as_bytes().len() as u64 },
        Ok(mut value) => {
            let cut = value.char_indices().nth(TEXT_LIMIT).map(|(i, _)| i);
            if let Some(cut) = cut {
                value.truncate(cut);
            }
            Cell::Text { value, truncated: cut.is_some() }
        }
    }
}
