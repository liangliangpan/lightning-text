//! Protocol boundaries that should not require credentials, external CLIs or a workspace.
use super::*;

#[test]
fn codex_token_delta_skips_replay_and_records_only_new_totals() {
    let old = json!({"total":{"inputTokens":1000,"cachedInputTokens":400,"outputTokens":100},
                     "last":{"inputTokens":1000,"cachedInputTokens":400,"outputTokens":100}});
    let (base, delta) = codex_token_delta(&old, None, false);
    assert_eq!(base, Some([1000, 400, 100]));
    assert!(delta.is_none());
    // A duplicate replay must not change or record anything.
    let (base, delta) = codex_token_delta(&old, base, false);
    assert_eq!(base, Some([1000, 400, 100]));
    assert!(delta.is_none());
    let first = json!({"total":{"inputTokens":1030,"cachedInputTokens":410,"outputTokens":120},
                       "last":{"inputTokens":30,"cachedInputTokens":10,"outputTokens":20}});
    let (base, delta) = codex_token_delta(&first, base, true);
    assert_eq!(base, Some([1030, 410, 120]));
    assert_eq!(delta, Some([30, 10, 20]));
    // The same totals arriving twice must not double count.
    let (base, delta) = codex_token_delta(&first, base, true);
    assert_eq!(base, Some([1030, 410, 120]));
    assert!(delta.is_none());
    // A fresh client without a baseline falls back to the latest call.
    let (base, delta) = codex_token_delta(&first, None, true);
    assert_eq!(base, Some([1030, 410, 120]));
    assert_eq!(delta, Some([30, 10, 20]));
    // A reset thread counter falls back to the latest call instead of underflowing.
    let reset = json!({"total":{"inputTokens":80,"cachedInputTokens":20,"outputTokens":10},
                       "last":{"inputTokens":80,"cachedInputTokens":20,"outputTokens":10}});
    let (base, delta) = codex_token_delta(&reset, Some([1030, 410, 120]), true);
    assert_eq!(base, Some([80, 20, 10]));
    assert_eq!(delta, Some([80, 20, 10]));
}

#[test]
fn dsh_usage_adds_cache_to_uncached_input_and_clamps_cached() {
    let raw =
        json!({"inputTokens":8186,"outputTokens":794,"totalTokens":15252,"cacheReadTokens":6272});
    assert_eq!(dsh_usage(&raw), Some([14458, 6272, 794]));
    let write = json!({"inputTokens":10,"cacheReadTokens":5,"cacheWriteTokens":3,"outputTokens":2});
    assert_eq!(dsh_usage(&write), Some([18, 5, 2]));
    let odd = json!({"inputTokens":1,"cacheReadTokens":9,"outputTokens":4});
    assert_eq!(dsh_usage(&odd), Some([10, 9, 4]));
    assert_eq!(dsh_usage(&json!({})), None);
    assert_eq!(dsh_usage(&json!({"inputTokens":0,"outputTokens":0})), None);
}

#[test]
fn antigravity_usage_normalizes_cached_input_and_ignores_thought_tokens() {
    let raw = json!({"inputTokens":2292,"outputTokens":22,"cachedReadTokens":9584,
                     "cachedWriteTokens":0,"thoughtTokens":20,"totalTokens":11898});
    assert_eq!(acp_usage(&raw), Some([11876, 9584, 22]));
    let write =
        json!({"inputTokens":10,"cachedReadTokens":5,"cachedWriteTokens":3,"outputTokens":2});
    assert_eq!(acp_usage(&write), Some([18, 5, 2]));
    let odd = json!({"inputTokens":1,"cachedReadTokens":9,"outputTokens":4});
    assert_eq!(acp_usage(&odd), Some([10, 9, 4]));
    assert_eq!(acp_usage(&json!({})), None);
    assert_eq!(acp_usage(&json!({"totalTokens":100})), None);
    assert_eq!(
        acp_usage(&json!({"inputTokens":0,"cachedReadTokens":0,"outputTokens":0})),
        None
    );
}

#[test]
fn child_access_precedes_session_default() {
    assert!(unrestricted(&json!({"mode":"yolo"})));
    assert!(!unrestricted(
        &json!({"mode":"yolo","childAccess":"read-only"})
    ));
    assert!(unrestricted(
        &json!({"mode":"read-only","childAccess":"full-access"})
    ));
}

