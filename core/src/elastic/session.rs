//! Reading an Elasticsearch server over HTTP.

use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant};

use reqwest::header::{AUTHORIZATION, CONTENT_TYPE, HeaderValue};
use reqwest::{Client, Method, redirect};
use serde_json::{Value, json};

use super::allowed;
use crate::CoreError;
use crate::tunnel::{Tunnel, TunnelConfig, open_tunnel};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
/// Bytes read of an answer.
const ANSWER: usize = 5 * 1_048_576;
/// Bytes read of the app's own lists, which must be whole to be understood.
const LIST: usize = 20 * 1_048_576;
/// Hits on a page.
const PAGE: u64 = 50;
const COLUMNS: usize = 40;
/// Characters of one cell.
const CELL: usize = 4000;

#[derive(Clone, uniffi::Record)]
pub struct ElasticConfig {
    pub host: String,
    pub port: u16,
    /// Without a user, the password is an API key.
    pub user: Option<String>,
    pub password: Option<String>,
    pub tls: bool,
    pub tunnel: Option<TunnelConfig>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EsIndex {
    pub name: String,
    pub health: String,
    pub docs: u64,
    pub bytes: u64,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EsField {
    pub name: String,
    pub kind: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EsHit {
    pub id: String,
    /// One per column; None where the document has no such field.
    pub cells: Vec<Option<String>>,
    /// The whole document, indented.
    pub source: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EsSearch {
    pub columns: Vec<String>,
    pub hits: Vec<EsHit>,
    pub total: u64,
    /// The server stopped counting: there are at least `total`.
    pub at_least: bool,
    pub took_ms: u64,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EsResponse {
    pub status: u16,
    pub body: String,
    pub cut: bool,
    pub took_ms: u64,
}

#[derive(uniffi::Object)]
pub struct ElasticSession {
    client: Client,
    base: String,
    version: String,
    _tunnel: Option<Arc<Tunnel>>,
}

#[uniffi::export(async_runtime = "tokio")]
impl ElasticSession {
    #[uniffi::constructor]
    pub async fn connect(config: ElasticConfig) -> Result<Arc<Self>, CoreError> {
        let tunnel = match &config.tunnel {
            Some(cfg) => Some(open_tunnel(cfg, &config.host, config.port).await?),
            None => None,
        };
        let name = config.host.trim().to_string();
        let mut builder = Client::builder()
            .connect_timeout(CONNECT_TIMEOUT)
            .timeout(REQUEST_TIMEOUT)
            // A redirect could take the password elsewhere.
            .redirect(redirect::Policy::none())
            .no_proxy();
        // IPv6 addresses go in brackets in a URL.
        let shown = if name.contains(':') { format!("[{name}]") } else { name.clone() };
        let (host, port) = match &tunnel {
            None => (shown, config.port),
            // Keeping the server's name lets TLS check it through the tunnel.
            Some(t) if config.tls && name.parse::<IpAddr>().is_err() => {
                builder = builder.resolve(&name, SocketAddr::from(([127, 0, 0, 1], 0)));
                (shown, t.local_port())
            }
            Some(t) => ("127.0.0.1".to_string(), t.local_port()),
        };
        if let Some(secret) = config.password.as_deref().filter(|p| !p.is_empty()) {
            let value = match config.user.as_deref().filter(|u| !u.is_empty()) {
                Some(user) => format!("Basic {}", base64(format!("{user}:{secret}").as_bytes())),
                None => format!("ApiKey {secret}"),
            };
            let mut value = HeaderValue::from_str(&value)
                .map_err(|_| CoreError::InvalidInput { message: "The password or API key is not valid".into() })?;
            value.set_sensitive(true);
            builder = builder.default_headers([(AUTHORIZATION, value)].into_iter().collect());
        }
        let client = builder.build().map_err(|e| database(e.to_string()))?;
        let scheme = if config.tls { "https" } else { "http" };
        let mut session =
            Self { client, base: format!("{scheme}://{host}:{port}"), version: String::new(), _tunnel: tunnel };
        let root = session.json(Method::GET, "", None).await?;
        session.version = root["version"]["number"].as_str().unwrap_or("unknown").to_string();
        Ok(Arc::new(session))
    }

    pub fn version(&self) -> String {
        self.version.clone()
    }

    /// green, yellow or red.
    pub async fn health(&self) -> Result<String, CoreError> {
        let health = self.json(Method::GET, "_cluster/health", None).await?;
        Ok(health["status"].as_str().unwrap_or("unknown").to_string())
    }

    /// By name.
    pub async fn indices(&self) -> Result<Vec<EsIndex>, CoreError> {
        let path = "_cat/indices?format=json&bytes=b&h=index,health,docs.count,store.size";
        let listed = self.json(Method::GET, path, None).await?;
        let mut all: Vec<EsIndex> = listed
            .as_array()
            .into_iter()
            .flatten()
            .map(|row| {
                let text = |key: &str| row[key].as_str().unwrap_or_default().to_string();
                EsIndex {
                    name: text("index"),
                    health: text("health"),
                    docs: text("docs.count").parse().unwrap_or(0),
                    bytes: text("store.size").parse().unwrap_or(0),
                }
            })
            .collect();
        all.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(all)
    }

    /// The mapped fields, by name, with nested ones as `a.b`.
    pub async fn fields(&self, index: String) -> Result<Vec<EsField>, CoreError> {
        let path = format!("{}/_mapping", segment(&index)?);
        let mapping = self.json(Method::GET, &path, None).await?;
        let mut found = std::collections::BTreeMap::new();
        for one in mapping.as_object().into_iter().flat_map(|m| m.values()) {
            collect(&one["mappings"]["properties"], "", &mut found);
        }
        Ok(found.into_iter().map(|(name, kind)| EsField { name, kind }).collect())
    }

    /// A page of 50 hits for a Lucene query; all documents when it is empty.
    pub async fn search(&self, index: String, query: String, from: u64) -> Result<EsSearch, CoreError> {
        let query = match query.trim() {
            "" => json!({ "match_all": {} }),
            text => json!({ "query_string": { "query": text } }),
        };
        let body = json!({ "from": from, "size": PAGE, "timeout": "20s", "query": query });
        let path = format!("{}/_search", segment(&index)?);
        let answer = self.json(Method::POST, &path, Some(body.to_string())).await?;

        let found = answer["hits"]["hits"].as_array().cloned().unwrap_or_default();
        let mut columns: Vec<String> = Vec::new();
        for key in found.iter().filter_map(|h| h["_source"].as_object()).flat_map(|s| s.keys()) {
            if columns.len() < COLUMNS && !columns.contains(key) {
                columns.push(key.clone());
            }
        }
        let hits = found
            .iter()
            .map(|hit| EsHit {
                id: hit["_id"].as_str().unwrap_or_default().to_string(),
                cells: columns.iter().map(|c| hit["_source"].get(c).map(cell)).collect(),
                source: serde_json::to_string_pretty(&hit["_source"]).unwrap_or_default(),
            })
            .collect();
        Ok(EsSearch {
            columns,
            hits,
            total: answer["hits"]["total"]["value"].as_u64().unwrap_or(0),
            at_least: answer["hits"]["total"]["relation"] == "gte",
            took_ms: answer["took"].as_u64().unwrap_or(0),
        })
    }

    /// A request typed by hand. Only reads are sent; the server's refusals come back as answers.
    pub async fn request(&self, method: String, path: String, body: String) -> Result<EsResponse, CoreError> {
        let path = path.trim().trim_start_matches('/');
        let (route, query) = path.split_once('?').unwrap_or((path, ""));
        // Scrolling keeps state on the server.
        let scrolls = query.split('&').any(|p| p.split('=').next() == Some("scroll") || p.contains('%'));
        if !allowed(&method, route) || scrolls {
            return Err(CoreError::InvalidInput {
                message: "BambooTable only sends requests that read, and this one is not on its list".into(),
            });
        }
        let method = Method::from_bytes(method.to_ascii_uppercase().as_bytes()).map_err(|e| database(e.to_string()))?;
        let body = (!body.trim().is_empty()).then_some(body);
        let start = Instant::now();
        let (status, bytes, cut) = self.send(method, path, body, ANSWER).await?;
        let text = String::from_utf8_lossy(&bytes);
        let body = serde_json::from_str::<Value>(&text)
            .ok()
            .and_then(|v| serde_json::to_string_pretty(&v).ok())
            // Indenting can make it much longer.
            .filter(|pretty| pretty.len() <= ANSWER)
            .unwrap_or_else(|| text.into_owned());
        Ok(EsResponse { status, body, cut, took_ms: start.elapsed().as_millis() as u64 })
    }
}

impl ElasticSession {
    /// The status, at most `limit` bytes of the answer, and whether there was more.
    async fn send(
        &self,
        method: Method,
        path: &str,
        body: Option<String>,
        limit: usize,
    ) -> Result<(u16, Vec<u8>, bool), CoreError> {
        let mut request = self.client.request(method, format!("{}/{path}", self.base));
        if let Some(body) = body {
            request = request.header(CONTENT_TYPE, "application/json").body(body);
        }
        let mut answer = request.send().await.map_err(failure)?;
        let status = answer.status().as_u16();
        let mut bytes = Vec::new();
        while let Some(chunk) = answer.chunk().await.map_err(failure)? {
            let room = limit - bytes.len();
            if chunk.len() > room {
                bytes.extend_from_slice(&chunk[..room]);
                return Ok((status, bytes, true));
            }
            bytes.extend_from_slice(&chunk);
        }
        Ok((status, bytes, false))
    }

    /// The app's own requests: anything but success is an error.
    async fn json(&self, method: Method, path: &str, body: Option<String>) -> Result<Value, CoreError> {
        let route = path.split('?').next().unwrap_or_default();
        if !allowed(method.as_str(), route) {
            return Err(CoreError::InvalidInput { message: format!("{method} {route} is not a read request") });
        }
        let (status, bytes, cut) = self.send(method, path, body, LIST).await?;
        if cut {
            return Err(database("The answer is too large".into()));
        }
        let value: Option<Value> = serde_json::from_slice(&bytes).ok();
        if (200..300).contains(&status) {
            return value.ok_or_else(|| database("The server did not answer like Elasticsearch".into()));
        }
        let message = value.as_ref().and_then(reason).unwrap_or_else(|| format!("The server answered {status}"));
        Err(match status {
            401 => CoreError::Auth { message },
            _ => database(message),
        })
    }
}

/// What the server says went wrong, most precise first.
fn reason(answer: &Value) -> Option<String> {
    let error = &answer["error"];
    error["root_cause"][0]["reason"].as_str().or(error["reason"].as_str()).or(error.as_str()).map(String::from)
}

/// An index name as one piece of a path.
fn segment(name: &str) -> Result<&str, CoreError> {
    let odd = name.chars().any(|c| c.is_whitespace() || "/\\%#?".contains(c));
    if name.is_empty() || name.starts_with('_') || name == "." || name == ".." || odd {
        return Err(CoreError::InvalidInput { message: format!("\"{name}\" is not an index name") });
    }
    Ok(name)
}

fn collect(properties: &Value, under: &str, found: &mut std::collections::BTreeMap<String, String>) {
    for (name, field) in properties.as_object().into_iter().flatten() {
        let path = format!("{under}{name}");
        match field["type"].as_str() {
            Some(kind) if kind != "object" && kind != "nested" => {
                found.insert(path.clone(), kind.to_string());
            }
            _ => {}
        }
        collect(&field["properties"], &format!("{path}."), found);
        collect(&field["fields"], &format!("{path}."), found);
    }
}

fn cell(value: &Value) -> String {
    let text = match value {
        Value::String(text) => text.clone(),
        other => other.to_string(),
    };
    match text.char_indices().nth(CELL) {
        Some((end, _)) => format!("{}…", &text[..end]),
        None => text,
    }
}

fn base64(bytes: &[u8]) -> String {
    const LETTERS: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    bytes
        .chunks(3)
        .flat_map(|chunk| {
            let word = (0..3).fold(0u32, |word, i| word << 8 | u32::from(*chunk.get(i).unwrap_or(&0)));
            (0..4).map(move |i| {
                if i <= chunk.len() { LETTERS[(word >> (18 - 6 * i) & 63) as usize] as char } else { '=' }
            })
        })
        .collect()
}

fn failure(error: reqwest::Error) -> CoreError {
    // The source says why; the error itself only says that sending failed.
    let mut message = error.to_string();
    let mut cause = std::error::Error::source(&error);
    while let Some(next) = cause {
        message = next.to_string();
        cause = next.source();
    }
    if error.is_timeout() {
        CoreError::Timeout
    } else if error.is_connect() {
        CoreError::Unreachable { message }
    } else {
        CoreError::ConnectionLost { message }
    }
}

fn database(message: String) -> CoreError {
    CoreError::Database { message }
}
