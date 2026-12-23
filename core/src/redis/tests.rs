//! Against the throwaway server of `scripts/test-db.sh`.

use super::keys::text;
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

/// Writes test data with full rights; the code under test only ever uses `reader`.
pub(super) async fn admin(database: u8) -> ::redis::aio::MultiplexedConnection {
    let url = format!("redis://:bamboo-test-pw@127.0.0.1:36379/{database}");
    ::redis::Client::open(url).unwrap().get_multiplexed_async_connection().await.expect("scripts/test-db.sh up")
}

pub(super) async fn write(conn: &mut ::redis::aio::MultiplexedConnection, parts: &[&str]) {
    let mut command = ::redis::cmd(parts[0]);
    command.arg(&parts[1..]);
    command.query_async::<::redis::Value>(conn).await.unwrap();
}

/// A prefix no other test or run uses.
fn prefix(name: &str) -> String {
    format!("t:{name}:{}", std::process::id())
}

fn plain(text: &str) -> RedisText {
    RedisText { text: text.into(), binary: false, cut: false }
}

#[test]
fn text_marks_binary_and_cuts_on_a_boundary() {
    assert_eq!(text(&[0xff, 0x00, b'a'], 10), RedisText { text: "\\xff\\x00a".into(), binary: true, cut: false });
    assert_eq!(text("éé".as_bytes(), 3), RedisText { text: "é".into(), binary: false, cut: true });
    assert_eq!(text(b"abc", 3), plain("abc"));
}

#[tokio::test]
#[ignore]
async fn scan_finds_matching_keys() {
    let (mut admin, p) = (admin(0).await, prefix("scan"));
    for name in ["cache:1", "cache:2", "cache:3", "other"] {
        write(&mut admin, &["SET", &format!("{p}:{name}"), "x", "EX", "300"]).await;
    }
    let session = RedisSession::connect(reader()).await.unwrap();
    let (mut found, mut cursor) = (std::collections::BTreeSet::new(), 0);
    loop {
        let page = session.scan_keys(format!("{p}:cache:*"), cursor).await.unwrap();
        found.extend(page.keys);
        cursor = page.cursor;
        if cursor == 0 {
            break;
        }
    }
    let expected: Vec<Vec<u8>> = (1..=3).map(|n| format!("{p}:cache:{n}").into_bytes()).collect();
    assert_eq!(found.into_iter().collect::<Vec<_>>(), expected);
}

#[tokio::test]
#[ignore]
async fn reads_each_type() {
    let (mut admin, p) = (admin(0).await, prefix("types"));
    let key = |name: &str| format!("{p}:{name}");
    for parts in [
        vec!["SET", &key("string"), "hello"],
        vec!["HSET", &key("hash"), "a", "1"],
        vec!["RPUSH", &key("list"), "x", "y"],
        vec!["SADD", &key("set"), "m"],
        vec!["ZADD", &key("zset"), "2.5", "m"],
        vec!["XADD", &key("stream"), "1-1", "f", "v"],
    ] {
        write(&mut admin, &["DEL", parts[1]]).await;
        write(&mut admin, &parts).await;
        write(&mut admin, &["EXPIRE", parts[1], "300"]).await;
    }
    let session = RedisSession::connect(reader()).await.unwrap();
    let field = RedisField { name: plain("f"), value: plain("v") };
    let expected = [
        ("string", 5, RedisValue::Text { value: plain("hello") }),
        ("hash", 1, RedisValue::Fields { fields: vec![RedisField { name: plain("a"), value: plain("1") }] }),
        ("list", 2, RedisValue::Items { items: vec![plain("x"), plain("y")] }),
        ("set", 1, RedisValue::Items { items: vec![plain("m")] }),
        ("zset", 1, RedisValue::Scored { items: vec![RedisScored { member: plain("m"), score: 2.5 }] }),
        ("stream", 1, RedisValue::Entries { entries: vec![RedisEntry { id: "1-1".into(), fields: vec![field] }] }),
    ];
    for (name, size, value) in expected {
        let detail = session.key(key(name).into_bytes()).await.unwrap().unwrap();
        assert_eq!((detail.type_name.as_str(), detail.size, detail.more), (name, size, false), "{name}");
        assert_eq!(detail.value, value, "{name}");
    }
}

