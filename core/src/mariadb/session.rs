use std::sync::Arc;
use std::time::Duration;

use mysql_async::prelude::Queryable;
use mysql_async::{Conn, Opts, OptsBuilder, SslOpts};
use tokio::sync::Mutex;
use tokio::time::timeout;

use crate::CoreError;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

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

/// One server connection.
#[derive(uniffi::Object)]
pub struct MariaSession {
    conn: Mutex<Option<Conn>>,
    opts: Opts,
    thread_id: u32,
    version: String,
}

#[uniffi::export(async_runtime = "tokio")]
impl MariaSession {
    #[uniffi::constructor]
    pub async fn connect(config: MariaConfig) -> Result<Arc<Self>, CoreError> {
        let opts: Opts = OptsBuilder::default()
            .ip_or_hostname(config.host.trim())
            .tcp_port(config.port)
            .user(Some(config.user))
            .pass(config.password)
            .db_name(config.database.filter(|d| !d.is_empty()))
            .client_found_rows(true)
            .ssl_opts(config.tls.then(SslOpts::default))
            .prefer_socket(false)
            .into();
        let conn = open(&opts).await?;
        let thread_id = conn.id();
        let (major, minor, patch) = conn.server_version();
        Ok(Arc::new(Self {
            conn: Mutex::new(Some(conn)),
            opts,
            thread_id,
            version: format!("{major}.{minor}.{patch}"),
        }))
    }

    pub fn server_version(&self) -> String {
        self.version.clone()
    }

    pub async fn close(&self) {
        if let Some(conn) = self.conn.lock().await.take() {
            // The connection is being thrown away, so a failed goodbye does not matter.
            let _ = conn.disconnect().await;
        }
    }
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
