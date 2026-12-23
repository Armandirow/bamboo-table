//! Reading the keys Bull and BullMQ keep their queues in.

use ::redis::{Value, cmd};

use super::keys::{RedisText, TEXT, command, parse, text};
use super::RedisSession;
use crate::CoreError;

const PAGE: u64 = 50;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum JobState {
    Waiting,
    Active,
    Delayed,
    Completed,
    Failed,
    Paused,
    Prioritized,
    WaitingChildren,
}

const STATES: [JobState; 8] = [
    JobState::Waiting,
    JobState::Active,
    JobState::Delayed,
    JobState::Completed,
    JobState::Failed,
    JobState::Paused,
    JobState::Prioritized,
    JobState::WaitingChildren,
];

#[derive(Debug, uniffi::Record)]
pub struct QueuePage {
    pub names: Vec<String>,
    /// Where to continue; 0 when the whole keyspace was seen.
    pub cursor: u64,
}

#[derive(Debug, uniffi::Record)]
pub struct StateCount {
    pub state: JobState,
    pub count: u64,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct JobSummary {
    pub id: String,
    pub name: String,
    pub created_ms: Option<u64>,
    pub finished_ms: Option<u64>,
    pub delayed_until_ms: Option<u64>,
    pub attempts: u32,
    /// The first line of why it failed.
    pub error: Option<String>,
    /// The id is listed but the job itself is gone.
    pub missing: bool,
}

#[derive(Debug, uniffi::Record)]
pub struct JobDetail {
    pub summary: JobSummary,
    pub data: RedisText,
    pub options: RedisText,
    pub progress: RedisText,
    pub return_value: RedisText,
    pub failure: RedisText,
    pub stacktrace: RedisText,
    pub processed_ms: Option<u64>,
}

/// One queue's keys, and whether its paused jobs stay in `wait` (BullMQ 6; 5 moves them to `paused`).
struct Queue {
    base: String,
    paused_in_place: bool,
}

impl Queue {
    fn key(&self, part: &str) -> Vec<u8> {
        format!("{}:{part}", self.base).into_bytes()
    }

    /// The key holding the ids of a state, and whether it is a list.
    fn source(&self, state: JobState) -> Option<(Vec<u8>, bool)> {
        let (part, list) = match state {
            JobState::Waiting if self.paused_in_place => return None,
            JobState::Waiting => ("wait", true),
            JobState::Paused if self.paused_in_place => ("wait", true),
            JobState::Paused => ("paused", true),
            JobState::Active => ("active", true),
            JobState::Delayed => ("delayed", false),
            JobState::Completed => ("completed", false),
            JobState::Failed => ("failed", false),
            JobState::Prioritized => ("prioritized", false),
            JobState::WaitingChildren => ("waiting-children", false),
        };
        Some((self.key(part), list))
    }
}

/// Some BullMQ versions keep a marker among the waiting ids.
fn is_marker(id: &str) -> bool {
    id.starts_with("0:")
}

fn number(value: Option<Vec<u8>>) -> Option<u64> {
    std::str::from_utf8(&value?).ok()?.parse().ok()
}

/// The prefix as SCAN's pattern takes it literally.
fn literal(text: &str) -> String {
    text.chars().flat_map(|c| matches!(c, '*' | '?' | '[' | ']' | '\\').then_some('\\').into_iter().chain([c])).collect()
}

impl RedisSession {
    async fn queue(&self, prefix: &str, name: &str) -> Result<Queue, CoreError> {
        let base = format!("{prefix}:{name}");
        let mut paused = command("HGET", format!("{base}:meta").as_bytes());
        paused.arg("paused");
        let paused: Option<Vec<u8>> = self.one(paused).await?;
        let moved = command("LLEN", format!("{base}:paused").as_bytes());
        let paused_in_place = paused.is_some() && self.one::<u64>(moved).await? == 0;
        Ok(Queue { base, paused_in_place })
    }

