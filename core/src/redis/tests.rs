//! Against the throwaway server of `scripts/test-db.sh`.

use super::*;
use crate::CoreError;
use crate::tunnel::TunnelConfig;

/// Allowed only the commands the app may send.
pub(super) fn reader() -> RedisConfig {
    RedisConfig {
        host: "127.0.0.1".into(),
        port: 36379,
        user: Some("reader".into()),
        password: Some("reader-pw".into()),
        database: 0,
        tls: false,
        tunnel: None,
    }
}

#[test]
fn writes_are_not_on_the_list() {
    for command in ["GET", "SET", "KEYS", "DEL", "EVAL", "FLUSHDB", "CONFIG"] {
        assert!(!allowed(command.as_bytes()), "{command}");
    }
    assert!(allowed(b"scan"));
    assert!(allowed(b"ZREVRANGE"));
}

#[tokio::test]
#[ignore]
async fn connects_as_a_reader_and_pings() {
    let session = RedisSession::connect(reader()).await.unwrap();
    session.ping().await.unwrap();
    session.close().await;
    assert!(matches!(session.ping().await, Err(CoreError::ConnectionLost { .. })));
}

#[tokio::test]
#[ignore]
async fn wrong_password_is_auth() {
    let wrong = RedisConfig { password: Some("nope".into()), ..reader() };
    assert!(matches!(RedisSession::connect(wrong).await, Err(CoreError::Auth { .. })));
    let none = RedisConfig { user: None, password: None, ..reader() };
    let answer = RedisSession::connect(none).await.map(|_| ());
    assert!(matches!(answer, Err(CoreError::Auth { .. })), "{answer:?}");
}

#[tokio::test]
#[ignore]
async fn database_out_of_range_is_refused() {
    let config = RedisConfig { database: 9999, ..reader() };
    assert!(matches!(RedisSession::connect(config).await, Err(CoreError::Database { .. })));
}

#[tokio::test]
#[ignore]
async fn a_command_outside_the_list_is_never_sent() {
    let session = RedisSession::connect(reader()).await.unwrap();
    let mut write = ::redis::cmd("SET");
    write.arg("core:never").arg("1");
    let mut read = ::redis::cmd("PING");
    read.arg("x");
    // One bad command stops the whole batch, before the server could refuse it itself.
    let refused = session.read::<::redis::Value>(vec![read, write]).await;
    assert!(matches!(refused, Err(CoreError::InvalidInput { .. })), "{refused:?}");
    let mut exists = ::redis::cmd("EXISTS");
    exists.arg("core:never");
    assert_eq!(session.read::<u64>(vec![exists]).await.unwrap(), vec![0]);
}

#[tokio::test]
#[ignore]
async fn connects_through_the_tunnel() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/target/test-ssh");
    let copy = format!("{dir}/config-redis-{}", std::process::id());
    std::fs::copy(format!("{dir}/config"), &copy).expect("scripts/test-db.sh up");
    let tunnel = TunnelConfig { host: "testssh".into(), user: None, port: None, config_file: Some(copy) };
    let config =
        RedisConfig { host: "bambootable-test-redis".into(), port: 6379, tunnel: Some(tunnel), ..reader() };
    let session = RedisSession::connect(config).await.unwrap();
    session.ping().await.unwrap();
    session.close().await;
}