#[tokio::test]
#[ignore]
async fn long_values_say_there_is_more() {
    let (mut admin, p) = (admin(0).await, prefix("long"));
    let (list, string, set) = (format!("{p}:list"), format!("{p}:string"), format!("{p}:set"));
    let items: Vec<String> = (0..500).map(|n| n.to_string()).collect();
    for (command, key) in [("RPUSH", &list), ("SADD", &set)] {
        write(&mut admin, &["DEL", key]).await;
        let mut parts = vec![command, key.as_str()];
        parts.extend(items.iter().map(String::as_str));
        write(&mut admin, &parts).await;
        write(&mut admin, &["EXPIRE", key, "300"]).await;
    }
    write(&mut admin, &["SET", &string, &"x".repeat(2 * 1_048_576), "EX", "300"]).await;
    let session = RedisSession::connect(reader()).await.unwrap();
    for key in [list, set] {
        let detail = session.key(key.into_bytes()).await.unwrap().unwrap();
        let RedisValue::Items { items } = detail.value else { panic!("not items") };
        assert_eq!((items.len(), detail.size, detail.more), (200, 500, true));
    }
    let detail = session.key(string.into_bytes()).await.unwrap().unwrap();
    let RedisValue::Text { value } = detail.value else { panic!("not text") };
    assert_eq!((value.text.len(), value.cut, detail.size, detail.more), (1_048_576, true, 2_097_152, true));
}

#[tokio::test]
#[ignore]
async fn expiry_and_missing_keys() {
    let (mut admin, p) = (admin(0).await, prefix("ttl"));
    let (forever, soon) = (format!("{p}:forever"), format!("{p}:soon"));
    write(&mut admin, &["SET", &forever, "x"]).await;
    write(&mut admin, &["SET", &soon, "x", "EX", "100"]).await;
    let session = RedisSession::connect(reader()).await.unwrap();
    assert_eq!(session.key(forever.clone().into_bytes()).await.unwrap().unwrap().ttl_ms, None);
    let ttl = session.key(soon.into_bytes()).await.unwrap().unwrap().ttl_ms.unwrap();
    assert!(ttl > 0 && ttl <= 100_000);
    assert_eq!(session.key(format!("{p}:absent").into_bytes()).await.unwrap(), None);
    write(&mut admin, &["DEL", &forever]).await;
}

const BULL: [&str; 2] = ["legacy", "modern"];

async fn seeded() -> std::sync::Arc<RedisSession> {
    RedisSession::connect(RedisConfig { database: 1, ..reader() }).await.unwrap()
}

async fn listed(session: &RedisSession, queue: &str, state: JobState) -> Vec<JobSummary> {
    session.jobs("bull".into(), queue.into(), state, 0).await.unwrap()
}

async fn count(session: &RedisSession, queue: &str) -> Vec<u64> {
    session.queue_counts("bull".into(), queue.into()).await.unwrap().into_iter().map(|c| c.count).collect()
}

#[tokio::test]
#[ignore]
async fn bull_finds_the_queues() {
    let session = seeded().await;
    let (mut names, mut cursor) = (std::collections::BTreeSet::new(), 0);
    loop {
        let page = session.scan_queues("bull".into(), cursor).await.unwrap();
        names.extend(page.names);
        cursor = page.cursor;
        if cursor == 0 {
            break;
        }
    }
    assert_eq!(names.into_iter().collect::<Vec<_>>(), ["legacy", "modern", "paused", "paused5"]);
}

#[tokio::test]
#[ignore]
async fn bull_counts_every_state() {
    let session = seeded().await;
    // waiting, active, delayed, completed, failed, paused, prioritized, waiting on children
    for queue in BULL {
        assert_eq!(count(&session, queue).await, [2, 1, 1, 1, 1, 0, 0, 0], "{queue}");
    }
    assert_eq!(count(&session, "paused").await, [0, 0, 0, 0, 0, 1, 0, 0]);
    assert_eq!(listed(&session, "paused", JobState::Paused).await.len(), 1);
    assert!(listed(&session, "paused", JobState::Waiting).await.is_empty());
    assert_eq!(count(&session, "paused5").await, [0, 0, 0, 0, 0, 2, 0, 0]);
    let ids: Vec<String> = listed(&session, "paused5", JobState::Paused).await.into_iter().map(|j| j.id).collect();
    assert_eq!(ids, ["1", "2"]);
}

#[tokio::test]
#[ignore]
async fn bull_lists_and_reads_a_failed_job() {
    let session = seeded().await;
    for queue in BULL {
        let failed = listed(&session, queue, JobState::Failed).await;
        assert_eq!(failed.len(), 1, "{queue}");
        let summary = &failed[0];
        assert_eq!(summary.error.as_deref(), Some("SMTP connection refused"), "{queue}");
        assert_eq!((summary.attempts, summary.name.as_str(), summary.missing), (1, "send-welcome", false));
        assert!(summary.created_ms.is_some() && summary.finished_ms.is_some(), "{queue}");
        let job = session.job("bull".into(), queue.into(), summary.id.clone()).await.unwrap().unwrap();
        assert!(job.data.text.contains("ana@example.com"), "{queue}");
        assert!(job.stacktrace.text.contains("SMTP"), "{queue}");
        assert_eq!(job.failure.text, "SMTP connection refused");
        assert!(job.processed_ms.is_some(), "{queue}");
    }
}

