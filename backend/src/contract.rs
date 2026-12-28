//! Every HTTP path passes this boundary, including extractor rejections and the fallback.
//! Clients opt in to v2. Stored command receipts contain only domain results.
use crate::error::ApiError;
use axum::{
    body::{to_bytes, Body},
    extract::Request,
    http::{header, HeaderValue, Method, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
    Json,
};
use serde_json::{json, Value};
use uuid::Uuid;

// Validate the request shape before typed decoding. A required nullable
// property must be present even when its value is explicitly null.
pub(crate) fn decode<T: serde::de::DeserializeOwned>(
    input: Value,
    allowed: &[&str],
    required: &[&str],
) -> Result<T, ApiError> {
    crate::api::fields(&input, allowed)?;
    for &key in required {
        if input.get(key).is_none() {
            return Err(ApiError::invalid(
                key,
                "REQUIRED",
                format!("{key} is required."),
            ));
        }
    }
    serde_path_to_error::deserialize(input).map_err(|error| {
        let path = error.path().to_string();
        let field = if path.is_empty() || path == "." {
            "request"
        } else {
            &path
        };
        ApiError::invalid(
            field,
            "INVALID_TYPE",
            format!("Check the value of {field}."),
        )
    })
}

fn rejection(status: StatusCode) -> ApiError {
    let (code, message) = match status {
        StatusCode::PAYLOAD_TOO_LARGE => ("PAYLOAD_TOO_LARGE", "The request is too large."),
        StatusCode::UNSUPPORTED_MEDIA_TYPE => (
            "UNSUPPORTED_MEDIA_TYPE",
            "Send JSON using application/json.",
        ),
        StatusCode::METHOD_NOT_ALLOWED => (
            "METHOD_NOT_ALLOWED",
            "This method is not supported for this endpoint.",
        ),
        StatusCode::UNPROCESSABLE_ENTITY => {
            ("INVALID_BODY", "Check the request fields and their types.")
        }
        StatusCode::BAD_REQUEST => (
            "INVALID_REQUEST",
            "Check the request format, identifiers and dates.",
        ),
        StatusCode::NOT_FOUND => return ApiError::missing(),
        s if s.is_server_error() => return ApiError::internal(),
        _ => ("INVALID_REQUEST", "The request could not be processed."),
    };
    ApiError::new(status, "invalid_request", message).rule(code, "request")
}

fn failure(error: &ApiError, id: &str) -> Value {
    json!({"success":false,"code":error.reason,"message":error.message,"errors":error.issues(),"requestId":id})
}

fn normalize_workspace(mut data: Value) -> Value {
    // Only transport keys are normalized. Schema-defined register data and user
    // content, including nested maps, must round-trip verbatim.
    for (collection, old, new) in [
        ("rows", "visit_id", "visitId"),
        ("journal", "source_id", "sourceId"),
    ] {
        if let Some(items) = data.get_mut(collection).and_then(Value::as_array_mut) {
            for item in items.iter_mut().filter_map(Value::as_object_mut) {
                if let Some(v) = item.remove(old) {
                    item.insert(new.to_owned(), v);
                }
            }
        }
    }
    data
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct Success<'a, T> {
    success: bool,
    code: &'static str,
    message: &'static str,
    data: T,
    request_id: &'a str,
}

fn success<T: serde::Serialize>(method: &Method, path: &str, data: T, id: &str) -> Body {
    let (code, message) = match (method.as_str(), path) {
        ("POST", "/api/modules/appointments/records") => {
            ("APPT_CREATED", "Appointment booked successfully.")
        }
        ("POST", "/api/auth/login") => ("SIGNED_IN", "Signed in."),
        ("POST", p) if p.starts_with("/api/expansion/") && p.ends_with("/query") => {
            ("OK", "Request completed.")
        }
        ("POST", "/api/directory/search" | "/api/owner-summary" | "/api/clinic/query")
        | ("GET", _) => ("OK", "Request completed."),
        ("POST", p) if p.ends_with("/transactions") => {
            ("REGISTER_ACTION", "Register action recorded.")
        }
        ("POST", p) if p.starts_with("/api/work/") => ("WORK_SAVED", "Workflow saved."),
        _ => ("SAVED", "Changes saved."),
    };
    Json(Success {
        success: true,
        code,
        message,
        data,
        request_id: id,
    })
    .into_response()
    .into_body()
}

async fn wrap(response: Response, method: &Method, path: &str, id: &str, v2: bool) -> Response {
    let status = response.status();
    if status.is_client_error() || status.is_server_error() {
        let err = response
            .extensions()
            .get::<ApiError>()
            .cloned()
            .unwrap_or_else(|| rejection(status));
        let mut out = if v2 {
            (err.status, Json(failure(&err, id))).into_response()
        } else {
            err.into_response()
        };
        for key in [header::ALLOW, header::RETRY_AFTER, header::WWW_AUTHENTICATE] {
            if let Some(h) = response.headers().get(&key) {
                out.headers_mut().insert(key, h.clone());
            }
        }
        return out;
    }
    if !v2
        || method == Method::HEAD
        || status == StatusCode::NO_CONTENT
        || !response
            .headers()
            .get(header::CONTENT_TYPE)
            .and_then(|h| h.to_str().ok())
            .is_some_and(|s| s.starts_with("application/json"))
    {
        return response;
    }
    let (mut parts, body) = response.into_parts();
    // Preserve already-serialized payloads without rebuilding an entire object tree.
    // Only the workflow projection needs key translation for the v2 wire format.
    let bytes = to_bytes(body, usize::MAX).await.ok();
    let result = bytes.as_ref().and_then(|bytes| {
        if path == "/api/work" {
            serde_json::from_slice::<Value>(bytes)
                .ok()
                .map(|v| success(method, path, normalize_workspace(v), id))
        } else {
            serde_json::from_slice::<&serde_json::value::RawValue>(bytes)
                .ok()
                .map(|v| success(method, path, v, id))
        }
    });
    let Some(body) = result else {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(failure(&ApiError::internal(), id)),
        )
            .into_response();
    };
    parts.headers.remove(header::CONTENT_LENGTH);
    Response::from_parts(parts, body)
}

