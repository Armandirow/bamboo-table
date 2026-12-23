//! What the engines spoken to over HTTP share.

use std::sync::Arc;
use std::time::Duration;

use reqwest::header::{HeaderMap, HeaderValue};
use reqwest::{ClientBuilder, Proxy, RequestBuilder, redirect};

use crate::CoreError;
use crate::relay::{Relay, relay};
use crate::tunnel::{Tunnel, TunnelConfig, open_tunnel};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// Where requests go, and what has to stay alive for them to get there.
pub(crate) struct Route {
    pub base: String,
    _tunnel: Option<Arc<Tunnel>>,
    _relay: Option<Relay>,
}

/// A client that keeps credentials to the one server asked for, through the tunnel if there is one.
pub(crate) async fn open(
    host: &str,
    port: u16,
    tls: bool,
    tunnel: &Option<TunnelConfig>,
) -> Result<(ClientBuilder, Route), CoreError> {
    let tunnel = match tunnel {
        Some(cfg) => Some(open_tunnel(cfg, host, port).await?),
        None => None,
    };
    let mut builder = reqwest::Client::builder()
        .connect_timeout(CONNECT_TIMEOUT)
        // A redirect could take the password elsewhere.
        .redirect(redirect::Policy::none())
        .no_proxy();
    let name = host.trim();
    // IPv6 addresses go in brackets in a URL.
    let shown = if name.contains(':') { format!("[{name}]") } else { name.to_string() };
    let mut through = None;
    let (host, port) = match &tunnel {
        None => (shown, port),
        // TLS must check the server's own name or address, not the tunnel's end.
        Some(t) if tls => {
            let relay = relay(t.local_port()).await.map_err(|e| failed(e.to_string()))?;
            let proxy =
                Proxy::https(format!("http://127.0.0.1:{}", relay.port)).map_err(|e| failed(e.to_string()))?;
            builder = builder.proxy(proxy);
            through = Some(relay);
            (shown, port)
        }
        Some(t) => ("127.0.0.1".to_string(), t.local_port()),
    };
    let scheme = if tls { "https" } else { "http" };
    Ok((builder, Route { base: format!("{scheme}://{host}:{port}"), _tunnel: tunnel, _relay: through }))
}

/// Headers holding secrets, marked so that nothing prints them.
pub(crate) fn secret_headers(headers: &[(&'static str, &str)]) -> Result<HeaderMap, CoreError> {
    headers
        .iter()
        .map(|(name, value)| {
            // Bytes, so that a password with accents is sent as it is.
            let mut value = HeaderValue::from_bytes(value.as_bytes())
                .map_err(|_| CoreError::InvalidInput { message: "The user or password is not valid".into() })?;
            value.set_sensitive(true);
            Ok((reqwest::header::HeaderName::from_static(name), value))
        })
        .collect()
}

/// The status, at most `limit` bytes of the answer, and whether there was more.
pub(crate) async fn send(request: RequestBuilder, limit: usize) -> Result<(u16, Vec<u8>, bool), CoreError> {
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

fn failed(message: String) -> CoreError {
    CoreError::Database { message }
}
