//! Role-checked workflows. All postings, history and request receipts share the transaction.
use crate::{
    auth::{self, Auth},
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{
    extract::{Path, Query, State},
    http::HeaderMap,
    Json,
};
use chrono::NaiveDate;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Filter {
    day: Option<NaiveDate>,
}

pub async fn list(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<Filter>,
) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let doc: Value = sqlx::query_scalar("SELECT clinic_workspace($1,$2,$3)")
        .bind(a.tenant.id)
        .bind(a.user.id)
        .bind(filter.day)
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(doc))
}

pub async fn branches(State(s): State<AppState>, a: Auth) -> ApiResult<Json<Vec<Value>>> {
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let rows:Vec<Value>=sqlx::query_scalar("SELECT jsonb_build_object('id',id,'name',label) FROM clinic_entries WHERE tenant_id=$1 AND kind='branch' ORDER BY label")
  .bind(a.tenant.id).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(rows))
}

fn validate_command(body: &Value) -> ApiResult<()> {
    if body.get("move").is_some() {
        crate::api::fields(body, &["id", "version", "move"])?;
        crate::api::uuid_field(body, "id")?;
        crate::api::ver(body)?;
        if !body["move"]
            .as_str()
            .is_some_and(|s| !s.trim().is_empty() && s.len() <= 64)
        {
            return Err(ApiError::invalid(
                "move",
                "INVALID_ACTION",
                "Choose a valid action.",
            ));
        }
    } else {
        crate::api::fields(body, &["fields", "visitId"])?;
        if !body["fields"].is_object() {
            return Err(ApiError::invalid(
                "fields",
                "INVALID_FIELDS",
                "Supply the form fields.",
            ));
        }
        if body.get("visitId").is_some() {
            crate::api::uuid_field(body, "visitId")?;
        }
    }
    Ok(())
}

pub async fn save(
    State(s): State<AppState>,
    a: Auth,
    Path(kind): Path<String>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    validate_command(&body)?;
    let tenant = a.tenant.id;
    if kind.len() > 32 {
        return Err(ApiError::missing());
    }
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &headers, &format!("work.{kind}"), &body).await?;
    if let Some(response) = old {
        tx.commit().await?;
        return Ok(Json(response));
    }
    sqlx::query("SELECT clinic_lock($1)")
        .bind(tenant)
        .execute(&mut *tx)
        .await?;
    let token = if kind == "share" && body.get("fields").is_some() {
        let token = auth::random_token();
        sqlx::query("SELECT set_config('app.share_hash',$1,true)")
            .bind(auth::hash(&token))
            .execute(&mut *tx)
            .await?;
        Some(token)
    } else {
        None
    };
    let mut response: Value = sqlx::query_scalar("SELECT clinic_save($1,$2,$3,$4)")
        .bind(tenant)
        .bind(a.user.id)
        .bind(&kind)
        .bind(&body)
        .fetch_one(&mut *tx)
        .await?;
    let id = serde_json::from_value::<Uuid>(response["id"].clone())?;
    db::record_change(
        &mut tx,
        &a,
        "workflow.saved",
        &kind,
        id,
        &format!(
            "{} · {}",
            kind,
            response["state"].as_str().unwrap_or_default()
        ),
    )
    .await?;
    // Never put a bearer secret in the idempotency receipt or audit trail.
    db::command_finish(&mut tx, tenant, key, &response).await?;
    if let Some(token) = token {
        response["code"] = json!(format!("{tenant}.{token}"));
    }
    tx.commit().await?;
    Ok(Json(response))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Access {
    code: String,
}

pub async fn summary(
    State(s): State<AppState>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    auth::verify_origin(&headers)?;
    let input: Access = crate::contract::decode(body, &["code"], &["code"])?;
    let (site, token) = input
        .code
        .trim()
        .split_once('.')
        .ok_or_else(ApiError::missing)?;
    let tenant = Uuid::parse_str(site).map_err(|_| ApiError::missing())?;
    if token.len() != 64 || !token.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(ApiError::missing());
    }
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let doc:Value=sqlx::query_scalar("SELECT jsonb_build_object('title',label,'summary',detail->>'body','expires',ends)
    FROM clinic_entries WHERE tenant_id=$1 AND kind='share' AND state='published' AND ends>now() AND share_hash=$2")
   .bind(tenant).bind(auth::hash(token)).fetch_one(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(doc))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn create_and_transition_shapes_do_not_mix() {
        let id = Uuid::new_v4();
        assert!(validate_command(&json!({"fields":{},"visitId":id})).is_ok());
        assert!(validate_command(&json!({"id":id,"version":1,"move":"signed"})).is_ok());
        for (bad, field) in [
            (json!({"fields":{},"visitId":null}), "visitId"),
            (json!({"fields":[]}), "fields"),
            (json!({"id":id,"version":"1","move":"signed"}), "version"),
            (
                json!({"id":id,"version":1,"move":"signed","fields":{}}),
                "fields",
            ),
        ] {
            assert_eq!(
                validate_command(&bad).unwrap_err().field.as_deref(),
                Some(field)
            );
        }
    }
}