#[tokio::test]
#[ignore]
async fn bull_delayed_job_says_when() {
    let session = seeded().await;
    for queue in BULL {
        let job = &listed(&session, queue, JobState::Delayed).await[0];
        let wait = job.delayed_until_ms.unwrap() - job.created_ms.unwrap();
        assert!((3_540_000..=3_660_000).contains(&wait), "{queue}: {wait}");
    }
}

#[tokio::test]
#[ignore]
async fn bull_completed_job_has_a_result() {
    let session = seeded().await;
    for queue in BULL {
        let done = &listed(&session, queue, JobState::Completed).await[0];
        assert!(done.finished_ms.is_some(), "{queue}");
        let job = session.job("bull".into(), queue.into(), done.id.clone()).await.unwrap().unwrap();
        assert_eq!(job.return_value.text, r#"{"sent":true}"#, "{queue}");
    }
}

#[tokio::test]
#[ignore]
async fn bull_waiting_jobs_come_next_first() {
    let session = seeded().await;
    for queue in BULL {
        let ids: Vec<String> = listed(&session, queue, JobState::Waiting).await.into_iter().map(|j| j.id).collect();
        assert_eq!(ids, ["4", "5"], "{queue}");
        assert!(session.jobs("bull".into(), queue.into(), JobState::Waiting, 50).await.unwrap().is_empty());
    }
}

#[tokio::test]
#[ignore]
async fn bull_an_oversized_field_and_a_vanished_job() {
    let (mut admin, p) = (admin(0).await, prefix("big"));
    let (hash, wait) = (format!("{p}:q:7"), format!("{p}:q:wait"));
    write(&mut admin, &["HSET", &hash, "data", &"x".repeat(2 * 1_048_576), "name", "big"]).await;
    write(&mut admin, &["RPUSH", &wait, "gone", "7"]).await;
    for key in [&hash, &wait] {
        write(&mut admin, &["EXPIRE", key, "300"]).await;
    }
    let session = RedisSession::connect(reader()).await.unwrap();
    let job = session.job(p.clone(), "q".into(), "7".into()).await.unwrap().unwrap();
    assert_eq!((job.data.text.as_str(), job.data.cut), ("too large to show (2097152 bytes)", true));
    assert_eq!(job.options, plain(""));
    let jobs = session.jobs(p.clone(), "q".into(), JobState::Waiting, 0).await.unwrap();
    assert_eq!(jobs.iter().map(|j| (j.id.as_str(), j.missing)).collect::<Vec<_>>(), [("7", false), ("gone", true)]);
    assert!(session.job(p, "q".into(), "nope".into()).await.unwrap().is_none());
}

/// Bytes the server has sent to all clients so far.
async fn sent(conn: &mut ::redis::aio::MultiplexedConnection) -> u64 {
    let info: String = ::redis::cmd("INFO").arg("stats").query_async(conn).await.unwrap();
    let line = info.lines().find_map(|l| l.strip_prefix("total_net_output_bytes:")).unwrap();
    line.trim().parse().unwrap()
}

#[tokio::test]
#[ignore]
async fn large_elements_are_not_all_downloaded() {
    let (mut admin, p) = (admin(0).await, prefix("heavy"));
    let big = "x".repeat(512 * 1024);
    let keys = ["list", "set", "zset", "hash", "stream"].map(|kind| format!("{p}:{kind}"));
    let [list, set, zset, hash, stream] = &keys;
    for n in 0..40 {
        let (member, n) = (format!("{n}{big}"), n.to_string());
        write(&mut admin, &["RPUSH", list, &member]).await;
        write(&mut admin, &["SADD", set, &member]).await;
        write(&mut admin, &["ZADD", zset, &n, &member]).await;
        write(&mut admin, &["HSET", hash, &n, &big]).await;
        write(&mut admin, &["XADD", stream, "*", "f", &big]).await;
    }
    for key in &keys {
        write(&mut admin, &["EXPIRE", key, "300"]).await;
    }
    let session = RedisSession::connect(reader()).await.unwrap();
    for key in &keys {
        let before = sent(&mut admin).await;
        let detail = session.key(key.clone().into_bytes()).await.unwrap().unwrap();
        // 20 MB are stored; other tests add a little to what the server sends meanwhile.
        let downloaded = sent(&mut admin).await - before;
        assert!(downloaded < 10 * 1_048_576, "{key}: {downloaded} bytes");
        let shown = match detail.value {
            RedisValue::Items { items } => items.len(),
            RedisValue::Scored { items } => items.len(),
            RedisValue::Fields { fields } => fields.len(),
            RedisValue::Entries { entries } => entries.len(),
            other => panic!("{other:?}"),
        };
        assert!((1..=10).contains(&shown) && detail.more && detail.size == 40, "{key}: {shown}");
    }
    for key in &keys {
        write(&mut admin, &["DEL", key]).await;
    }
}
