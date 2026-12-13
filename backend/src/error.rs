use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use serde_json::{json, Value};

#[derive(Clone, Debug)]
pub struct ApiError {
    pub status: StatusCode,
    pub code: &'static str,
    pub message: String,
    pub reason: String,
    pub field: Option<String>,
}
pub type ApiResult<T> = Result<T, ApiError>;
impl ApiError {
    pub fn new(status: StatusCode, code: &'static str, message: impl Into<String>) -> Self {
        Self {
            status,
            code,
            message: message.into(),
            reason: code.to_ascii_uppercase(),
            field: None,
        }
    }
    pub fn rule(mut self, reason: &str, field: &str) -> Self {
        self.reason = reason.to_owned();
        self.field = (!field.is_empty()).then(|| field.to_owned());
        self
    }

    pub fn invalid(field: &str, code: &str, message: impl Into<String>) -> Self {
        Self::bad(message).rule(code, field)
    }

    pub fn collision(code: &str, field: &str, message: impl Into<String>) -> Self {
        Self::conflict(message).rule(code, field)
    }

    pub fn issues(&self) -> Value {
        match &self.field {
            Some(field) => json!([{"field":field,"code":self.reason,"message":self.message}]),
            None => json!([]),
        }
    }

    pub fn internal() -> Self {
        Self::new(
            StatusCode::INTERNAL_SERVER_ERROR,
            "internal_error",
            "The operation could not be completed. Please retry.",
        )
    }

    pub fn bad(message: impl Into<String>) -> Self {
        Self::new(StatusCode::BAD_REQUEST, "validation", message)
    }
    pub fn unauthenticated() -> Self {
        Self::new(
            StatusCode::UNAUTHORIZED,
            "unauthenticated",
            "Sign in to continue.",
        )
    }
    pub fn forbidden() -> Self {
        Self::new(
            StatusCode::FORBIDDEN,
            "forbidden",
            "Your role cannot perform this action.",
        )
    }
    pub fn missing() -> Self {
        Self::new(
            StatusCode::NOT_FOUND,
            "not_found",
            "The requested record was not found.",
        )
    }
    pub fn conflict(message: impl Into<String>) -> Self {
        Self::new(StatusCode::CONFLICT, "conflict", message)
    }
}
impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let mut response = (
            self.status,
            Json(json!({"error":{"code":self.code,"message":self.message}})),
        )
            .into_response();
        response.extensions_mut().insert(self);
        response
    }
}

// Read only structured details emitted by clinic_require. Never expose arbitrary
// PostgreSQL diagnostic text, failing records, or constraint names.
fn database_rule(base: ApiError, detail: Option<&str>) -> ApiError {
    let Some(doc) = detail.and_then(|d| serde_json::from_str::<Value>(d).ok()) else {
        return base;
    };
    let Some(rule) = doc["rule"].as_str().filter(|r| {
        !r.is_empty()
            && r.len() <= 64
            && r.bytes()
                .all(|c| c.is_ascii_uppercase() || c == b'_' || c.is_ascii_digit())
    }) else {
        return base;
    };
    base.rule(rule, doc["field"].as_str().unwrap_or(""))
}

impl From<sqlx::Error> for ApiError {
    fn from(error: sqlx::Error) -> Self {
        if matches!(
            &error,
            sqlx::Error::PoolTimedOut | sqlx::Error::PoolClosed | sqlx::Error::Io(_)
        ) {
            return Self::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "database_unavailable",
                "Service temporarily unavailable. Verify the last save before retrying.",
            );
        }
        if let sqlx::Error::RowNotFound = error {
            return Self::missing();
        }
        if let sqlx::Error::Database(ref db) = error {
            let state = db.code();
            let detail = db
                .try_downcast_ref::<sqlx::postgres::PgDatabaseError>()
                .and_then(|pg| pg.detail());
            match state.as_deref() {
                Some("P4000") => return database_rule(Self::bad(db.message().to_owned()), detail),
                Some("P4003") => return database_rule(Self::forbidden(), detail),
                Some("P4004") => return database_rule(Self::missing(), detail),
                Some("P4009") => {
                    return database_rule(Self::conflict(db.message().to_owned()), detail)
                }
                Some(
                    "22003" | "22007" | "22008" | "22023" | "22001" | "22P02" | "23514" | "23502",
                ) => {
                    return Self::invalid(
                        "request",
                        "INVALID_VALUE",
                        "Check dates, amounts and required fields.",
                    )
                }
                Some("23505") => {
                    return match db.constraint().unwrap_or("") {
                        "active_animal_admission" => Self::collision(
                            "ALREADY_ADMITTED",
                            "animalId",
                            "This patient is already admitted.",
                        ),
                        "active_bed_occupancy" => {
                            Self::collision("BED_OCCUPIED", "bed", "The selected bed is occupied.")
                        }
                        "clinic_current_encounter" => Self::collision(
                            "ENCOUNTER_ALREADY_EXISTS",
                            "visitId",
                            "This visit already has an encounter.",
                        ),
                        "one_visit_stay" => Self::collision(
                            "VISIT_ALREADY_ADMITTED",
                            "visitId",
                            "This visit already has an inpatient record.",
                        ),
                        "clinic_one_token" => Self::collision(
                            "TOKEN_ALREADY_EXISTS",
                            "visitId",
                            "This visit already has a queue token.",
                        ),
                        "clinic_unique_reference" => Self::collision(
                            "DUPLICATE_REFERENCE",
                            "fields.name",
                            "This reference is already in use.",
                        ),
                        _ => Self::collision("DUPLICATE_RECORD", "", "This record already exists."),
                    }
                }
                Some("23503") => {
                    return Self::invalid(
                        "request",
                        "INVALID_REFERENCE",
                        "A referenced record is not available in this clinic.",
                    )
                }
                Some("57014" | "55P03") => {
                    return Self::new(
                        StatusCode::SERVICE_UNAVAILABLE,
                        "database_busy",
                        "Database busy. Refresh and retry.",
                    )
                }
                Some("40001" | "40P01") => {
                    return Self::collision(
                        "CONCURRENT_CHANGE",
                        "",
                        "A concurrent change occurred. Refresh and retry the action.",
                    )
                }
                _ => {}
            }
        }
        tracing::error!("database operation failed");
        Self::internal()
    }
}

impl From<serde_json::Error> for ApiError {
    fn from(_: serde_json::Error) -> Self {
        Self::bad("Invalid record data.")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn postgresql_details_are_structured_and_never_echoed() {
        let err = database_rule(
            ApiError::conflict("Slot taken"),
            Some(r#"{"rule":"APPT_SLOT_UNAVAILABLE","field":"data.starts_at"}"#),
        );
        assert_eq!(err.reason, "APPT_SLOT_UNAVAILABLE");
        assert_eq!(err.issues()[0]["field"], "data.starts_at");
        let fallback = database_rule(
            ApiError::bad("Invalid"),
            Some("Sensitive internal diagnostics"),
        );
        assert_eq!(fallback.reason, "VALIDATION");
        assert_eq!(fallback.message, "Invalid");
        assert!(fallback.field.is_none());
    }
}
