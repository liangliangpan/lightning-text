//! Host-local token ledger queries. Aggregates run on demand and use the single
//! `token_usage_at` index; no background work is scheduled and session deletion
//! never removes history.
use super::*;
use rusqlite::{params, types::Value as Sql};

const SUPPORTED: [&str; 6] = [
    "codex",
    "dsh",
    "dsh-desktop",
    "antigravity",
    "opencode",
    "claude",
];
const UNSUPPORTED: [&str; 2] = ["qoder", "pi"];
const TOKEN_MAX: u64 = 1_000_000_000_000;
const LEDGER_MAX: usize = 200;

#[derive(Clone, Copy, Default)]
struct Counts {
    input: u64,
    cached: u64,
    output: u64,
    turns: u64,
    sessions: u64,
    calls: u64,
}
impl Counts {
    fn total(self) -> u64 {
        self.input.saturating_add(self.output)
    }
    fn add(&mut self, other: Self) {
        self.input = self.input.saturating_add(other.input);
        self.cached = self.cached.saturating_add(other.cached);
        self.output = self.output.saturating_add(other.output);
        self.turns = self.turns.saturating_add(other.turns);
        self.sessions = self.sessions.saturating_add(other.sessions);
        self.calls = self.calls.saturating_add(other.calls);
    }
    fn json(self) -> V {
        json!({
            "input": self.input, "cached": self.cached, "output": self.output,
            "total": self.total(), "turns": self.turns, "sessions": self.sessions,
            "calls": self.calls
        })
    }
}
fn truncate(value: &str, limit: usize) -> String {
    value
        .chars()
        .filter(|c| !c.is_control())
        .take(limit)
        .collect()
}
fn amount(row: &V, key: &str) -> u64 {
    let value = &row[key];
    value
        .as_u64()
        .or_else(|| value.as_i64().map(|n| n.max(0) as u64))
        .or_else(|| value.as_f64().map(|n| n.max(0.0) as u64))
        .unwrap_or(0)
}
fn counts(row: &V) -> Counts {
    Counts {
        input: amount(row, "input"),
        cached: amount(row, "cached"),
        output: amount(row, "output"),
        turns: amount(row, "turns"),
        sessions: amount(row, "sessions"),
        calls: amount(row, "calls"),
    }
}

impl Workspace {
    pub(super) fn record_usage(&self, id: &str, event: &V) -> Res<()> {
        let harness = event["harness"].as_str().unwrap_or("");
        if !SUPPORTED.contains(&harness) {
            return Ok(());
        }
        let input = event["input"].as_u64().unwrap_or(0).min(TOKEN_MAX);
        let output = event["output"].as_u64().unwrap_or(0).min(TOKEN_MAX);
        if input == 0 && output == 0 {
            return Ok(());
        }
        let cached = event["cached"]
            .as_u64()
            .unwrap_or(0)
            .min(TOKEN_MAX)
            .min(input);
        let info = self
            .store
            .run("SELECT title, model FROM sessions WHERE id=?", [id])?
            .into_iter()
            .next();
        let (title, session_model) = match info {
            Some(row) => (
                row["title"].as_str().unwrap_or("").to_owned(),
                row["model"].as_str().unwrap_or("").to_owned(),
            ),
            None => (String::new(), String::new()),
        };
        let event_model = event["model"].as_str().unwrap_or("");
        let mut model = if event_model.is_empty() {
            session_model.clone()
        } else {
            event_model.to_owned()
        };
        if matches!(harness, "dsh" | "dsh-desktop") {
            // Assistant messages and compaction summaries use different shapes.
            // Preserve a reported provider even when the selected route differs.
            if let Some(pair) = crate::providers::model_key(&model) {
                model = json!(pair).to_string();
            } else if !model.is_empty() {
                let reported = event["provider"].as_str().filter(|p| !p.is_empty());
                let route = crate::providers::model_key(&session_model);
                let matched = route.as_ref().filter(|[_, id]| id == &model);
                if let Some(provider) = reported.or_else(|| matched.map(|p| p[0].as_str())) {
                    let key = json!([provider, model]).to_string();
                    if key.chars().count() <= 256 {
                        model = key;
                    }
                }
            }
        }
        let turn = event["turn"].as_str().unwrap_or("");
        self.store.run(
            "INSERT INTO token_usage(at,harness,model,session_id,title,turn,input,cached,output) VALUES(?,?,?,?,?,?,?,?,?)",
            params![
                now(),
                harness,
                truncate(&model, 256),
                id,
                truncate(&title, 512),
                truncate(turn, 128),
                input as i64,
                cached as i64,
                output as i64
            ],
        )?;
        Ok(())
    }

