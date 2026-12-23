//! A proxy on this Mac that leads every request into the SSH tunnel. The HTTP client then keeps the
//! server's own name or address in the URL, so TLS verifies the certificate against it.

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

pub(crate) struct Relay {
    pub port: u16,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Relay {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// Answers `CONNECT`, whatever it names, by connecting to `to` on this Mac.
pub(crate) async fn relay(to: u16) -> std::io::Result<Relay> {
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let port = listener.local_addr()?.port();
    let task = tokio::spawn(async move {
        while let Ok((mut from, _)) = listener.accept().await {
            tokio::spawn(async move {
                // Byte by byte, so nothing after the header is swallowed.
                let mut head = Vec::new();
                while !head.ends_with(b"\r\n\r\n") {
                    let Ok(byte) = from.read_u8().await else { return };
                    head.push(byte);
                    if head.len() > 8192 {
                        return;
                    }
                }
                if !head.starts_with(b"CONNECT ") {
                    return;
                }
                let Ok(mut target) = TcpStream::connect(("127.0.0.1", to)).await else { return };
                if from.write_all(b"HTTP/1.1 200 Connection established\r\n\r\n").await.is_ok() {
                    let _ = tokio::io::copy_bidirectional(&mut from, &mut target).await;
                }
            });
        }
    });
    Ok(Relay { port, task })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn connect_is_answered_and_bytes_reach_the_target() {
        let target = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let relay = relay(target.local_addr().unwrap().port()).await.unwrap();
        let mut client = TcpStream::connect(("127.0.0.1", relay.port)).await.unwrap();
        client.write_all(b"CONNECT 10.0.0.5:9200 HTTP/1.1\r\nhost: x\r\n\r\nping").await.unwrap();
        let (mut arrived, _) = target.accept().await.unwrap();
        let mut ping = [0; 4];
        arrived.read_exact(&mut ping).await.unwrap();
        assert_eq!(&ping, b"ping");
        let mut answer = [0; 12];
        client.read_exact(&mut answer).await.unwrap();
        assert_eq!(&answer, b"HTTP/1.1 200");
    }
}
