//! Branch operations. Changes, idempotency receipt and audit commit together.
use crate::{
    api,
    auth::{self, Auth},
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{extract::State, http::HeaderMap, Json};
use serde_json::{json, Value};
use uuid::Uuid;

fn check(body: &Value) -> ApiResult<(Uuid, String)> {
    let branch = api::uuid_field(body, "branch")?;
    let action = api::str_field(body, "action", true, 32)?;
    if body["action"].as_str() != Some(action.as_str())
        || !action.bytes().all(|v| v.is_ascii_alphabetic())
    {
        return Err(ApiError::bad("Choose an operation."));
    }
    for key in [
        "patient", "provider", "record", "lead", "tariff", "product", "staff", "account", "form",
        "test", "supplier", "lot", "policy", "proposal", "other", "tax", "payer", "discount",
        "plan",
    ] {
        if body.get(key).is_some() {
            api::uuid_field(body, key)?;
        }
    }
    Ok((branch, action))
}

pub async fn list(
    State(s): State<AppState>,
    a: Auth,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    let (branch, _) = check(&body)?;
    let search = api::str_field(&body, "q", false, 100)?;
    let offset = body["offset"].as_i64().unwrap_or(0);
    if !(0..=1000000).contains(&offset) {
        return Err(ApiError::bad("Invalid page."));
    }
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let mut rows: Vec<Value> =
        sqlx::query_scalar("SELECT item FROM operation_page($1,$2,$3,$4,$5,$6) item")
            .bind(a.tenant.id)
            .bind(branch)
            .bind(a.user.id)
            .bind(&body)
            .bind(search)
            .bind(offset)
            .fetch_all(&mut *tx)
            .await?;
    tx.commit().await?;
    let more = rows.len() > 50;
    rows.truncate(50);
    Ok(Json(json!({"items":rows,"more":more})))
}

pub async fn save(
    State(s): State<AppState>,
    a: Auth,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    let (branch, action) = check(&body)?;
    let tenant = a.tenant.id;
    if action == "publish"
        && body["online"] == true
        && crate::connectors::scope("DISPATCH")? != (tenant, branch)
    {
        return Err(ApiError::forbidden());
    }
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let (key, replay) = db::command_start(&mut tx, &a, &headers, "clinic.operation", &body).await?;
    if let Some(receipt) = replay {
        tx.commit().await?;
        return Ok(Json(receipt));
    }
    let secret = matches!(action.as_str(), "publish" | "consentLink").then(auth::random_token);
    let request = a.request_id.ok_or_else(ApiError::internal)?;
    sqlx::query("SELECT set_config('app.request_id',$1,true),set_config('app.actor_id',$2,true),set_config('app.site_digest',$3,true)")
        .bind(request.to_string()).bind(a.user.id.to_string()).bind(secret.as_deref().map(auth::hash).unwrap_or_default()).execute(&mut *tx).await?;
    let mut result: Value = sqlx::query_scalar("SELECT operation_command($1,$2,$3,$4)")
        .bind(tenant)
        .bind(branch)
        .bind(a.user.id)
        .bind(&body)
        .fetch_one(&mut *tx)
        .await?;
    if action == "preview" {
        tx.rollback().await?;
        return Ok(Json(result));
    }
    let id = api::uuid_field(&result, "id")?;
    db::record_change(
        &mut tx,
        &a,
        "clinic.operation",
        &action,
        id,
        &format!("{action} · {branch}"),
    )
    .await?;
    db::command_finish(&mut tx, tenant, key, &result).await?;
    tx.commit().await?;
    if let Some(token) = secret {
        result["code"] = json!(format!("{tenant}.{token}"));
    }
    Ok(Json(result))
}

pub async fn public(
    State(s): State<AppState>,
    headers: HeaderMap,
    Json(mut body): Json<Value>,
) -> ApiResult<Json<Value>> {
    auth::verify_origin(&headers)?;
    let code = api::str_field(&body, "code", true, 110)?;
    let (site, token) = code.split_once('.').ok_or_else(ApiError::missing)?;
    let tenant = Uuid::parse_str(site).map_err(|_| ApiError::missing())?;
    if token.len() != 64 || !token.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(ApiError::missing());
    }
    match body["action"].as_str() {
        Some("page") => {}
        Some("decide") => {
            api::str_field(&body, "signer", true, 100)?;
            api::str_field(&body, "decision", true, 16)?;
        }
        Some("slots") => {
            api::str_field(&body, "day", true, 10)?;
        }
        Some("confirmBooking") if body["confirm"] == true => {}
        Some("request" | "reserve") => {
            if body["action"] == "reserve" {
                api::uuid_field(&body, "shift")?;
                api::str_field(&body, "starts", true, 50)?;
                api::str_field(&body, "species", true, 80)?;
            }
            api::uuid_field(&body, "key")?;
            for (field, max) in [
                ("name", 100),
                ("animal", 100),
                ("contact", 160),
                ("day", 10),
                ("reason", 400),
            ] {
                api::str_field(&body, field, true, max)?;
            }
        }
        _ => return Err(ApiError::bad("Unknown request.")),
    }
    body["code"] = Value::Null;
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let result: Value = sqlx::query_scalar("SELECT operation_public($1,$2,$3,$4)")
        .bind(tenant)
        .bind(auth::hash(token))
        .bind(body)
        .bind(Uuid::new_v4())
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(result))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn invalid_identifiers_are_rejected() {
        let id = Uuid::new_v4();
        assert!(check(&json!({"branch":id,"action":"chart","patient":id})).is_ok());
        assert!(check(&json!({"branch":id,"action":"chart","patient":"bad"})).is_err());
        assert!(check(&json!({"action":"checkout"})).is_err());
        assert!(check(&json!({"branch":id,"action":"preview "})).is_err());
    }
}
