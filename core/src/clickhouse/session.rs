//! Reading a ClickHouse server over its HTTP interface.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use reqwest::Client;
use serde_json::Value;
use tokio::sync::Notify;
use tokio::time::timeout;

use super::reads;
use crate::CoreError;
use crate::http::{self, Route};
use crate::mariadb::{Cell, ResultColumn};
use crate::tunnel::TunnelConfig;

/// Has the server stop a query whose connection closes.
const STOPS_ON_CLOSE: &str = "cancel_http_readonly_queries_on_client_close";
const KILL_TIMEOUT: Duration = Duration::from_secs(10);
/// Bytes read of an answer.
const ANSWER: usize = 20 * 1_048_576;
const ROWS: usize = 10_000;
/// Characters of one value.
const CELL: usize = 65_536;
/// Seconds and rows a statement is held to, unless the account's own limits are tighter.
const SECONDS: u64 = 300;
const RESULT_ROWS: u64 = 10_001;
/// The server refuses two statements running under one id, whichever session sends them.
static IDS: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, uniffi::Record)]
pub struct ClickHouseConfig {
    pub host: String,
    pub port: u16,
    pub user: Option<String>,
    pub password: Option<String>,
    pub database: Option<String>,
    pub tls: bool,
    pub tunnel: Option<TunnelConfig>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ChTable {
    pub database: String,
    pub name: String,
    pub engine: String,
    /// Unknown for views and the like.
    pub rows: Option<u64>,
    pub bytes: Option<u64>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ChColumn {
    pub name: String,
    pub kind: String,
    /// Part of the sorting key.
    pub key: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ChAnswer {
    pub columns: Vec<ResultColumn>,
    pub rows: Vec<Vec<Cell>>,
    /// There was more than the limit.
    pub capped: bool,
    pub elapsed_ms: u64,
    pub rows_read: u64,
    pub bytes_read: u64,
}

#[derive(uniffi::Object)]
pub struct ClickHouseSession {
    client: Client,
    route: Route,
    database: String,
    /// Given with every statement. Empty when the account's profile refuses writes and any setting.
    settings: Vec<(&'static str, String)>,
    confined: bool,
    version: String,
    running: Mutex<HashMap<String, Arc<Notify>>>,
}

#[uniffi::export(async_runtime = "tokio")]
impl ClickHouseSession {
    #[uniffi::constructor]
    pub async fn connect(config: ClickHouseConfig) -> Result<Arc<Self>, CoreError> {
        let (mut builder, route) = http::open(&config.host, config.port, config.tls, &config.tunnel).await?;
        // The server's own limit, with room for the answer to travel.
        builder = builder.timeout(Duration::from_secs(330));
        let user = config.user.as_deref().filter(|u| !u.is_empty()).unwrap_or("default");
        let password = config.password.as_deref().unwrap_or_default();
        builder = builder.default_headers(http::secret_headers(&[
            ("x-clickhouse-user", user),
            ("x-clickhouse-key", password),
        ])?);
        let mut session = Self {
            client: builder.build().map_err(|e| database(e.to_string()))?,
            route,
            database: config.database.filter(|d| !d.is_empty()).unwrap_or_else(|| "default".into()),
            settings: Vec::new(),
            confined: true,
            version: String::new(),
            running: Mutex::default(),
        };
        session.restrict().await?;
        Ok(Arc::new(session))
    }

    /// Whether statements are held to `readonly=1`, which keeps them from reaching other servers.
    pub fn confined(&self) -> bool {
        self.confined
    }

    pub fn version(&self) -> String {
        self.version.clone()
    }

    pub async fn tables(&self) -> Result<Vec<ChTable>, CoreError> {
        let sql = "SELECT database, name, engine, total_rows, total_bytes FROM system.tables \
                   WHERE database NOT IN ('system', 'information_schema', 'INFORMATION_SCHEMA') \
                   ORDER BY database, name";
        let answer = self.send(sql, &[], None).await?;
        Ok(answer
            .rows
            .iter()
            .map(|row| ChTable {
                database: text(row, 0),
                name: text(row, 1),
                engine: text(row, 2),
                rows: text(row, 3).parse().ok(),
                bytes: text(row, 4).parse().ok(),
            })
            .collect())
    }

    pub async fn columns(&self, database: String, table: String) -> Result<Vec<ChColumn>, CoreError> {
        let sql = "SELECT name, type, is_in_sorting_key FROM system.columns \
                   WHERE database = {db:String} AND table = {t:String} ORDER BY position";
        let answer = self.send(sql, &[("param_db", &database), ("param_t", &table)], None).await?;
        Ok(answer
            .rows
            .iter()
            .map(|row| ChColumn { name: text(row, 0), kind: text(row, 1), key: text(row, 2) == "1" })
            .collect())
    }

    /// One statement that reads. `id` names it to `cancel`.
    pub async fn query(&self, sql: String, id: String) -> Result<ChAnswer, CoreError> {
        if !reads(&sql) {
            return Err(CoreError::InvalidInput {
                message: "BambooTable only reads ClickHouse: SELECT, WITH, SHOW, DESCRIBE, EXPLAIN or EXISTS".into(),
            });
        }
        let stop = self.stop(&id);
        // The server wants ids of its own never to repeat while running.
        let unique = format!("{id}-{}", IDS.fetch_add(1, Ordering::Relaxed));
        let answer = tokio::select! {
            answer = self.send(&sql, &[], Some(&unique)) => answer,
            _ = stop.notified() => {
                // Closing the connection does not stop it for every account.
                let kill = "KILL QUERY WHERE query_id = {id:String} ASYNC";
                let killed = timeout(KILL_TIMEOUT, self.send(kill, &[("param_id", &unique)], None)).await;
                let closing_stops = self.settings.iter().any(|(name, _)| *name == STOPS_ON_CLOSE);
                Err(stopped(killed.unwrap_or(Err(CoreError::Timeout)).map(|_| ()), closing_stops))
            }
        };
        self.running.lock().unwrap().remove(&id);
        answer
    }

    /// Also works just before the statement of that id has started.
    pub fn cancel(&self, id: String) {
        self.stop(&id).notify_one();
    }
}

/// What to say of a query given up on. Its connection is closed by then, which is enough for some servers.
pub(super) fn stopped(killed: Result<(), CoreError>, closing_stops: bool) -> CoreError {
    match killed {
        Err(error) if !closing_stops => database(format!("The query may still be running on the server: {error}")),
        _ => database("Cancelled".into()),
    }
}

impl ClickHouseSession {
    /// Finds the server's version and the settings that keep this account to reading, within limits.
    async fn restrict(&mut self) -> Result<(), CoreError> {
        let hello = "SELECT version(), getSetting('readonly'), getSetting('max_execution_time'), \
                     getSetting('max_result_rows')";
        let answer = self.send(hello, &[], None).await?;
        let found = |answer: &ChAnswer, column| answer.rows.first().map_or_else(String::new, |row| text(row, column));
        self.version = found(&answer, 0);
        let readonly = found(&answer, 1);
        // At 1 no setting can be changed.
        if readonly == "1" {
            return Ok(());
        }
        let looser = |column, limit: u64| {
            let current: f64 = found(&answer, column).parse().unwrap_or(0.0);
            current == 0.0 || current > limit as f64
        };
        let mut settings = vec![
            // So that giving up on an answer stops the work.
            (STOPS_ON_CLOSE, "1".to_string()),
            ("result_overflow_mode", "break".into()),
            ("output_format_json_quote_64bit_integers", "1".into()),
            ("output_format_json_quote_denormals", "1".into()),
        ];
        if looser(2, SECONDS) {
            settings.push(("max_execution_time", SECONDS.to_string()));
        }
        if looser(3, RESULT_ROWS) {
            settings.push(("max_result_rows", RESULT_ROWS.to_string()));
        }
        // At 2 it cannot be tightened, and the account's own rules hold.
        if readonly == "0" {
            settings.push(("readonly", "1".into()));
        }
        self.settings = settings;
        let answer = loop {
            match self.send(hello, &[], None).await {
                // The profile forbids changing one of them: do without it, never without `readonly`.
                Err(CoreError::Database { message })
                    if message.contains("(READONLY)") || message.contains("(SETTING_CONSTRAINT_VIOLATION)") =>
                {
                    let refused = self.settings.iter().position(|(name, _)| *name != "readonly" && message.contains(name));
                    let Some(refused) = refused else { return Err(database(message)) };
                    self.settings.remove(refused);
                }
                other => break other?,
            }
        };
        // Never go on if the server would let a statement write.
        if found(&answer, 1) == "0" {
            return Err(database("The server did not accept read-only mode".into()));
        }
        self.confined = found(&answer, 1) == "1";
        Ok(())
    }

    fn stop(&self, id: &str) -> Arc<Notify> {
        self.running.lock().unwrap().entry(id.to_string()).or_default().clone()
    }

    async fn send(&self, sql: &str, extra: &[(&str, &str)], id: Option<&str>) -> Result<ChAnswer, CoreError> {
        let mut parameters = vec![("database", self.database.as_str()), ("default_format", "JSONCompact")];
        parameters.extend(self.settings.iter().map(|(name, value)| (*name, value.as_str())));
        parameters.extend_from_slice(extra);
        if let Some(id) = id {
            parameters.push(("query_id", id));
        }
        let url = reqwest::Url::parse_with_params(&format!("{}/", self.route.base), &parameters)
            .map_err(|e| database(e.to_string()))?;
        let request = self.client.post(url).body(sql.to_string());
        let (status, bytes, cut) = http::send(request, ANSWER).await?;
        if status != 200 {
            let message = String::from_utf8_lossy(&bytes).trim().to_string();
            return Err(match status {
                401 | 403 => CoreError::Auth { message },
                _ if message.contains("AUTHENTICATION_FAILED") => CoreError::Auth { message },
                _ if message.is_empty() => database(format!("The server answered {status}")),
                _ => database(message),
            });
        }
        if !cut {
            return answer(&bytes);
        }
        let too_long = || database("The answer is over 20 MB. Ask for fewer rows or columns.".into());
        let mut answer = answer(&whole_rows(bytes).ok_or_else(too_long)?)?;
        if answer.rows.is_empty() || answer.columns.first().is_some_and(|c| c.name == "output") {
            return Err(too_long());
        }
        answer.capped = true;
        Ok(answer)
    }
}

/// A `JSONCompact` answer cut short, closed after its last whole row. Each row is on a line of its own.
fn whole_rows(mut bytes: Vec<u8>) -> Option<Vec<u8>> {
    bytes.truncate(bytes.iter().rposition(|b| *b == b'\n')?);
    if bytes.last() == Some(&b',') {
        bytes.pop();
    }
    bytes.extend_from_slice(b"\n]}");
    Some(bytes)
}

fn answer(bytes: &[u8]) -> Result<ChAnswer, CoreError> {
    let parsed: Option<Value> = serde_json::from_slice(bytes).ok();
    // Other JSON formats also have `meta`, with rows of another shape.
    let compact = |p: &&Value| {
        let width = p["meta"].as_array().map(Vec::len);
        let mut rows = p["data"].as_array().into_iter().flatten();
        width.is_some() && rows.all(|row| row.as_array().map(Vec::len) == width)
    };
    let Some(parsed) = parsed.as_ref().filter(compact) else {
        let text = String::from_utf8_lossy(bytes);
        // A failure after the answer has begun comes inside it.
        if let Some(at) = text.find("Code: ").filter(|at| text[*at..].contains("DB::Exception")) {
            return Err(database(text[at..].trim().to_string()));
        }
        // The statement asked for a format of its own.
        let mut rows: Vec<Vec<Cell>> = text.lines().take(ROWS + 1).map(|l| vec![cell_of(l.to_string())]).collect();
        let capped = rows.len() > ROWS;
        rows.truncate(ROWS);
        let columns = vec![ResultColumn { name: "output".into(), type_name: "String".into(), source: None }];
        return Ok(ChAnswer { columns, rows, capped, elapsed_ms: 0, rows_read: 0, bytes_read: 0 });
    };
    if let Some(message) = parsed["exception"].as_str() {
        return Err(database(message.to_string()));
    }
    let named = |value: &Value| value.as_str().unwrap_or_default().to_string();
    let columns = parsed["meta"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|m| ResultColumn { name: named(&m["name"]), type_name: named(&m["type"]), source: None })
        .collect();
    let data = parsed["data"].as_array().map(Vec::as_slice).unwrap_or_default();
    let rows = data
        .iter()
        .take(ROWS)
        .map(|row| {
            row.as_array()
                .into_iter()
                .flatten()
                .map(|value| match value {
                    Value::Null => Cell::Null,
                    Value::String(text) => cell_of(text.clone()),
                    other => cell_of(other.to_string()),
                })
                .collect()
        })
        .collect();
    let statistics = &parsed["statistics"];
    let counted = |value: &Value| value.as_u64().or_else(|| value.as_str()?.parse().ok()).unwrap_or(0);
    Ok(ChAnswer {
        columns,
        rows,
        capped: data.len() > ROWS,
        elapsed_ms: (statistics["elapsed"].as_f64().unwrap_or(0.0) * 1000.0) as u64,
        rows_read: counted(&statistics["rows_read"]),
        bytes_read: counted(&statistics["bytes_read"]),
    })
}

fn cell_of(mut value: String) -> Cell {
    let end = value.char_indices().nth(CELL).map(|(end, _)| end);
    if let Some(end) = end {
        value.truncate(end);
    }
    Cell::Text { value, truncated: end.is_some() }
}

fn text(row: &[Cell], column: usize) -> String {
    match row.get(column) {
        Some(Cell::Text { value, .. }) => value.clone(),
        _ => String::new(),
    }
}

fn database(message: String) -> CoreError {
    CoreError::Database { message }
}

#[cfg(test)]
mod answer_tests {
    #[test]
    fn a_failure_after_the_rows_began_is_an_error() {
        let broken = b"{\"meta\":[{\"name\":\"n\",\"type\":\"UInt8\"}],\"data\":[[1],\nCode: 395. DB::Exception: late. (X)";
        let failed = super::answer(broken).unwrap_err();
        assert!(failed.to_string().contains("late"), "{failed}");
    }
}