pub async fn handle(mut req: Request, next: Next) -> Response {
    let trace = Uuid::new_v4();
    req.extensions_mut().insert(trace);
    let id = trace.to_string();
    let started = std::time::Instant::now();
    let method = req.method().clone();
    let path = req.uri().path().to_owned();
    let version = req.headers().get("x-api-version");
    let v2 = version.is_some_and(|h| h == "2");
    let invalid = version.is_some_and(|h| h != "1" && h != "2");
    let origin = if !matches!(method, Method::GET | Method::HEAD | Method::OPTIONS) {
        crate::auth::verify_origin(req.headers())
    } else {
        Ok(())
    };
    let response = if invalid {
        ApiError::invalid(
            "X-API-Version",
            "UNSUPPORTED_VERSION",
            "Choose API version 1 or 2.",
        )
        .into_response()
    } else if let Err(err) = origin {
        err.into_response()
    } else {
        match tokio::time::timeout(std::time::Duration::from_secs(25), next.run(req)).await {
            Ok(response) => response,
            Err(_) => ApiError::new(
                StatusCode::GATEWAY_TIMEOUT,
                "request_timeout",
                "Request timed out. Check the last save before retrying.",
            )
            .into_response(),
        }
    };
    tracing::info!(request_id=%id,method=%method,status=response.status().as_u16(),elapsed_ms=started.elapsed().as_millis() as u64,"api request");
    let mut out = wrap(response, &method, &path, &id, v2 || invalid).await;
    crate::metrics::observe(out.status(), started.elapsed());
    if method == Method::HEAD {
        *out.body_mut() = Body::empty();
    }
    let headers = out.headers_mut();
    headers.insert(
        "x-request-id",
        HeaderValue::from_str(&id).expect("UUID is ASCII"),
    );
    headers.insert(
        "x-api-version",
        HeaderValue::from_static(if v2 || invalid { "2" } else { "1" }),
    );
    headers.append(header::VARY, HeaderValue::from_static("X-API-Version"));
    if out.status().is_client_error() || out.status().is_server_error() {
        tracing::warn!(request_id=%id,method=%method,status=out.status().as_u16(),"API request failed");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{middleware, routing::get, Router};
    use tower::ServiceExt;

    async fn check(path: &str, method: Method, v2: bool) -> (StatusCode, Value, String) {
        let app=Router::new()
            .route("/api/work",get(||async{Json(json!({"rows":[{"visit_id":"demo","detail":{"patient_id":"keep"}}],"journal":[{"source_id":"test"}]}))}))
            .route("/bad",get(||async{ApiError::collision("VERSION_CONFLICT","version","Refresh the record.")}))
            .route("/empty",get(||async{StatusCode::NO_CONTENT}))
            .fallback(||async{ApiError::missing()})
            .layer(middleware::from_fn(handle));
        let mut request = Request::builder().method(method).uri(path);
        if v2 {
            request = request.header("X-API-Version", "2");
        }
        let response = app
            .oneshot(request.body(Body::empty()).unwrap())
            .await
            .unwrap();
        let status = response.status();
        let id = response.headers()["x-request-id"]
            .to_str()
            .unwrap()
            .to_owned();
        assert!(Uuid::parse_str(&id).is_ok());
        let bytes = to_bytes(response.into_body(), 10000).await.unwrap();
        let value = if bytes.is_empty() {
            Value::Null
        } else {
            serde_json::from_slice(&bytes).unwrap()
        };
        if v2 && !value.is_null() {
            assert_eq!(value["requestId"], id);
        }
        (status, value, id)
    }

    #[tokio::test]
    async fn versioned_success_preserves_schema_keys_and_legacy_clients() {
        let (_, v1, first) = check("/api/work", Method::GET, false).await;
        assert_eq!(v1["rows"][0]["visit_id"], "demo");
        let (status, v2, second) = check("/api/work", Method::GET, true).await;
        assert_eq!(status, StatusCode::OK);
        assert_ne!(first, second);
        assert_eq!(v2["success"], true);
        assert_eq!(v2["data"]["rows"][0]["visitId"], "demo");
        assert_eq!(v2["data"]["rows"][0]["detail"]["patient_id"], "keep");
        assert_eq!(v2["data"]["journal"][0]["sourceId"], "test");
    }

    #[tokio::test]
    async fn errors_and_protocol_exceptions() {
        let (status, value, _) = check("/bad", Method::GET, true).await;
        assert_eq!(status, StatusCode::CONFLICT);
        assert_eq!(value["success"], false);
        assert_eq!(value["code"], "VERSION_CONFLICT");
        assert_eq!(value["errors"][0]["field"], "version");
        assert!(value.get("data").is_none());
        assert_eq!(
            check("/bad", Method::GET, false).await.1["error"]["code"],
            "conflict"
        );
        assert_eq!(
            check("/api/work", Method::POST, true).await.1["code"],
            "METHOD_NOT_ALLOWED"
        );
        assert_eq!(
            check("/missing", Method::GET, true).await.1["code"],
            "NOT_FOUND"
        );
        assert!(check("/empty", Method::GET, true).await.1.is_null());
        assert!(check("/api/work", Method::HEAD, true).await.1.is_null());
    }

    #[test]
    fn required_nullable_fields_are_explicit() {
        #[derive(Debug, serde::Deserialize)]
        struct Picture {
            image: Option<String>,
        }
        let photo = |body| decode::<Picture>(body, &["image"], &["image"]);
        assert_eq!(photo(json!({})).unwrap_err().reason, "REQUIRED");
        assert_eq!(
            photo(json!({"image":null,"typo":1})).unwrap_err().reason,
            "UNKNOWN_FIELD"
        );
        assert_eq!(
            photo(json!({"image":5})).unwrap_err().field.as_deref(),
            Some("image")
        );
        assert!(photo(json!({"image":null})).unwrap().image.is_none());
    }

    #[tokio::test]
    async fn cookies_survive_wrapping_and_sse_is_unmodified() {
        let original = (
            [(header::SET_COOKIE, "demo=example; HttpOnly")],
            Json(json!({"id":1})),
        )
            .into_response();
        let wrapped = wrap(original, &Method::POST, "/api/auth/login", "id", true).await;
        assert!(wrapped.headers().contains_key(header::SET_COOKIE));
        let stream = (
            [(header::CONTENT_TYPE, "text/event-stream")],
            "data: test\n\n",
        )
            .into_response();
        let wrapped = wrap(stream, &Method::GET, "/api/events", "id", true).await;
        assert_eq!(
            to_bytes(wrapped.into_body(), 32).await.unwrap().as_ref(),
            b"data: test\n\n"
        );
    }
}
