//! Against the throwaway server of `scripts/test-db.sh`.

use super::*;
use crate::CoreError;
use crate::tunnel::TunnelConfig;

/// A server-side role that cannot write, so a test fails if the app tries to.
fn reader() -> ElasticConfig {
    ElasticConfig {
        host: "127.0.0.1".into(),
        port: 39200,
        user: Some("reader".into()),
        password: Some("reader-pw".into()),
        tls: false,
        tunnel: None,
    }
}

async fn admin(method: &str, path: &str, body: &str) -> String {
    let answer = reqwest::Client::new()
        .request(method.parse().unwrap(), format!("http://127.0.0.1:39200/{path}"))
        .basic_auth("elastic", Some("bamboo-test-pw"))
        .header("Content-Type", "application/json")
        .body(body.to_string())
        .send()
        .await
        .expect("scripts/test-db.sh up");
    answer.text().await.unwrap()
}

/// An index of its own with three documents.
async fn seeded(name: &str) -> (String, std::sync::Arc<ElasticSession>) {
    let index = format!("t-{name}-{}", std::process::id());
    admin("DELETE", &index, "").await;
    let mapping = r#"{"mappings":{"properties":{"status":{"type":"keyword"},"total":{"type":"long"},
        "who":{"properties":{"city":{"type":"keyword"}}}}}}"#;
    admin("PUT", &index, mapping).await;
    for (id, doc) in [
        (1, r#"{"status":"paid","total":9007199254740993,"who":{"city":"Lyon"}}"#),
        (2, r#"{"status":"failed","total":2,"note":"late"}"#),
        (3, r#"{"status":"paid","total":3}"#),
    ] {
        admin("PUT", &format!("{index}/_doc/{id}?refresh=true"), doc).await;
    }
    (index, ElasticSession::connect(reader()).await.unwrap())
}

#[test]
fn only_reads_are_on_the_list() {
    let reads = [
        ("GET", ""), ("HEAD", "orders"), ("GET", "orders"), ("GET", "_cat/indices"), ("GET", "_cluster/health"),
        ("GET", "_nodes/stats"), ("GET", "orders/_search"), ("POST", "orders/_search"), ("POST", "_search"),
        ("POST", "a,b*/_count"), ("GET", "orders/_mapping"), ("GET", "orders/_settings"), ("GET", "orders/_doc/7"),
        ("HEAD", "orders/_doc/7"), ("GET", "orders/_source/7"), ("POST", "orders/_explain/7"),
        ("POST", "_analyze"), ("POST", "orders/_validate/query"), ("POST", "_mget"), ("GET", "_alias"),
        ("GET", "_index_template/x"), ("GET", "orders/_stats"), ("POST", "orders/_field_caps"),
    ];
    for (method, path) in reads {
        assert!(allowed(method, path), "{method} {path}");
    }
    let writes = [
        ("PUT", "orders"), ("DELETE", "orders"), ("POST", "orders"), ("POST", "orders/_doc"),
        ("POST", "orders/_doc/7"), ("PUT", "orders/_doc/7"), ("DELETE", "orders/_doc/7"), ("POST", "_bulk"),
        ("GET", "_bulk"), ("POST", "orders/_update/7"), ("POST", "orders/_update_by_query"),
        ("POST", "orders/_delete_by_query"), ("GET", "_refresh"), ("GET", "orders/_refresh"), ("GET", "_flush"),
        ("POST", "orders/_forcemerge"), ("POST", "orders/_close"), ("POST", "_cluster/reroute"),
        ("POST", "_aliases"), ("POST", "orders/_mapping"), ("POST", "orders/_settings"), ("POST", "_reindex"),
        ("POST", "orders/_pit"), ("POST", "_search/scroll"), ("GET", "_search/scroll"), ("POST", "_async_search"),
        ("POST", "_nodes/reload_secure_settings"), ("POST", "_tasks/x/_cancel"), ("GET", "../_bulk"),
        ("GET", "orders/../_refresh"), ("GET", "orders/%2e%2e"), ("GET", "orders/_search#x"),
        ("GET", "a b/_search"), ("POST", "orders//_analyze"), ("POST", "orders//_field_caps"), ("GET", "orders\\_refresh"), ("TRACE", ""),
    ];
    for (method, path) in writes {
        assert!(!allowed(method, path), "{method} {path}");
    }
}

#[tokio::test]
#[ignore]
async fn connects_and_refuses_a_wrong_password() {
    let session = ElasticSession::connect(reader()).await.unwrap();
    assert_eq!(session.version(), "7.17.23");
    assert!(["green", "yellow"].contains(&session.health().await.unwrap().as_str()));
    let wrong = ElasticConfig { password: Some("nope".into()), ..reader() };
    assert!(matches!(ElasticSession::connect(wrong).await, Err(CoreError::Auth { .. })));
}

#[tokio::test]
#[ignore]
async fn an_api_key_logs_in() {
    let made = admin("POST", "_security/api_key", r#"{"name":"t","expiration":"5m"}"#).await;
    let made: serde_json::Value = serde_json::from_str(&made).unwrap();
    let key = made["encoded"].as_str().unwrap().to_string();
    let config = ElasticConfig { user: None, password: Some(key), ..reader() };
    ElasticSession::connect(config).await.unwrap();
}

#[tokio::test]
#[ignore]
async fn lists_indices_and_fields() {
    let (index, session) = seeded("list").await;
    let listed = session.indices().await.unwrap();
    let mine = listed.iter().find(|i| i.name == index).unwrap();
    assert_eq!(mine.docs, 3);
    assert!(mine.bytes > 0 && ["green", "yellow"].contains(&mine.health.as_str()));
    let fields = session.fields(index.clone()).await.unwrap();
    let shown: Vec<(&str, &str)> = fields.iter().map(|f| (f.name.as_str(), f.kind.as_str())).collect();
    assert_eq!(
        shown,
        [("note", "text"), ("note.keyword", "keyword"), ("status", "keyword"), ("total", "long"), ("who.city", "keyword")]
    );
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn searches_and_keeps_numbers_whole() {
    let (index, session) = seeded("search").await;
    let all = session.search(index.clone(), String::new(), 0).await.unwrap();
    assert_eq!((all.total, all.at_least, all.hits.len()), (3, false, 3));
    assert_eq!(all.columns, ["status", "total", "who", "note"]);
    let first = all.hits.iter().find(|h| h.id == "1").unwrap();
    assert_eq!(first.cells[1].as_deref(), Some("9007199254740993"));
    assert_eq!(first.cells[2].as_deref(), Some(r#"{"city":"Lyon"}"#));
    assert_eq!(first.cells[3], None);
    assert!(first.source.contains("\"city\": \"Lyon\""));

    let paid = session.search(index.clone(), "status:paid".into(), 0).await.unwrap();
    assert_eq!(paid.total, 2);
    assert!(session.search(index.clone(), String::new(), 50).await.unwrap().hits.is_empty());
    let bad = session.search(index.clone(), "status:(".into(), 0).await;
    assert!(matches!(&bad, Err(CoreError::Database { message }) if message.contains("parse")), "{:?}", bad.err());
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn sends_read_requests_only() {
    let (index, session) = seeded("request").await;
    let body = r#"{"query":{"term":{"status":"failed"}}}"#;
    let answer = session.request("POST".into(), format!("/{index}/_search?size=1"), body.into()).await.unwrap();
    assert_eq!((answer.status, answer.cut), (200, false));
    assert!(answer.body.contains("\"note\": \"late\""), "{}", answer.body);

    let missing = session.request("GET".into(), "nothing-here/_search".into(), String::new()).await.unwrap();
    assert_eq!(missing.status, 404);
    let table = session.request("GET".into(), "_cat/health?v".into(), String::new()).await.unwrap();
    assert!(table.body.contains("status"), "{}", table.body);

    for (method, path) in [("DELETE", index.clone()), ("GET", format!("{index}/_search?scroll=1m"))] {
        let refused = session.request(method.into(), path, String::new()).await;
        assert!(matches!(refused, Err(CoreError::InvalidInput { .. })), "{method}");
    }
    assert!(admin("GET", &format!("{index}/_count"), "").await.contains("\"count\":3"));
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn a_huge_answer_is_cut() {
    let (index, session) = seeded("huge").await;
    let big = format!(r#"{{"note":"{}"}}"#, "x".repeat(6 * 1_048_576));
    admin("PUT", &format!("{index}/_doc/9?refresh=true"), &big).await;
    let answer = session.request("GET".into(), format!("{index}/_doc/9"), String::new()).await.unwrap();
    assert!(answer.cut);
    assert!(answer.body.len() <= 5 * 1_048_576);
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn connects_through_the_tunnel() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/target/test-ssh");
    let copy = format!("{dir}/config-es-{}", std::process::id());
    std::fs::copy(format!("{dir}/config"), &copy).expect("scripts/test-db.sh up");
    let tunnel = TunnelConfig { host: "testssh".into(), user: None, port: None, config_file: Some(copy) };
    let config = ElasticConfig { host: "bambootable-test-es".into(), port: 9200, tunnel: Some(tunnel), ..reader() };
    ElasticSession::connect(config).await.unwrap().health().await.unwrap();
}

#[tokio::test]
#[ignore]
async fn query_parameters_cannot_change_the_server() {
    let (index, session) = seeded("params").await;
    for query in ["size=1;scroll=1m", "scroll=1m", "size=1&refresh=true&realtime=false", "%73croll=1m", "source={}"] {
        let answer = session.request("GET".into(), format!("{index}/_search?{query}"), String::new()).await;
        assert!(matches!(answer, Err(CoreError::InvalidInput { .. })), "{query}");
    }
    let encoded = format!("{index}/_search?q=status%3Apaid&size=1&filter_path=hits.total");
    assert_eq!(session.request("GET".into(), encoded, String::new()).await.unwrap().status, 200);
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn a_page_of_large_documents_still_shows() {
    let (index, session) = seeded("large").await;
    let note = "x".repeat(450 * 1024);
    let lines: String = (10..57).map(|i| format!("{{\"index\":{{\"_id\":\"{i}\"}}}}\n{{\"note\":\"{note}\"}}\n")).collect();
    admin("POST", &format!("{index}/_bulk?refresh=true"), &lines).await;
    let page = session.search(index.clone(), String::new(), 0).await.unwrap();
    assert_eq!((page.total, page.hits.len()), (50, 50));
    assert!(page.hits.iter().any(|h| h.source.contains("xxxx")));
    assert!(page.hits.iter().any(|h| h.source.contains("too large")));
    assert!(page.hits.iter().map(|h| h.source.len()).sum::<usize>() < 12 * 1_048_576);
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn a_long_indented_answer_stays_indented() {
    let (index, session) = seeded("indent").await;
    let many = format!("{{\"n\":[{}]}}", vec!["1"; 700_000].join(","));
    admin("PUT", &format!("{index}/_doc/9?refresh=true"), &many).await;
    let answer = session.request("GET".into(), format!("{index}/_doc/9"), String::new()).await.unwrap();
    assert!(answer.cut && answer.body.len() <= 5 * 1_048_576);
    assert!(answer.body.lines().count() > 1000);
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn an_account_without_cluster_rights_connects() {
    admin("PUT", "_security/role/t_indices_only", r#"{"indices":[{"names":["*"],"privileges":["read"]}]}"#).await;
    admin("PUT", "_security/user/t_narrow", r#"{"password":"narrow-pw","roles":["t_indices_only"]}"#).await;
    let config = ElasticConfig { user: Some("t_narrow".into()), password: Some("narrow-pw".into()), ..reader() };
    assert_eq!(ElasticSession::connect(config).await.unwrap().version(), "unknown");
}

/// The server is plain HTTP, so TLS must fail: but in the handshake, not by looking the name up here.
#[tokio::test]
#[ignore]
async fn tls_through_the_tunnel_keeps_the_server_name() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/target/test-ssh");
    let copy = format!("{dir}/config-estls-{}", std::process::id());
    std::fs::copy(format!("{dir}/config"), &copy).expect("scripts/test-db.sh up");
    let tunnel = TunnelConfig { host: "testssh".into(), user: None, port: None, config_file: Some(copy) };
    let config =
        ElasticConfig { host: "bambootable-test-es".into(), port: 9200, tls: true, tunnel: Some(tunnel), ..reader() };
    let failed = ElasticSession::connect(config).await.err().unwrap();
    let CoreError::Unreachable { message } = failed else { panic!("{failed:?}") };
    assert!(!message.contains("lookup"), "{message}");
}

#[tokio::test]
#[ignore]
async fn very_long_numbers_are_not_rounded() {
    let (index, session) = seeded("numbers").await;
    let doc = r#"{"big":123456789012345678901234567890,"fine":0.1234567890123456789012345}"#;
    let mapping = r#"{"properties":{"big":{"type":"double"},"fine":{"type":"double"}}}"#;
    admin("PUT", &format!("{index}/_mapping"), mapping).await;
    admin("PUT", &format!("{index}/_doc/9?refresh=true"), doc).await;
    let answer = session.request("GET".into(), format!("{index}/_doc/9"), String::new()).await.unwrap();
    let found = session.search(index.clone(), "_id:9".into(), 0).await.unwrap();
    for number in ["123456789012345678901234567890", "0.1234567890123456789012345"] {
        assert!(answer.body.contains(number), "{}", answer.body);
        assert!(found.hits[0].source.contains(number), "{}", found.hits[0].source);
        assert!(found.hits[0].cells.iter().flatten().any(|c| c == number), "{:?}", found.hits[0].cells);
    }
    admin("DELETE", &index, "").await;
}

#[tokio::test]
#[ignore]
async fn every_field_of_a_wide_document_gets_a_column() {
    let (index, session) = seeded("wide").await;
    let fields: Vec<String> = (0..60).map(|i| format!("\"f{i}\":{i}")).collect();
    admin("PUT", &format!("{index}/_doc/9?refresh=true"), &format!("{{{}}}", fields.join(","))).await;
    let found = session.search(index.clone(), "_id:9".into(), 0).await.unwrap();
    assert_eq!(found.columns.len(), 60);
    admin("DELETE", &index, "").await;
}
