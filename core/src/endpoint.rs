use std::time::{Duration, Instant};

use tokio::net::TcpStream;
use tokio::time::timeout;

use crate::CoreError;

/// Opens a TCP connection to check that something listens there. Returns latency in ms.
/// Does not log in.
#[uniffi::export(async_runtime = "tokio")]
pub async fn check_endpoint(host: String, port: u16, timeout_ms: u64) -> Result<u64, CoreError> {
    let host = host.trim();
    if host.is_empty() || port == 0 {
        return Err(CoreError::InvalidInput {
            message: "Host and port are required".into(),
        });
    }
    let start = Instant::now();
    match timeout(Duration::from_millis(timeout_ms), TcpStream::connect((host, port))).await {
        Err(_) => Err(CoreError::Timeout),
        Ok(Err(e)) => Err(CoreError::Unreachable {
            message: e.to_string(),
        }),
        Ok(Ok(_)) => Ok(start.elapsed().as_millis() as u64),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn reachable_port_returns_latency() {
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        assert!(check_endpoint("127.0.0.1".into(), port, 1000).await.is_ok());
    }
    #[tokio::test]
    async fn closed_port_is_unreachable() {
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        assert!(matches!(check_endpoint("127.0.0.1".into(), port, 1000).await, Err(CoreError::Unreachable { .. })));
    }
    #[tokio::test]
    async fn unresolvable_host_is_unreachable() {
        assert!(matches!(check_endpoint("no-such-host.invalid".into(), 3306, 2000).await, Err(CoreError::Unreachable { .. })));
    }
    #[tokio::test]
    async fn empty_host_and_port_zero_are_invalid() {
        for (h, p) in [("", 3306), ("   ", 3306), ("localhost", 0)] {
            assert!(matches!(check_endpoint(h.into(), p, 100).await, Err(CoreError::InvalidInput { .. })));
        }
    }
    #[tokio::test]
    async fn silent_host_times_out_promptly() {
        let start = std::time::Instant::now();
        let r = check_endpoint("10.255.255.1".into(), 3306, 200).await;
        assert!(matches!(r, Err(CoreError::Timeout | CoreError::Unreachable { .. })));
        assert!(start.elapsed() < std::time::Duration::from_secs(2));
    }
}
