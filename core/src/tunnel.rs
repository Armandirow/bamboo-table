//! SSH port forwarding through the system `ssh`, so the user's config, keys and agent work.

use std::collections::HashMap;
use std::process::Stdio;
use std::sync::{Arc, LazyLock, Weak};
use std::time::Duration;

use tokio::io::AsyncReadExt;
use tokio::net::{TcpListener, TcpStream};
use tokio::process::{Child, Command};
use tokio::sync::Mutex;

use crate::CoreError;

const OPEN_TIMEOUT: Duration = Duration::from_secs(15);

/// Runs ssh and kills it as soon as our end of stdin closes, which also covers
/// this process quitting or crashing. With SIGKILL: the system's threads, which
/// we may be called on, block every other signal, and ssh inherits that.
const SUPERVISOR: &str = r#"exec 3<&0
/usr/bin/ssh "$@" </dev/null 3<&- & ssh=$!
# `read` is a builtin, so killing the watcher leaves no process holding our pipes.
{ read -r _ <&3; kill -KILL $ssh; } >/dev/null 2>&1 & watcher=$!
wait $ssh; status=$?
kill -KILL $watcher 2>/dev/null
exit $status"#;

#[derive(Clone, uniffi::Record)]
pub struct TunnelConfig {
    /// May be a `~/.ssh/config` alias.
    pub host: String,
    pub user: Option<String>,
    pub port: Option<u16>,
    /// An ssh config file to use instead of the user's.
    pub config_file: Option<String>,
}

type Key = (String, Option<String>, Option<u16>, Option<String>, String, u16);

static TUNNELS: LazyLock<Mutex<HashMap<Key, Weak<Tunnel>>>> = LazyLock::new(Default::default);

pub struct Tunnel {
    local_port: u16,
    /// Holds the stdin pipe: dropping it ends the tunnel.
    child: std::sync::Mutex<Child>,
}

impl Tunnel {
    pub fn local_port(&self) -> u16 {
        self.local_port
    }

    fn is_alive(&self) -> bool {
        self.child.lock().is_ok_and(|mut c| matches!(c.try_wait(), Ok(None)))
    }
}

/// Opens a tunnel to `target_host:target_port` as seen from the SSH server.
/// Callers asking for the same one share it; it closes with the last of them.
pub async fn open_tunnel(cfg: &TunnelConfig, target_host: &str, target_port: u16) -> Result<Arc<Tunnel>, CoreError> {
    let host = argument(&cfg.host, "SSH host")?;
    let user = cfg.user.as_deref().map(|u| argument(u, "SSH user")).transpose()?;
    let target = argument(target_host, "Host")?;
    let key = (
        host.to_string(),
        user.map(str::to_string),
        cfg.port,
        cfg.config_file.clone(),
        target.to_string(),
        target_port,
    );

    // Held while opening, so that two callers cannot both start one.
    let mut tunnels = TUNNELS.lock().await;
    if let Some(open) = tunnels.get(&key).and_then(Weak::upgrade).filter(|t| t.is_alive()) {
        return Ok(open);
    }

    let local_port = free_port().await?;
    // An IPv6 address needs brackets inside the forward specification.
    let target = if target.contains(':') { format!("[{target}]") } else { target.to_string() };
    let mut args: Vec<String> = vec![
        "-N".into(),
        "-L".into(),
        format!("127.0.0.1:{local_port}:{target}:{target_port}"),
    ];
    for option in ["BatchMode=yes", "ExitOnForwardFailure=yes", "ServerAliveInterval=15", "ControlMaster=no", "ControlPath=none"] {
        args.extend(["-o".into(), option.into()]);
    }
    if let Some(file) = &cfg.config_file {
        args.extend(["-F".into(), file.clone()]);
    }
    if let Some(port) = cfg.port {
        args.extend(["-p".into(), port.to_string()]);
    }
    if let Some(user) = user {
        args.extend(["-l".into(), user.to_string()]);
    }
    args.extend(["--".into(), host.to_string()]);

    let child = Command::new("/bin/sh")
        .args(["-c", SUPERVISOR, "sh"])
        .args(&args)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| failed(format!("could not start ssh: {e}")))?;

    let tunnel = Arc::new(wait_until_ready(child, local_port).await?);
    tunnels.retain(|_, t| t.strong_count() > 0);
    tunnels.insert(key, Arc::downgrade(&tunnel));
    Ok(tunnel)
}

/// ssh only listens once it has logged in, so a successful connect means ready.
async fn wait_until_ready(mut child: Child, local_port: u16) -> Result<Tunnel, CoreError> {
    let mut stderr = child.stderr.take();
    let ready = async {
        loop {
            if !matches!(child.try_wait(), Ok(None)) {
                return false;
            }
            if TcpStream::connect(("127.0.0.1", local_port)).await.is_ok() {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    };
    match tokio::time::timeout(OPEN_TIMEOUT, ready).await {
        Ok(true) => {
            // Keep reading so ssh never blocks on a full pipe.
            if let Some(mut stderr) = stderr {
                tokio::spawn(async move { tokio::io::copy(&mut stderr, &mut tokio::io::sink()).await });
            }
            Ok(Tunnel { local_port, child: std::sync::Mutex::new(child) })
        }
        Ok(false) => {
            let mut message = String::new();
            if let Some(stderr) = &mut stderr {
                // Only used to explain the failure; an unreadable pipe leaves it generic.
                let _ = tokio::time::timeout(Duration::from_secs(2), stderr.read_to_string(&mut message)).await;
            }
            let message = message.trim();
            Err(failed(if message.is_empty() { "ssh exited".into() } else { message.to_string() }))
        }
        Err(_) => Err(failed("timed out waiting for ssh".into())),
    }
}

async fn free_port() -> Result<u16, CoreError> {
    let listener = TcpListener::bind(("127.0.0.1", 0)).await;
    listener
        .and_then(|l| l.local_addr())
        .map(|a| a.port())
        .map_err(|e| failed(format!("no free local port: {e}")))
}

/// Rejects values ssh could read as an option.
fn argument<'a>(value: &'a str, name: &str) -> Result<&'a str, CoreError> {
    let value = value.trim();
    if value.is_empty() || value.starts_with('-') || value.contains(char::is_whitespace) {
        return Err(CoreError::InvalidInput {
            message: format!("{name} is not valid"),
        });
    }
    Ok(value)
}

fn failed(message: String) -> CoreError {
    CoreError::Tunnel { message }
}