#[test]
fn mcp_elicitation_keeps_requested_order_and_validates_answers() {
    let params = json!({
        "message":"Choose destinations",
        "requestedSchema":{
            "type":"object",
            "properties":{
                "notes":{"type":"string","maxLength":2},
                "quantity":{"type":"integer","minimum":1,"maximum":100},
                "regions":{"type":"array","minItems":1,"items":{"enum":["a","b"]}}
            },
            "required":["regions","quantity"]
        }
    });
    let q = card(Kind::Form, &params, "MCP").unwrap();
    let accept = |values: V| question_response(&q, &json!({"decision":"accept","values":values}));
    assert_eq!(
        accept(json!([["a", "b"], ["2"], ["好呀"]])).unwrap(),
        json!({"action":"accept","content":{"regions":["a","b"],"quantity":2,"notes":"好呀"}})
    );
    assert_eq!(
        accept(json!([["a"], ["1"], []])).unwrap()["content"],
        json!({"regions":["a"],"quantity":1})
    );
    for invalid in [
        json!([["a", "a"], ["3"], []]),
        json!([["x"], ["3"], []]),
        json!([[], ["3"], []]),
        json!([["a"], ["2.5"], []]),
        json!([["a"], ["101"], []]),
        json!([["a"], ["0"], []]),
        json!([["a"], ["3"], ["你好呀"]]),
        json!([["a"], ["3"]]),
    ] {
        assert_eq!(accept(invalid).unwrap_err(), INVALID);
    }
    assert_eq!(
        question_response(&q, &json!({"decision":"decline"})).unwrap(),
        json!({"action":"decline"})
    );
    assert_eq!(questions::cancelled(&q), json!({"action":"cancel"}));
    let mut with_url = params;
    with_url["url"] = json!("https://example.org");
    assert!(card(Kind::Form, &with_url, "MCP").is_none());
}

#[test]
fn codex_input_is_scoped_to_an_offered_choice_and_freeform_note() {
    let q = card(
        Kind::Codex,
        &json!({"questions":[{
            "id":"color","question":"Choose a color","options":[{"label":"Blue"}]
        }]}),
        "Codex",
    )
    .unwrap();
    let answer = |color: &str, note: &str| {
        question_response(&q, &json!({"decision":"accept","values":[[color,note]]}))
    };
    assert_eq!(
        answer("Blue", "深色").unwrap(),
        json!({"answers":{"color":{"answers":["Blue","user_note: 深色"]}}})
    );
    assert_eq!(answer("Green", "").unwrap_err(), INVALID);
    assert_eq!(answer("", " ").unwrap_err(), INVALID);
    assert_eq!(answer("Blue", &"x".repeat(65536)).unwrap_err(), LIMIT);
    assert_eq!(questions::cancelled(&q), json!({"answers":{}}));
    let duplicate = json!({"questions":[{"id":"color","question":"Choose","options":[{"label":"Blue"},{"label":"Blue"}]}]});
    assert!(card(Kind::Codex, &duplicate, "Codex").is_none());
}

#[test]
fn antigravity_quota_excludes_bad_buckets_and_account_fields() {
    let data = json!({"status":"SUCCESS","command":{"name":"usage","data":{
        "account":"secret",
        "groups":[{"name":"Demo","buckets":[
            {"id":"fast","window":"5h","remaining_fraction":0.25,"reset_time":"2025-01-01T00:00:00.1Z"},
            {"id":"spent","remaining_fraction":0},
            {"id":"invalid","remaining_fraction":true},
            {"id":"negative","remaining_fraction":-0.2},
            {"id":"unsupported","remaining_fraction":1.1},
            {"id":"disabled","remaining_fraction":1,"disabled":true},
            {"id":"unknown","remaining_fraction":0.1,"reset_time":"invalid"}
        ]}]
    }}});
    assert_eq!(
        agy_quotas(&data).unwrap(),
        vec![
            json!({"label":"Demo · 5h","remaining":25.0,"reset":1735689600}),
            json!({"label":"spent","remaining":0.0})
        ]
    );
    assert!(agy_quotas(&json!({"status":"ERROR"})).is_none());
}
