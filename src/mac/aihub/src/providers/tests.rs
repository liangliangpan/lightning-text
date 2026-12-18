//! Protocol boundaries that should not require credentials, external CLIs or a workspace.
use super::*;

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