    fn token_query(&self, sql: &str, args: &[Sql]) -> Res<Vec<V>> {
        self.store
            .run(sql, rusqlite::params_from_iter(args.iter().cloned()))
    }

    pub(super) fn token_usage(&self, o: &V) -> Res<V> {
        self.token_report(o, None)
    }

    pub(crate) fn token_report(&self, o: &V, scope: Option<String>) -> Res<V> {
        // Restricted clients get only the sessions visible to that grant.
        // Apply the predicate before grouping, including prior periods.
        let scope_sql = if scope.is_some() {
            " AND t.session_id IN (SELECT value FROM json_each(?))"
        } else {
            ""
        };
        let range = string(o, "range", Some("7d"), 16)?;
        if !matches!(range.as_str(), "today" | "7d" | "30d" | "all") {
            return Err(INVALID.into());
        }
        // Local calendar boundaries come from SQLite so DST changes are respected.
        let bounds = self
            .store
            .run(
                "SELECT date('now','localtime') AS hostDay,
                        CAST(strftime('%H','now','localtime') AS INTEGER) AS hostHour,
                        CAST(strftime('%s','now','localtime','start of day','utc') AS REAL) AS today,
                        CAST(strftime('%s','now','localtime','start of day','+1 day','utc') AS REAL) AS tomorrow,
                        CAST(strftime('%s','now','localtime','start of day','-1 day','utc') AS REAL) AS yesterday,
                        CAST(strftime('%s','now','localtime','start of day','-6 days','utc') AS REAL) AS week,
                        CAST(strftime('%s','now','localtime','start of day','-13 days','utc') AS REAL) AS weekPrev,
                        CAST(strftime('%s','now','localtime','start of day','-29 days','utc') AS REAL) AS month,
                        CAST(strftime('%s','now','localtime','start of day','-59 days','utc') AS REAL) AS monthPrev",
                [],
            )?
            .into_iter()
            .next()
            .ok_or_else(|| INVALID.to_owned())?;
        let bound =
            |key: &str| -> Res<f64> { bounds[key].as_f64().ok_or_else(|| INVALID.to_owned()) };
        let (today, tomorrow) = (bound("today")?, bound("tomorrow")?);
        let (start, end, prev, bucket, days) = match range.as_str() {
            "today" => (
                today,
                tomorrow,
                Some((bound("yesterday")?, today)),
                "hour",
                1i64,
            ),
            "7d" => (
                bound("week")?,
                tomorrow,
                Some((bound("weekPrev")?, bound("week")?)),
                "day",
                7,
            ),
            "30d" => (
                bound("month")?,
                tomorrow,
                Some((bound("monthPrev")?, bound("month")?)),
                "day",
                30,
            ),
            "all" => (0.0, tomorrow, None, "week", 0),
            _ => return Err(INVALID.into()),
        };
        let filter = if o["harness"].is_null() {
            None
        } else {
            let value = string(o, "harness", Some(""), 32)?;
            if value.is_empty() {
                None
            } else if SUPPORTED.contains(&value.as_str()) {
                Some(value)
            } else {
                return Err(INVALID.into());
            }
        };
        let filter_sql = if filter.is_some() {
            " AND t.harness=?"
        } else {
            ""
        };
        let args = |start: f64, end: f64, extra: Option<&str>| -> Vec<Sql> {
            let mut values = vec![Sql::Real(start), Sql::Real(end)];
            if let Some(ids) = &scope {
                values.push(Sql::Text(ids.clone()));
            }
            if let Some(h) = extra {
                values.push(Sql::Text(h.to_owned()));
            }
            values
        };
        let filter_arg = filter.as_deref();
        // The harness breakdown always covers every supported harness so the
        // filter can be toggled without losing the other shares.
        let summary_sql = format!("SELECT t.harness AS harness, COALESCE(SUM(t.input),0) AS input,
                    COALESCE(SUM(t.cached),0) AS cached, COALESCE(SUM(t.output),0) AS output,
                    COUNT(DISTINCT CASE WHEN t.turn<>'' AND t.turn<>'0' THEN t.session_id||':'||t.turn END) AS turns,
                    COUNT(DISTINCT t.session_id) AS sessions, COUNT(*) AS calls
             FROM token_usage t
             WHERE t.at>=? AND t.at<?{scope_sql} AND t.harness IN ('codex','dsh','dsh-desktop','antigravity','opencode','claude')
             GROUP BY t.harness");
        let summary_rows = self.token_query(&summary_sql, &args(start, end, None))?;
        let previous_sql = summary_sql.replacen(
            "GROUP BY t.harness",
            &format!("{filter_sql} GROUP BY t.harness"),
            1,
        );
        let mut by_harness: HashMap<&str, Counts> = HashMap::new();
        let mut overall = Counts::default();
        for row in &summary_rows {
            let Some(harness) = row["harness"].as_str() else {
                continue;
            };
            let Some(key) = SUPPORTED.iter().find(|id| **id == harness) else {
                continue;
            };
            let value = counts(row);
            by_harness.insert(key, value);
            overall.add(value);
        }
        let harnesses: Vec<V> = SUPPORTED
            .iter()
            .map(|id| {
                let value = by_harness.get(id).copied().unwrap_or_default();
                let mut row = value.json();
                row["id"] = json!(id);
                row
            })
            .collect();
        let selected = filter
            .as_deref()
            .map(|id| by_harness.get(id).copied().unwrap_or_default())
            .unwrap_or(overall);
        let previous = match prev {
            Some((pstart, pend)) => {
                let values = args(pstart, pend, filter_arg);
                let rows = self.token_query(&previous_sql, &values)?;
                if rows.is_empty() {
                    V::Null
                } else {
                    let mut total = Counts::default();
                    for row in rows {
                        total.add(counts(&row));
                    }
                    total.json()
                }
            }
            None => V::Null,
        };

        let bucket_expr = match bucket {
            "hour" => "strftime('%Y-%m-%d %H', t.at, 'unixepoch', 'localtime')",
            "day" => "strftime('%Y-%m-%d', t.at, 'unixepoch', 'localtime')",
            _ => "date(t.at, 'unixepoch', 'localtime', '-' || ((CAST(strftime('%w', t.at, 'unixepoch', 'localtime') AS INTEGER)+6)%7) || ' days')",
        };
        let bucket_sql = |period: &str| {
            format!(
            "SELECT t.harness AS harness, {} AS bucket,
                    COALESCE(SUM(t.input),0) AS input, COALESCE(SUM(t.cached),0) AS cached,
                    COALESCE(SUM(t.output),0) AS output,
                    COUNT(DISTINCT CASE WHEN t.turn<>'' AND t.turn<>'0' THEN t.session_id||':'||t.turn END) AS turns
             FROM token_usage t
             WHERE t.at>=? AND t.at<?{scope_sql} AND t.harness IN ('codex','dsh','dsh-desktop','antigravity','opencode','claude')
             GROUP BY t.harness, bucket",
            period
        )
        };
        let bucket_rows = self.token_query(&bucket_sql(bucket_expr), &args(start, end, None))?;
        let mut raw: HashMap<&str, std::collections::BTreeMap<String, Counts>> = HashMap::new();
        for id in SUPPORTED {
            raw.insert(id, std::collections::BTreeMap::new());
        }
        for row in &bucket_rows {
            let Some(harness) = row["harness"].as_str() else {
                continue;
            };
            let Some(key) = SUPPORTED.iter().find(|id| **id == harness) else {
                continue;
            };
            let Some(bucket_key) = row["bucket"].as_str() else {
                continue;
            };
            let mut value = counts(row);
            value.calls = 0;
            value.sessions = 0;
            if let Some(map) = raw.get_mut(key) {
                map.insert(bucket_key.to_owned(), value);
            }
        }
        let keys: Vec<String> = match range.as_str() {
            "today" => self
                .token_query(
                    "WITH RECURSIVE h(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM h WHERE n<23)
                     SELECT strftime('%Y-%m-%d %H', 'now', 'localtime', 'start of day', '+' || n || ' hours') AS key
                     FROM h ORDER BY n",
                    &[],
                )?
                .into_iter()
                .filter_map(|row| row["key"].as_str().map(str::to_owned))
                .collect(),
            "7d" | "30d" => self
                .token_query(
                    "WITH RECURSIVE d(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM d WHERE n<?)
                     SELECT date('now','localtime','-' || (? - n) || ' days') AS key FROM d ORDER BY n",
                    &[Sql::Integer(days - 1), Sql::Integer(days - 1)],
                )?
                .into_iter()
                .filter_map(|row| row["key"].as_str().map(str::to_owned))
                .collect(),
            _ => {
                let earliest = raw
                    .values()
                    .flat_map(|map| map.keys())
                    .min()
                    .cloned();
                match earliest {
                    None => vec![],
                    Some(first) => {
                        let current = self
                            .token_query(
                                "SELECT date('now','localtime','-' || ((CAST(strftime('%w','now','localtime') AS INTEGER)+6)%7) || ' days') AS key",
                                &[],
                            )?
                            .into_iter()
                            .next()
                            .and_then(|row| row["key"].as_str().map(str::to_owned))
                            .unwrap_or_else(|| first.clone());
                        let first = if first > current { current.clone() } else { first };
                        self.token_query(
                            "WITH RECURSIVE w(day) AS (SELECT ? UNION ALL SELECT date(day,'+7 days') FROM w WHERE day<?)
                             SELECT day AS key FROM w ORDER BY day LIMIT 2000",
                            &[Sql::Text(first), Sql::Text(current)],
                        )?
                        .into_iter()
                        .filter_map(|row| row["key"].as_str().map(str::to_owned))
                        .collect()
                    }
                }
            }
        };
        let bucket_json = |key: &str, value: Counts| -> V {
            json!({
                "key": key, "input": value.input, "cached": value.cached,
                "output": value.output, "total": value.total(), "turns": value.turns
            })
        };
        let mut series = serde_json::Map::new();
        for id in SUPPORTED {
            let map = raw.get(id);
            let list: Vec<V> = keys
                .iter()
                .map(|key| {
                    let value = map.and_then(|m| m.get(key)).copied().unwrap_or_default();
                    bucket_json(key, value)
                })
                .collect();
            series.insert(id.to_owned(), V::Array(list));
        }
        let buckets: V = if let Some(id) = filter_arg {
            series.get(id).cloned().unwrap_or_else(|| V::Array(vec![]))
        } else {
            let list: Vec<V> = keys
                .iter()
                .map(|key| {
                    let mut total = Counts::default();
                    for id in SUPPORTED {
                        if let Some(value) = raw.get(id).and_then(|map| map.get(key)) {
                            total.add(*value);
                        }
                    }
                    bucket_json(key, total)
                })
                .collect();
            V::Array(list)
        };

        let conversations_sql = format!(
            "SELECT t.session_id AS sessionId, t.harness AS harness,
                    COALESCE(NULLIF(MAX(s.title),''), MAX(t.title), '') AS title,
                    COALESCE(NULLIF(MAX(s.model),''), MAX(t.model), '') AS model,
                    COUNT(DISTINCT CASE WHEN t.turn<>'' AND t.turn<>'0' THEN t.turn END) AS turns,
                    COALESCE(SUM(t.input),0) AS input, COALESCE(SUM(t.cached),0) AS cached,
                    COALESCE(SUM(t.output),0) AS output, MAX(t.at) AS updated
             FROM token_usage t LEFT JOIN sessions s ON s.id=t.session_id
             WHERE t.at>=? AND t.at<?{scope_sql} AND t.harness IN ('codex','dsh','dsh-desktop','antigravity','opencode','claude'){}
             GROUP BY t.session_id, t.harness
             ORDER BY (SUM(t.input)+SUM(t.output)) DESC, updated DESC
             LIMIT {}",
            filter_sql, LEDGER_MAX
        );
        let conversations: Vec<V> = self
            .token_query(&conversations_sql, &args(start, end, filter_arg))?
            .into_iter()
            .map(|row| {
                let input = amount(&row, "input");
                let cached = amount(&row, "cached");
                let output = amount(&row, "output");
                json!({
                    "id": row["sessionId"], "harness": row["harness"],
                    "title": row["title"], "model": row["model"],
                    "updated": row["updated"], "turns": amount(&row, "turns"),
                    "input": input, "cached": cached, "output": output,
                    "total": input.saturating_add(output)
                })
            })
            .collect();
        let models_sql = format!(
            "SELECT t.harness AS harness, t.model AS model,
                    COUNT(DISTINCT CASE WHEN t.turn<>'' AND t.turn<>'0' THEN t.session_id||':'||t.turn END) AS turns,
                    COUNT(DISTINCT t.session_id) AS sessions,
                    COALESCE(SUM(t.input),0) AS input, COALESCE(SUM(t.cached),0) AS cached,
                    COALESCE(SUM(t.output),0) AS output, MAX(t.at) AS updated
             FROM token_usage t
             WHERE t.at>=? AND t.at<?{scope_sql} AND t.harness IN ('codex','dsh','dsh-desktop','antigravity','opencode','claude'){}
             GROUP BY t.harness, t.model
             ORDER BY (SUM(t.input)+SUM(t.output)) DESC, updated DESC
             LIMIT {}",
            filter_sql, LEDGER_MAX
        );
        let models: Vec<V> = self
            .token_query(&models_sql, &args(start, end, filter_arg))?
            .into_iter()
            .map(|row| {
                let input = amount(&row, "input");
                let cached = amount(&row, "cached");
                let output = amount(&row, "output");
                json!({
                    "harness": row["harness"], "model": row["model"],
                    "turns": amount(&row, "turns"), "sessions": amount(&row, "sessions"),
                    "input": input, "cached": cached, "output": output,
                    "total": input.saturating_add(output), "updated": row["updated"]
                })
            })
            .collect();

        let mut report = json!({
            "range": range,
            "harness": filter_arg.unwrap_or(""),
            "bucket": bucket,
            "generatedAt": now(), "hostDay": bounds["hostDay"], "hostHour": bounds["hostHour"],
            "summary": selected.json(),
            "previous": previous,
            "harnesses": harnesses,
            "buckets": buckets,
            "harnessSeries": V::Object(series),
            "conversations": conversations,
            "models": models,
            "unsupported": UNSUPPORTED
        });
        // Keep the overview's weekly distinct turns. Send only non-empty
        // calendar days for the selected metric trend, with the same grants.
        if bucket == "week" {
            let mut days = std::collections::BTreeMap::<String, Counts>::new();
            let query = bucket_sql("date(t.at, 'unixepoch', 'localtime')");
            for row in self.token_query(&query, &args(start, end, None))? {
                if filter_arg.is_some() && row["harness"].as_str() != filter_arg {
                    continue;
                }
                if let Some(key) = row["bucket"].as_str() {
                    days.entry(key.to_owned()).or_default().add(counts(&row));
                }
            }
            report["dailyBuckets"] = V::Array(
                days.into_iter()
                    .map(|(key, value)| bucket_json(&key, value))
                    .collect(),
            );
        }
        Ok(report)
    }
}
