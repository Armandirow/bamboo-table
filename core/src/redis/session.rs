//! One read-only Redis connection. Every command goes through `RedisSession::read`.

use std::sync::Arc;
use std::time::Duration;

use ::redis::aio::MultiplexedConnection;
use ::redis::{AsyncConnectionConfig, ErrorKind, FromRedisValue, RedisConnectionInfo, RedisError, Value};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio::sync::Mutex;
use tokio::time::timeout;
use tokio_native_tls::TlsConnector;

use crate::CoreError;
use crate::tunnel::{Tunnel, TunnelConfig, open_tunnel};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const COMMAND_TIMEOUT: Duration = Duration::from_secs(30);

/// Everything the app may send. None of these changes the server's data.
const ALLOWED: &[&str] = &[
    "PING", "SCAN", "TYPE", "PTTL", "STRLEN", "GETRANGE", "HLEN", "HSTRLEN", "HGET", "HSCAN", "EXISTS", "LLEN",
    "LINDEX", "LRANGE", "SCARD", "SSCAN", "ZCARD", "ZSCORE", "ZRANGE", "ZREVRANGE", "XLEN", "XREVRANGE",
];

pub fn allowed(command: &[u8]) -> bool {
    ALLOWED.iter().any(|name| name.as_bytes().eq_ignore_ascii_case(command))
}

#[derive(Clone, uniffi::Record)]
pub struct RedisConfig {
    pub host: String,
    pub port: u16,
    pub user: Option<String>,
    pub password: Option<String>,
    pub database: u32,
    pub tls: bool,
    pub tunnel: Option<TunnelConfig>,
}

/// The connection and the tunnel it runs through, dropped together.
struct State {
    conn: MultiplexedConnection,
    _tunnel: Option<Arc<Tunnel>>,
}

#[derive(uniffi::Object)]
pub struct RedisSession {
    state: Mutex<Option<State>>,
}

#[uniffi::export(async_runtime = "tokio")]
impl RedisSession {
    #[uniffi::constructor]
    pub async fn connect(config: RedisConfig) -> Result<Arc<Self>, CoreError> {
        let tunnel = match &config.tunnel {
            Some(cfg) => Some(open_tunnel(cfg, &config.host, config.port).await?),
            None => None,
        };
        let conn = timeout(CONNECT_TIMEOUT, open(&config, tunnel.as_deref()))
            .await
            .map_err(|_| CoreError::Timeout)??;
        let session = Arc::new(Self { state: Mutex::new(Some(State { conn, _tunnel: tunnel })) });
        // A server that wants a password only says so once asked something.
        session.ping().await?;
        Ok(session)
    }

    /// Checks the connection with a round trip.
    pub async fn ping(&self) -> Result<(), CoreError> {
        self.read::<Value>(vec![::redis::cmd("PING")]).await.map(|_| ())
    }

    pub async fn close(&self) {
        self.state.lock().await.take();
    }
}

impl RedisSession {
    /// Sends the commands together and returns one reply each.
    pub(crate) async fn read<T: FromRedisValue>(&self, commands: Vec<::redis::Cmd>) -> Result<Vec<T>, CoreError> {
        let mut pipeline = ::redis::pipe();
        for command in commands {
            let name = match command.args_iter().next() {
                Some(::redis::Arg::Simple(name)) => name,
                _ => &[],
            };
            if !allowed(name) {
                return Err(CoreError::InvalidInput {
                    message: format!("{} is not a read command", String::from_utf8_lossy(name)),
                });
            }
            pipeline.add_command(command);
        }
        let mut state = self.state.lock().await;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        let answer = timeout(COMMAND_TIMEOUT, pipeline.query_async::<Vec<Value>>(conn)).await;
        match answer {
            Ok(Ok(values)) => values
                .into_iter()
                .map(|value| T::from_redis_value(value).map_err(|e| database(e.to_string())))
                .collect(),
            Ok(Err(error)) => {
                let error = failure(error);
                if matches!(error, CoreError::ConnectionLost { .. }) {
                    *state = None;
                }
                Err(error)
            }
            // The answer may still arrive and be taken for the next one's.
            Err(_) => {
                *state = None;
                Err(CoreError::ConnectionLost { message: "the server did not answer in time".into() })
            }
        }
    }
}

/// Connects the socket ourselves, so that TLS can check the server's name through a tunnel.
async fn open(config: &RedisConfig, tunnel: Option<&Tunnel>) -> Result<MultiplexedConnection, CoreError> {
    let name = config.host.trim();
    let (host, port) = match tunnel {
        Some(t) => ("127.0.0.1", t.local_port()),
        None => (name, config.port),
    };
    let socket = TcpStream::connect((host, port))
        .await
        .map_err(|e| CoreError::Unreachable { message: e.to_string() })?;
    let mut info = RedisConnectionInfo::default().set_db(config.database.into());
    if let Some(user) = config.user.as_deref().filter(|u| !u.is_empty()) {
        info = info.set_username(user);
    }
    if let Some(password) = &config.password {
        info = info.set_password(password);
    }
    if config.tls {
        let connector = native_tls::TlsConnector::new().map_err(|e| database(e.to_string()))?;
        let stream = TlsConnector::from(connector)
            .connect(name, socket)
            .await
            .map_err(|e| CoreError::Unreachable { message: format!("TLS: {e}") })?;
        handshake(&info, stream).await
    } else {
        handshake(&info, socket).await
    }
}

async fn handshake<S>(info: &RedisConnectionInfo, stream: S) -> Result<MultiplexedConnection, CoreError>
where
    S: Unpin + AsyncRead + AsyncWrite + Send + 'static,
{
    // Our own timeouts apply; the library's default is far shorter.
    let settings = AsyncConnectionConfig::new().set_response_timeout(None);
    let (conn, driver) = MultiplexedConnection::new_with_config(info, stream, settings).await.map_err(failure)?;
    // Ends once the connection is dropped.
    tokio::spawn(driver);
    Ok(conn)
}

fn failure(error: RedisError) -> CoreError {
    // A batch wraps what the server said; the first refusal is the one to show.
    if let Some((_, first)) = error.clone().into_server_errors().and_then(|all| all.first().cloned()) {
        let message = first.details().unwrap_or(first.code()).to_string();
        return match first.code() {
            "NOAUTH" | "WRONGPASS" => CoreError::Auth { message },
            "MOVED" | "ASK" => database("Redis Cluster is not supported".into()),
            _ => database(message),
        };
    }
    let message = error.to_string();
    if error.kind() == ErrorKind::AuthenticationFailed {
        CoreError::Auth { message }
    } else if error.is_io_error() || error.is_connection_dropped() {
        CoreError::ConnectionLost { message }
    } else {
        database(message)
    }
}

fn database(message: String) -> CoreError {
    CoreError::Database { message }
}

fn closed() -> CoreError {
    CoreError::ConnectionLost { message: "the session is closed".into() }
}
