use std::sync::Arc;
use std::time::Duration;

use mysql_async::prelude::Queryable;
use mysql_async::{Conn, Opts, OptsBuilder, SslOpts};
use tokio::sync::Mutex;
use tokio::time::timeout;

use crate::CoreError;
use crate::tunnel::{Tunnel, open_tunnel};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
/// For the core's own queries; the user's can be cancelled instead.
pub(crate) const QUERY_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Clone, uniffi::Record)]
pub struct TunnelConfig {
    /// May be a `~/.ssh/config` alias.
    pub host: String,
    pub user: Option<String>,
    pub port: Option<u16>,
    /// An ssh config file to use instead of the user's.
    pub config_file: Option<String>,
}

#[derive(Clone, uniffi::Record)]
pub struct MariaConfig {
    pub host: String,
    pub port: u16,
    pub user: String,
    pub password: Option<String>,
    pub database: Option<String>,
    pub tls: bool,
    pub tunnel: Option<TunnelConfig>,
}

/// The connection and the tunnel it runs through, dropped together.
pub(crate) struct State {
    pub(crate) conn: Conn,
    _tunnel: Option<Arc<Tunnel>>,
}

/// One server connection.
#[derive(uniffi::Object)]
pub struct MariaSession {
    pub(crate) state: Mutex<Option<State>>,
    pub(crate) opts: Opts,
    pub(crate) thread_id: u32,
    version: String,
}

#[uniffi::export(async_runtime = "tokio")]
impl MariaSession {
    #[uniffi::constructor]
    pub async fn connect(config: MariaConfig) -> Result<Arc<Self>, CoreError> {
        let tunnel = match &config.tunnel {
            Some(cfg) => Some(open_tunnel(cfg, &config.host, config.port).await?),
            None => None,
        };
        let (host, port) = match &tunnel {
            Some(t) => ("127.0.0.1".to_string(), t.local_port()),
            None => (config.host.trim().to_string(), config.port),
        };
        // Through a tunnel the certificate names the server, not the local end.
        let tls = config.tls.then(|| {
            let ssl = SslOpts::default();
            match &tunnel {
                Some(_) => ssl.with_danger_tls_hostname_override(Some(config.host.trim().to_string())),
                None => ssl,
            }
        });
        let opts: Opts = OptsBuilder::default()
            .ip_or_hostname(host)
            .tcp_port(port)
            .user(Some(config.user))
            .pass(config.password)
            .db_name(config.database.filter(|d| !d.is_empty()))
            .client_found_rows(true)
            .ssl_opts(tls)
            .prefer_socket(false)
            .into();
        let conn = open(&opts).await?;
        let thread_id = conn.id();
        let (major, minor, patch) = conn.server_version();
        Ok(Arc::new(Self {
            state: Mutex::new(Some(State { conn, _tunnel: tunnel })),
            opts,
            thread_id,
            version: format!("{major}.{minor}.{patch}"),
        }))
    }

    pub fn server_version(&self) -> String {
        self.version.clone()
    }

    /// Checks the connection with a round trip.
    pub async fn ping(&self) -> Result<(), CoreError> {
        let mut state = self.state.lock().await;
        let conn = &mut state.as_mut().ok_or_else(closed)?.conn;
        match timeout(CONNECT_TIMEOUT, conn.ping()).await {
            Ok(answer) => answer.map_err(session_error),
            Err(_) => Err(give_up(&mut state)),
        }
    }

    pub async fn close(&self) {
        // A running query holds the connection until it ends.
        if self.state.try_lock().is_err() {
            // Closing anyway; a failed cancel only means waiting for the query.
            let _ = self.cancel().await;
        }
        if let Some(state) = self.state.lock().await.take() {
            // The connection is being thrown away, so a failed goodbye does not matter.
            let _ = state.conn.disconnect().await;
        }
    }
}

/// A request abandoned half way leaves its answer in the stream, where the next
/// request would read it as its own. The connection is only fit to be dropped.
pub(crate) fn give_up(state: &mut Option<State>) -> CoreError {
    *state = None;
    CoreError::ConnectionLost { message: "the server did not answer in time".into() }
}

pub(crate) fn closed() -> CoreError {
    CoreError::ConnectionLost { message: "the session is closed".into() }
}

/// Connects and puts the session in the state the rest of the core relies on.
async fn open(opts: &Opts) -> Result<Conn, CoreError> {
    let setup = async {
        let mut conn = Conn::new(opts.clone()).await.map_err(connect_error)?;
        // The statement splitter assumes backslash escapes and "strings".
        conn.query_drop(
            "SET SESSION sql_mode = REPLACE(REPLACE(@@sql_mode, 'NO_BACKSLASH_ESCAPES', ''), 'ANSI_QUOTES', '')",
        )
        .await
        .map_err(session_error)?;
        Ok(conn)
    };
    timeout(CONNECT_TIMEOUT, setup).await.map_err(|_| CoreError::Timeout)?
}

fn connect_error(e: mysql_async::Error) -> CoreError {
    match e {
        mysql_async::Error::Server(s) if matches!(s.code, 1044 | 1045 | 1698) => {
            CoreError::Auth { message: s.message }
        }
        mysql_async::Error::Server(s) => CoreError::Database { message: s.message },
        mysql_async::Error::Io(e) => CoreError::Unreachable { message: e.to_string() },
        e => CoreError::Database { message: e.to_string() },
    }
}

/// An error on an established connection.
pub(crate) fn session_error(e: mysql_async::Error) -> CoreError {
    match e {
        mysql_async::Error::Server(s) => CoreError::Database { message: s.message },
        mysql_async::Error::Io(e) => CoreError::ConnectionLost { message: e.to_string() },
        e if e.is_fatal() => CoreError::ConnectionLost { message: e.to_string() },
        e => CoreError::Database { message: e.to_string() },
    }
}
