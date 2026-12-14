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
    page: Option<u32>,
    section: Option<String>,
    index: Option<bool>,
    site: Option<Uuid>,
    q: Option<String>,
    status: Option<String>,
}

pub async fn list(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<Filter>,
) -> ApiResult<Json<Value>> {
    let index = filter.index.unwrap_or_default();
    if !index && (filter.q.is_some() || filter.site.is_some() || filter.status.is_some()) {
        return Err(ApiError::invalid(
            "index",
            "INVALID_PAGE",
            "Use index mode with list filters.",
        ));
    }
    if filter.page.is_some() || filter.section.is_some() || index {
        let section = filter
            .section
            .filter(|x| !x.is_empty() && x.len() <= 64)
            .ok_or_else(|| {
                ApiError::invalid("section", "INVALID_SECTION", "Choose a workspace.")
            })?;
        let number = filter.page.unwrap_or_default();
        if number > 1_000_000 {
            return Err(ApiError::invalid(
                "page",
                "INVALID_PAGE",
                "Choose a smaller page.",
            ));
        }
        const SIZE: usize = 200;
        let (mut tx, revision) = crate::page::snapshot(&s.pool, a.tenant.id).await?;
        if index {
            let q = crate::domain::text(filter.q.as_deref().unwrap_or_default(), "q", 160, false)?;
            let status = crate::domain::text(
                filter.status.as_deref().unwrap_or_default(),
                "status",
                64,
                false,
            )?;
            let mut doc: Value = sqlx::query_scalar("SELECT work_index($1,$2,$3,$4,$5)")
                .bind(a.tenant.id)
                .bind(a.user.id)
                .bind(section)
                .bind(json!({"q":q,"site":filter.site,"status":status}))
                .bind(i64::from(number) * 50)
                .fetch_one(&mut *tx)
                .await?;
            tx.commit().await?;
            doc["revision"] = json!(revision.to_string());
            return Ok(Json(doc));
        }
        let mut doc: Value = sqlx::query_scalar("SELECT clinic_workspace_page($1,$2,$3,$4,$5,$6)")
            .bind(a.tenant.id)
            .bind(a.user.id)
            .bind(filter.day)
            .bind(section)
            .bind(i64::from(number) * SIZE as i64)
            .bind((SIZE + 1) as i32)
            .fetch_one(&mut *tx)
            .await?;
        tx.commit().await?;
        let mut more = false;
        for key in ["rows", "journal", "stock", "masters"] {
            let rows = doc[key].as_array_mut().ok_or_else(ApiError::internal)?;
            more |= rows.len() > SIZE;
            rows.truncate(SIZE);
        }
        doc["more"] = json!(more);
        doc["revision"] = json!(revision.to_string());
        return Ok(Json(doc));
    }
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

pub async fn history(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Query(filter): Query<crate::page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(50, false, false)?;
    let (mut tx, revision) = crate::page::snapshot(&s.pool, a.tenant.id).await?;
    let items=sqlx::query_scalar("SELECT jsonb_build_object('id',h.entry_id,'actor',u.name,'actorId',u.id,'state',h.after_state,'at',h.created,
         'version',h.version,'event',h.event_name,'reason',h.explanation,'requestId',h.request_id,'note',h.clinical_note)
        FROM clinic_history h JOIN clinic_entries e ON e.tenant_id=h.tenant_id AND e.id=h.entry_id
        JOIN app_users u ON u.tenant_id=h.tenant_id AND u.id=h.actor
        WHERE h.tenant_id=$1 AND h.entry_id=$2 AND (clinic_form()->e.kind->'read') ? $3
        ORDER BY h.id DESC LIMIT $4 OFFSET $5")
        .bind(a.tenant.id).bind(id).bind(a.user.role).bind(p.limit+1).bind(p.offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(items, revision))
}

pub async fn branches(State(s): State<AppState>, a: Auth) -> ApiResult<Json<Vec<Value>>> {
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let rows:Vec<Value>=sqlx::query_scalar("SELECT jsonb_build_object('id',id,'name',label) FROM clinic_entries WHERE tenant_id=$1 AND kind='branch' ORDER BY label")
  .bind(a.tenant.id).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(rows))
}

pub(crate) fn validate_command(body: &Value) -> ApiResult<()> {
    if body.get("move").is_some() {
        let allowed: &[&str] = match body["move"].as_str() {
            Some("revise") => &["id", "version", "move", "note", "reason"],
            Some("addendum" | "recollect" | "communicated" | "stopped") => {
                &["id", "version", "move", "reason"]
            }
            Some("authorised") => &["id", "version", "move", "checked"],
            _ => &["id", "version", "move"],
        };
        crate::api::fields(body, allowed)?;
        if allowed.contains(&"reason") {
            crate::api::str_field(body, "reason", true, 1000)?;
        }
        if body.get("checked").is_some_and(|v| !v.is_boolean()) {
            return Err(ApiError::invalid(
                "checked",
                "INVALID_BOOLEAN",
                "Confirm the alert review.",
            ));
        }
        if body["move"] == "revise" {
            let patch = &body["note"];
            crate::api::fields(patch, &["body", "objective", "assessment", "plan"])?;
            for field in ["body", "objective", "assessment", "plan"] {
                crate::api::str_field(patch, field, field == "body", 8000)?;
            }
        }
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
    sqlx::query("SELECT set_config('app.request_id',$1,true)")
        .bind(a.request_id.ok_or_else(ApiError::internal)?.to_string())
        .execute(&mut *tx)
        .await?;
    let mut response: Value = sqlx::query_scalar("SELECT hospital_command($1,$2,$3,$4)")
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
        match body["move"].as_str() {
            Some("revise") => "encounter.revised",
            Some("addendum") => "encounter.addendum",
            Some("recollect") => "lab.recollection",
            Some("communicated") => "report.communicated",
            Some("stopped") => "prescription.stopped",
            _ => "workflow.saved",
        },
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
    FROM clinic_entries WHERE tenant_id=$1 AND kind='share' AND state='published' AND ends>now() AND share_hash=$2
    UNION ALL SELECT payload FROM household_read($1,$2) AS view_doc(payload) WHERE payload IS NOT NULL")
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