    async fn ids(&self, queue: &Queue, state: JobState, offset: u64) -> Result<Vec<String>, CoreError> {
        let Some((key, list)) = queue.source(state) else { return Ok(Vec::new()) };
        let (first, last) = (offset as i64, (offset + PAGE) as i64 - 1);
        // New jobs are pushed on the left, so the next to run is at the right end.
        let from_tail = matches!(state, JobState::Waiting | JobState::Paused);
        let newest_first = matches!(state, JobState::Completed | JobState::Failed);
        let mut read = command(
            match (list, newest_first) {
                (true, _) => "LRANGE",
                (false, true) => "ZREVRANGE",
                (false, false) => "ZRANGE",
            },
            &key,
        );
        if from_tail {
            read.arg(-last - 1).arg(-first - 1);
        } else {
            read.arg(first).arg(last);
        }
        let mut ids: Vec<String> = self.one(read).await?;
        if from_tail {
            ids.reverse();
        }
        ids.retain(|id| !is_marker(id));
        Ok(ids)
    }

    /// Each field of each hash, skipping those too large to show.
    async fn fields(&self, keys: &[Vec<u8>], names: &[&str]) -> Result<Vec<Vec<Field>>, CoreError> {
        let mut sizes = Vec::new();
        for key in keys {
            for name in names {
                let mut size = command("HSTRLEN", key);
                size.arg(*name);
                sizes.push(size);
            }
        }
        let sizes: Vec<u64> = self.read(sizes).await?;
        let mut reads = Vec::new();
        for (index, size) in sizes.iter().enumerate() {
            if *size <= TEXT as u64 {
                let mut read = command("HGET", &keys[index / names.len()]);
                read.arg(names[index % names.len()]);
                reads.push(read);
            }
        }
        let mut values = if reads.is_empty() { Vec::new() } else { self.read::<Value>(reads).await? }.into_iter();
        let mut all = Vec::new();
        for size in sizes {
            all.push(if size > TEXT as u64 {
                Field::TooLarge(size)
            } else {
                Field::Value(parse(values.next().unwrap_or(Value::Nil))?)
            });
        }
        Ok(all.chunks(names.len()).map(<[Field]>::to_vec).collect())
    }

    async fn summaries(&self, queue: &Queue, ids: Vec<String>) -> Result<Vec<JobSummary>, CoreError> {
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let keys: Vec<Vec<u8>> = ids.iter().map(|id| queue.key(id)).collect();
        let exists: Vec<bool> = self.read(keys.iter().map(|key| command("EXISTS", key)).collect()).await?;
        let found = self.fields(&keys, &["name", "timestamp", "finishedOn", "attemptsMade", "atm", "failedReason"]).await?;
        let delayed = queue.key("delayed");
        let scores = ids
            .iter()
            .map(|id| {
                let mut score = command("ZSCORE", &delayed);
                score.arg(id);
                score
            })
            .collect();
        let scores: Vec<Option<f64>> = self.read(scores).await?;
        Ok(ids
            .into_iter()
            .zip(exists)
            .zip(found)
            .zip(scores)
            .map(|(((id, exists), fields), score)| {
                let [name, created, finished, attempts, atm, failure] = <[Field; 6]>::try_from(fields).unwrap_or_default();
                let error = failure.text();
                let error = error.text.lines().next().map(|line| line.chars().take(300).collect());
                JobSummary {
                    id,
                    name: name.text().text,
                    created_ms: number(created.bytes()),
                    finished_ms: number(finished.bytes()),
                    // The score holds the time and, below it, a counter.
                    delayed_until_ms: score.map(|s| (s / 4096.0) as u64),
                    attempts: number(attempts.bytes()).or(number(atm.bytes())).unwrap_or(0) as u32,
                    error,
                    missing: !exists,
                }
            })
            .collect())
    }
}

/// A field of a job's hash as fetched.
#[derive(Clone)]
enum Field {
    Value(Option<Vec<u8>>),
    TooLarge(u64),
}

impl Default for Field {
    fn default() -> Self {
        Field::Value(None)
    }
}

impl Field {
    fn text(&self) -> RedisText {
        match self {
            Field::Value(value) => text(value.as_deref().unwrap_or_default(), TEXT),
            Field::TooLarge(size) => {
                RedisText { text: format!("too large to show ({size} bytes)"), binary: false, cut: true }
            }
        }
    }

