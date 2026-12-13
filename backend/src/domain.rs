use crate::error::{ApiError, ApiResult};
use chrono::{DateTime, Utc};
use serde_json::Value;

pub fn text(value: &str, name: &str, max: usize, required: bool) -> ApiResult<String> {
    let cleaned = value.trim();
    if required && cleaned.is_empty() {
        return Err(ApiError::invalid(
            name,
            "REQUIRED",
            format!("{name} is required."),
        ));
    }
    if cleaned.chars().count() > max {
        return Err(ApiError::invalid(
            name,
            "TOO_LONG",
            format!("{name} is too long."),
        ));
    }
    Ok(cleaned.to_owned())
}
pub fn one_of(value: &str, allowed: &[&str], name: &str) -> ApiResult<()> {
    if allowed.contains(&value) {
        Ok(())
    } else {
        Err(ApiError::invalid(
            name,
            "INVALID_OPTION",
            format!("Invalid {name}."),
        ))
    }
}
pub fn version(actual: i64, expected: i64) -> ApiResult<()> {
    if actual == expected {
        Ok(())
    } else {
        Err(ApiError::collision(
            "VERSION_CONFLICT",
            "version",
            "This record changed. Refresh before saving.",
        ))
    }
}
pub fn outcome(
    status: &str,
    actual: DateTime<Utc>,
    now: DateTime<Utc>,
    note: &str,
) -> ApiResult<()> {
    one_of(
        status,
        &["completed", "held", "not_performed", "cancelled"],
        "status",
    )?;
    if actual > now {
        return Err(ApiError::invalid(
            "actualAt",
            "TIME_IN_FUTURE",
            "Actual time cannot be in the future.",
        ));
    }
    if status != "completed" && note.trim().is_empty() {
        return Err(ApiError::invalid(
            "note",
            "REQUIRED",
            "An exception reason is required.",
        ));
    }
    Ok(())
}
pub fn result_transition(old: &str, new: &str) -> ApiResult<()> {
    if matches!(
        (old, new),
        ("ordered", "collected")
            | ("ordered", "resulted")
            | ("collected", "resulted")
            | ("resulted", "reviewed")
            | ("reviewed", "communicated")
    ) {
        Ok(())
    } else {
        Err(ApiError::collision("INVALID_RESULT_TRANSITION","status","That diagnostic transition is not allowed. Refresh the result and complete the next step."))
    }
}
pub fn recurrence(count: i32, interval: i64) -> ApiResult<()> {
    if !(1..=48).contains(&count) {
        return Err(ApiError::invalid(
            "repeatCount",
            "INVALID_REPEAT_COUNT",
            "Repeat count must be between 1 and 48.",
        ));
    }
    if count > 1 && !(1..=525600).contains(&interval) {
        return Err(ApiError::invalid(
            "intervalMinutes",
            "INVALID_INTERVAL",
            "A positive interval is required for repeated tasks.",
        ));
    }
    Ok(())
}
pub fn validate_module(
    catalog: &Value,
    module_id: &str,
    title: &str,
    status: &str,
    data: &Value,
) -> ApiResult<()> {
    text(title, "title", 200, true)?;
    let module = catalog
        .as_array()
        .and_then(|a| a.iter().find(|m| m["id"].as_str() == Some(module_id)))
        .ok_or_else(ApiError::missing)?;
    let states = module["states"]
        .as_array()
        .ok_or_else(|| ApiError::bad("Module is not configured."))?;
    if !states.iter().any(|s| s.as_str() == Some(status)) {
        return Err(ApiError::invalid(
            "status",
            "INVALID_STATUS",
            "Invalid module record stage.",
        ));
    }
    let object = data.as_object().ok_or_else(|| {
        ApiError::invalid("data", "INVALID_TYPE", "Record data must be an object.")
    })?;
    let fields = module["fields"]
        .as_array()
        .ok_or_else(|| ApiError::bad("Module fields are not configured."))?;
    if data.to_string().len() > 50000 {
        return Err(ApiError::invalid(
            "data",
            "DATA_TOO_LARGE",
            "Record data is too large.",
        ));
    }
    for key in object.keys() {
        if !fields.iter().any(|f| f["key"].as_str() == Some(key)) {
            return Err(ApiError::invalid(
                &format!("data.{key}"),
                "UNKNOWN_FIELD",
                "Remove the unexpected record field.",
            ));
        }
    }
    for field in fields {
        let key = field["key"].as_str().unwrap_or("");
        let val = object.get(key);
        let empty = val.is_none()
            || val == Some(&Value::Null)
            || val
                .and_then(Value::as_str)
                .is_some_and(|s| s.trim().is_empty());
        if empty {
            if field["required"].as_bool().unwrap_or(false) {
                return Err(ApiError::invalid(
                    &format!("data.{key}"),
                    "REQUIRED",
                    format!("{} is required.", field["label"].as_str().unwrap_or(key)),
                ));
            }
            continue;
        }
        let val = val.unwrap();
        match field["type"].as_str().unwrap_or("text") {
            "number" => {
                if !val.is_number() {
                    return Err(ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_NUMBER",
                        format!("{key} must be a number."),
                    ));
                }
            }
            "checkbox" => {
                if !val.is_boolean() {
                    return Err(ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_BOOLEAN",
                        format!("{key} must be true or false."),
                    ));
                }
            }
            "select" => {
                let selected = val.as_str().ok_or_else(|| {
                    ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_TYPE",
                        format!("{key} must be text."),
                    )
                })?;
                if let Some(opts) = field["options"].as_array() {
                    if !opts.iter().any(|o| o.as_str() == Some(selected)) {
                        return Err(ApiError::invalid(
                            &format!("data.{key}"),
                            "INVALID_OPTION",
                            format!("Invalid option for {key}."),
                        ));
                    }
                }
            }
            "date" => {
                let s = val.as_str().ok_or_else(|| {
                    ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_DATE",
                        format!("{key} must be a date."),
                    )
                })?;
                if chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d").is_err() {
                    return Err(ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_DATE",
                        format!("{key} must be a valid date."),
                    ));
                }
            }
            "datetime" => {
                let s = val.as_str().ok_or_else(|| {
                    ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_TIMESTAMP",
                        format!("{key} must be a timestamp."),
                    )
                })?;
                if DateTime::parse_from_rfc3339(s).is_err() {
                    return Err(ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_TIMESTAMP",
                        format!("{key} must include an ISO-8601 date, time and timezone."),
                    ));
                }
            }
            _ => {
                let s = val.as_str().ok_or_else(|| {
                    ApiError::invalid(
                        &format!("data.{key}"),
                        "INVALID_TYPE",
                        format!("{key} must be text."),
                    )
                })?;
                if s.chars().count() > 10000 {
                    return Err(ApiError::invalid(
                        &format!("data.{key}"),
                        "TOO_LONG",
                        format!("{key} is too long."),
                    ));
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Duration;
    use serde_json::json;
    #[test]
    fn future_care_and_unexplained_exceptions_rejected() {
        let now = Utc::now();
        assert!(outcome("completed", now + Duration::minutes(1), now, "").is_err());
        assert!(outcome("held", now, now, "").is_err());
        assert!(outcome("held", now, now, "Clinician requested hold").is_ok())
    }
    #[test]
    fn review_cannot_skip_result() {
        assert!(result_transition("ordered", "reviewed").is_err());
        assert!(result_transition("resulted", "reviewed").is_ok());
        assert!(result_transition("reviewed", "ordered").is_err())
    }
    #[test]
    fn stale_versions_fail() {
        assert_eq!(version(4, 3).unwrap_err().reason, "VERSION_CONFLICT");
        assert!(version(4, 4).is_ok())
    }
    #[test]
    fn recurrence_is_bounded() {
        assert!(recurrence(0, 30).is_err());
        assert!(recurrence(49, 30).is_err());
        assert!(recurrence(4, 0).is_err());
        assert!(recurrence(4, 30).is_ok())
    }
    #[test]
    fn record_schema_rejects_injected_fields() {
        let c = json!([{"id":"x","states":["draft"],"fields":[{"key":"name","type":"text","required":true}]}]);
        assert!(validate_module(
            &c,
            "x",
            "Test",
            "draft",
            &json!({"name":"A","tenant_id":"other"})
        )
        .is_err());
        assert!(validate_module(&c, "x", "Test", "issued", &json!({"name":"A"})).is_err());
        assert!(validate_module(&c, "x", "Test", "draft", &json!({"name":"A"})).is_ok())
    }
}
