mod common;

use std::process::Command;

use bamboo_core::CoreError;
use bamboo_core::mariadb::{MariaConfig, MariaSession, TunnelConfig};
use bamboo_core::tunnel::open_tunnel;

const TARGET: &str = "bambootable-test-mariadb";

/// A private copy of the ssh config, so each test has its own tunnel and process to look at.
fn tunnel_config(name: &str) -> TunnelConfig {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/target/test-ssh");
    let copy = format!("{dir}/config-{name}-{}", std::process::id());
    std::fs::copy(format!("{dir}/config"), &copy).expect("scripts/test-db.sh up");
    TunnelConfig { host: "testssh".into(), user: None, port: None, config_file: Some(copy) }
}

fn through(tunnel: TunnelConfig) -> MariaConfig {
    MariaConfig { host: TARGET.into(), port: 3306, tunnel: Some(tunnel), ..common::config() }
}

/// ssh processes started with this config file.
fn processes(tunnel: &TunnelConfig) -> usize {
    let pattern = format!("^/usr/bin/ssh .*{}", tunnel.config_file.as_ref().unwrap());
    let out = Command::new("pgrep").args(["-f", &pattern]).output().unwrap();
    String::from_utf8_lossy(&out.stdout).lines().count()
}

async fn settle() {
    tokio::time::sleep(std::time::Duration::from_millis(700)).await;
}

#[tokio::test]
#[ignore]
async fn queries_through_tunnel() {
    let session = MariaSession::connect(through(tunnel_config("query"))).await.unwrap();
    session.ping().await.unwrap();
    session.close().await;
}

#[tokio::test]
#[ignore]
async fn same_target_shares_one_ssh_process() {
    let cfg = tunnel_config("share");
    let a = open_tunnel(&cfg, TARGET, 3306).await.unwrap();
    let b = open_tunnel(&cfg, TARGET, 3306).await.unwrap();
    assert_eq!(a.local_port(), b.local_port());
    assert_eq!(processes(&cfg), 1);
}

#[tokio::test]
#[ignore]
async fn process_gone_after_close() {
    let cfg = tunnel_config("close");
    let session = MariaSession::connect(through(cfg.clone())).await.unwrap();
    assert_eq!(processes(&cfg), 1);
    session.close().await;
    settle().await;
    assert_eq!(processes(&cfg), 0);
}

/// The threads macOS gives the app block signals, and what they start inherits that.
#[tokio::test]
#[ignore]
async fn process_gone_after_close_when_signals_are_blocked() {
    unsafe {
        let mut every = std::mem::zeroed();
        libc::sigfillset(&mut every);
        libc::pthread_sigmask(libc::SIG_BLOCK, &every, std::ptr::null_mut());
    }
    let cfg = tunnel_config("blocked");
    let tunnel = open_tunnel(&cfg, TARGET, 3306).await.unwrap();
    assert_eq!(processes(&cfg), 1);
    drop(tunnel);
    settle().await;
    let left = processes(&cfg);
    Command::new("pkill").args(["-KILL", "-f", &format!("^/usr/bin/ssh .*{}", cfg.config_file.unwrap())]).status().unwrap();
    assert_eq!(left, 0);
}

#[tokio::test]
#[ignore]
async fn bad_key_is_tunnel_error_with_reason() {
    let mut cfg = tunnel_config("badkey");
    cfg.user = Some("nobody_here".into());
    match MariaSession::connect(through(cfg)).await {
        Err(CoreError::Tunnel { message }) => assert!(message.contains("Permission denied"), "{message}"),
        other => panic!("{:?}", other.err()),
    }
}

#[tokio::test]
#[ignore]
async fn options_disguised_as_hosts_are_rejected() {
    for (host, user) in [("-oProxyCommand=touch /tmp/x", None), ("", None), ("testssh", Some("-x"))] {
        let cfg = TunnelConfig { host: host.into(), user: user.map(String::from), port: None, config_file: None };
        assert!(matches!(open_tunnel(&cfg, TARGET, 3306).await, Err(CoreError::InvalidInput { .. })), "{host}");
    }
}

#[tokio::test]
#[ignore]
async fn killed_tunnel_gives_connection_lost() {
    let cfg = tunnel_config("killed");
    let session = MariaSession::connect(through(cfg.clone())).await.unwrap();
    Command::new("pkill").args(["-f", &format!("^/usr/bin/ssh .*{}", cfg.config_file.unwrap())]).status().unwrap();
    settle().await;
    let e = session.ping().await.unwrap_err();
    assert!(matches!(e, CoreError::ConnectionLost { .. }), "{e:?}");
}