    fn bytes(self) -> Option<Vec<u8>> {
        match self {
            Field::Value(value) => value,
            Field::TooLarge(_) => None,
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl RedisSession {
    /// One step through the keyspace, naming the queues it came across.
    pub async fn scan_queues(&self, prefix: String, cursor: u64) -> Result<QueuePage, CoreError> {
        let mut scan = cmd("SCAN");
        // Every queue has an `id` counter (Bull) or a `meta` hash (BullMQ).
        scan.arg(cursor).arg("MATCH").arg(format!("{}:*:[im]*", literal(&prefix))).arg("COUNT").arg(1000);
        let (cursor, keys): (u64, Vec<Vec<u8>>) = self.one(scan).await?;
        let mut names: Vec<String> = keys
            .iter()
            .filter_map(|key| {
                let name = std::str::from_utf8(key).ok()?.strip_prefix(&prefix)?.strip_prefix(':')?;
                name.strip_suffix(":id").or_else(|| name.strip_suffix(":meta")).map(String::from)
            })
            .collect();
        names.sort();
        names.dedup();
        Ok(QueuePage { names, cursor })
    }

    pub async fn queue_counts(&self, prefix: String, queue: String) -> Result<Vec<StateCount>, CoreError> {
        let queue = self.queue(&prefix, &queue).await?;
        let sources = STATES.map(|state| queue.source(state));
        let reads = sources
            .iter()
            .flatten()
            .map(|(key, list)| command(if *list { "LLEN" } else { "ZCARD" }, key))
            .collect();
        let mut counts = self.read::<u64>(reads).await?.into_iter();
        let mut all: Vec<StateCount> = STATES
            .iter()
            .zip(&sources)
            .map(|(state, source)| {
                let count = source.as_ref().and_then(|_| counts.next()).unwrap_or(0);
                StateCount { state: *state, count }
            })
            .collect();
        // A marker sits at one end of the waiting list and is not a job.
        for (state, count) in all.iter_mut().map(|c| (c.state, &mut c.count)) {
            let holds_markers = matches!(state, JobState::Waiting | JobState::Paused);
            let Some((key, _)) = queue.source(state).filter(|_| holds_markers && *count > 0) else { continue };
            let ends = [0, -1].map(|index| {
                let mut read = command("LINDEX", &key);
                read.arg(index);
                read
            });
            let ends: Vec<Option<String>> = self.read(ends.to_vec()).await?;
            let markers = ends.iter().take((*count).min(2) as usize).flatten().filter(|id| is_marker(id)).count();
            *count -= markers as u64;
        }
        Ok(all)
    }

    /// A page of 50 jobs: waiting ones next to run first, finished ones newest first.
    pub async fn jobs(
        &self,
        prefix: String,
        queue: String,
        state: JobState,
        offset: u64,
    ) -> Result<Vec<JobSummary>, CoreError> {
        let queue = self.queue(&prefix, &queue).await?;
        let ids = self.ids(&queue, state, offset).await?;
        self.summaries(&queue, ids).await
    }

    /// None when there is no such job.
    pub async fn job(&self, prefix: String, queue: String, id: String) -> Result<Option<JobDetail>, CoreError> {
        let queue = self.queue(&prefix, &queue).await?;
        let key = queue.key(&id);
        let Some(summary) = self.summaries(&queue, vec![id]).await?.pop().filter(|s| !s.missing) else {
            return Ok(None);
        };
        let names = ["data", "opts", "progress", "returnvalue", "failedReason", "stacktrace", "processedOn"];
        let fields = self.fields(&[key], &names).await?.pop().unwrap_or_default();
        let [data, options, progress, return_value, failure, stacktrace, processed] =
            <[Field; 7]>::try_from(fields).unwrap_or_default();
        Ok(Some(JobDetail {
            summary,
            data: data.text(),
            options: options.text(),
            progress: progress.text(),
            return_value: return_value.text(),
            failure: failure.text(),
            stacktrace: stacktrace.text(),
            processed_ms: number(processed.bytes()),
        }))
    }
}
