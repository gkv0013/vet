//! Owner booking capabilities and hospital reads use the same tenant and audit boundaries as staff workflows.
use crate::{
    api::{fields, str_field, uuid_field, ver},
    auth::{self, Auth},
    db, domain,
    error::{ApiError, ApiResult},
    page, AppState,
};
use axum::{
    extract::{Path, Query, State},
    http::HeaderMap,
    Extension, Json,
};
use chrono::{DateTime, NaiveDate};
use serde_json::{json, Value};
use sqlx::{Postgres, Transaction};
use uuid::Uuid;

pub async fn access(
    State(s): State<AppState>,
    a: Auth,
    Path(pet): Path<Uuid>,
    h: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse", "reception"])?;
    let event = match body["action"].as_str() {
        Some("family" | "revokeFamily") => {
            uuid_field(&body, "branch")?;
            if body["action"] == "family" {
                fields(&body, &["action", "branch", "consent"])?;
                str_field(&body, "consent", true, 180)?;
                "owner.household_issued"
            } else {
                fields(&body, &["action", "branch"])?;
                "owner.household_revoked"
            }
        }
        Some("issue") => {
            if body.get("visitId").is_some() {
                fields(&body, &["action", "visitId", "version"])?;
            } else {
                fields(&body, &["action", "branch"])?;
                if body.get("branch").is_some() {
                    uuid_field(&body, "branch")?;
                }
            }
            "booking.code_issued"
        }
        Some("revoke") => {
            fields(&body, &["action"])?;
            "booking.code_revoked"
        }
        Some("remind") => {
            fields(
                &body,
                &["action", "consent", "channel", "visitId", "version"],
            )?;
            uuid_field(&body, "visitId")?;
            str_field(&body, "consent", true, 180)?;
            str_field(&body, "channel", true, 20)?;
            "booking.reminder_queued"
        }
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Choose a booking action.",
            ))
        }
    };
    if body.get("visitId").is_some() {
        uuid_field(&body, "visitId")?;
        ver(&body)?;
    }
    let tenant = a.tenant.id;
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let (key, old) = db::command_start(&mut tx, &a, &h, &format!("booking.{pet}"), &body).await?;
    if let Some(response) = old {
        tx.commit().await?;
        return Ok(Json(response));
    }
    let token = auth::random_token();
    let mut response: Value = sqlx::query_scalar(
        if matches!(body["action"].as_str(), Some("family" | "revokeFamily")) {
            "SELECT household_access($1,$2,$3,$4,$5)"
        } else {
            "SELECT manage_booking($1,$2,$3,$4,$5)"
        },
    )
    .bind(tenant)
    .bind(a.user.id)
    .bind(pet)
    .bind(&body)
    .bind(auth::hash(&token))
    .fetch_one(&mut *tx)
    .await?;
    db::record_change(
        &mut tx,
        &a,
        event,
        "animal",
        pet,
        "Appointment access or reminder updated",
    )
    .await?;
    db::command_finish(&mut tx, tenant, key, &response).await?;
    tx.commit().await?;
    // A replay can confirm issuance but cannot recover the bearer code.
    if body["action"] == "issue" || body["action"] == "family" {
        response["code"] = json!(format!("{tenant}.{token}"));
    }
    Ok(Json(response))
}

fn validate_booking(body: &Value) -> ApiResult<()> {
    let action = body["action"].as_str();
    match action {
        Some("slots") => fields(body, &["action", "code", "day"])?,
        Some("book") => {
            fields(body, &["action", "code", "day", "shift", "starts"])?;
            uuid_field(body, "shift")?;
            DateTime::parse_from_rfc3339(&str_field(body, "starts", true, 60)?).map_err(|_| {
                ApiError::invalid("starts", "INVALID_TIMESTAMP", "Select a start time.")
            })?;
        }
        Some("cancel") => fields(body, &["action", "code"])?,
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Choose a booking action.",
            ))
        }
    }
    if action == Some("book") || body.get("day").is_some() {
        let day = str_field(body, "day", true, 10)?;
        let date = NaiveDate::parse_from_str(&day, "%Y-%m-%d")
            .map_err(|_| ApiError::invalid("day", "INVALID_DAY", "Choose a calendar date."))?;
        if date.to_string() != day || day.starts_with("0000") {
            return Err(ApiError::invalid(
                "day",
                "INVALID_DAY",
                "Choose a calendar date.",
            ));
        }
    }
    Ok(())
}

pub async fn booking(
    State(s): State<AppState>,
    Extension(trace): Extension<Uuid>,
    Json(mut body): Json<Value>,
) -> ApiResult<Json<Value>> {
    validate_booking(&body)?;
    let code = str_field(&body, "code", true, 120)?;
    let (site, token) = code.split_once('.').ok_or_else(ApiError::missing)?;
    let tenant = Uuid::parse_str(site).map_err(|_| ApiError::missing())?;
    if token.len() != 64 || !token.bytes().all(|x| x.is_ascii_hexdigit()) {
        return Err(ApiError::missing());
    }
    body["code"] = Value::Null;
    let fingerprint = auth::hash(&body.to_string());
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let doc = sqlx::query_scalar("SELECT owner_booking($1,$2,$3,$4,$5)")
        .bind(tenant)
        .bind(auth::hash(token))
        .bind(body)
        .bind(trace)
        .bind(fingerprint)
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(doc))
}

fn readings(body: &Value) -> ApiResult<Value> {
    fields(
        body,
        &[
            "version",
            "weightKg",
            "temperatureC",
            "pulse",
            "respirations",
            "note",
        ],
    )?;
    ver(body)?;
    let mut result = json!({});
    for field in ["weightKg", "temperatureC", "pulse", "respirations"] {
        if let Some(value) = body.get(field) {
            let whole = matches!(field, "pulse" | "respirations");
            if !value.as_f64().is_some_and(|n| {
                n.is_finite()
                    && n.abs() < 1_000_000.0
                    && (field == "temperatureC" || n > 0.0)
                    && (!whole || n.fract() == 0.0)
            }) {
                return Err(ApiError::invalid(field,"INVALID_READING","Enter a numeric reading in the displayed units. Rates must be positive whole numbers."));
            }
            result[field] = value.clone();
        }
    }
    if result == json!({}) {
        return Err(ApiError::invalid(
            "readings",
            "READING_REQUIRED",
            "Record at least one measurement.",
        ));
    }
    let note = str_field(body, "note", false, 1000)?;
    if !note.is_empty() {
        result["note"] = json!(note);
    }
    Ok(result)
}

pub async fn observe(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    let data = readings(&body)?;
    let tenant = a.tenant.id;
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("ward.{id}.observation"), &body).await?;
    if let Some(response) = old {
        tx.commit().await?;
        return Ok(Json(response));
    }
    domain::version(
        db::active_admission(&mut tx, tenant, id).await?,
        ver(&body)?,
    )?;
    let observation:Uuid=sqlx::query_scalar("INSERT INTO ward_observations(tenant_id,admission_id,actor,request_id,readings) VALUES($1,$2,$3,$4,$5) RETURNING id")
     .bind(tenant).bind(id).bind(a.user.id).bind(a.request_id.ok_or_else(ApiError::internal)?).bind(data).fetch_one(&mut *tx).await?;
    sqlx::query("UPDATE admissions SET version=version+1 WHERE tenant_id=$1 AND id=$2")
        .bind(tenant)
        .bind(id)
        .execute(&mut *tx)
        .await?;
    let response = json!({"id":observation});
    db::record_change(
        &mut tx,
        &a,
        "observation.recorded",
        "admission",
        id,
        "Ward measurements recorded",
    )
    .await?;
    db::command_finish(&mut tx, tenant, key, &response).await?;
    tx.commit().await?;
    Ok(Json(response))
}

pub async fn observations(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse", "admin"])?;
    let p = filter.validate(50, false, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    sqlx::query("SELECT id FROM admissions WHERE tenant_id=$1 AND id=$2")
        .bind(a.tenant.id)
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let rows=sqlx::query_scalar("SELECT jsonb_build_object('id',o.id,'at',o.recorded_at,'actor',u.name,'values',o.readings)
     FROM ward_observations o JOIN app_users u ON u.tenant_id=o.tenant_id AND u.id=o.actor
     WHERE o.tenant_id=$1 AND o.admission_id=$2 ORDER BY o.recorded_at DESC,o.id LIMIT $3 OFFSET $4")
     .bind(a.tenant.id).bind(id).bind(p.limit+1).bind(p.offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}

pub async fn supply(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "inventory", "admin"])?;
    let p = filter.validate(50, false, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let order:Value=sqlx::query_scalar("SELECT jsonb_build_object('product',m.name,'patient',p.name,'instructions',e.detail->>'body',
      'remaining',e.quantity-coalesce((e.detail->>'filled')::numeric,0),'through',e.detail->>'through','alerts',p.alerts,
      'route',e.detail->>'route','frequency',e.detail->>'frequency')
      FROM clinic_entries e JOIN master_entries m ON m.tenant_id=e.tenant_id AND m.id=(e.detail->>'product')::uuid
      JOIN animals p ON p.tenant_id=e.tenant_id AND p.id=e.patient
      WHERE e.tenant_id=$1 AND e.id=$2 AND e.kind='prescription' AND e.state IN ('authorised','partial')")
       .bind(a.tenant.id).bind(id).fetch_one(&mut *tx).await?;
    let rows=sqlx::query_scalar("SELECT jsonb_build_object('id',l.id,'label',l.label,'expiry',l.detail->>'through','available',b.available)
       FROM clinic_entries rx JOIN clinic_stock b ON b.tenant_id=rx.tenant_id AND b.branch=rx.branch
       JOIN clinic_entries l ON l.tenant_id=b.tenant_id AND l.id=b.lot
       WHERE rx.tenant_id=$1 AND rx.id=$2 AND b.available>0 AND l.state='available'
       AND (SELECT action FROM branch_actions x WHERE x.tenant_id=b.tenant_id AND x.branch=b.branch AND x.subject=l.id
             AND x.action IN ('holdLot','releaseLot') ORDER BY x.created DESC,x.id LIMIT 1) IS DISTINCT FROM 'holdLot'
       AND l.detail->>'product'=rx.detail->>'product' AND (l.detail->>'through')::date>=(now() AT TIME ZONE $3)::date
       ORDER BY (l.detail->>'through')::date,l.id LIMIT $4 OFFSET $5")
       .bind(a.tenant.id).bind(id).bind(&a.tenant.time_zone).bind(p.limit+1).bind(p.offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let Json(mut response) = p.result(rows, revision);
    if response.is_object() {
        response["order"] = order;
    }
    Ok(Json(response))
}

pub async fn clear_departure(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    id: Uuid,
) -> ApiResult<()> {
    let pending:bool=sqlx::query_scalar("SELECT EXISTS(SELECT FROM admissions a JOIN clinic_entries e ON e.tenant_id=a.tenant_id AND e.visit_id=a.visit_id
       WHERE a.tenant_id=$1 AND a.id=$2 AND ((e.kind='encounter' AND e.state='draft')
       OR (e.kind='prescription' AND e.state IN ('draft','authorised','partial'))
       OR (e.kind IN ('lab','imaging') AND e.state NOT IN ('reported','cancelled') AND a.attending='')
       OR (e.kind='result' AND e.state IN ('review','signed') AND (e.detail->>'flag'='Critical' OR a.attending=''))))")
       .bind(tenant).bind(id).fetch_one(&mut **tx).await?;
    if pending {
        return Err(ApiError::collision("VISIT_WORK_PENDING","disposition","Review the linked visit. Resolve open notes, prescriptions and critical reports, and assign diagnostic follow-up."));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_structured_measurements_are_accepted() {
        for bad in [
            json!({"version":1,"pulse":0}),
            json!({"version":1,"respirations":1.1}),
            json!({"version":1,"weightKg":"3"}),
            json!({"version":1,"note":"test"}),
        ] {
            assert!(readings(&bad).is_err());
        }
        assert!(readings(&json!({"version":1,"weightKg":4.05,"pulse":76})).is_ok());
    }
    #[test]
    fn owner_cannot_select_another_patient() {
        assert!(validate_booking(&json!({"action":"slots","patient":"extra"})).is_err());
        assert!(validate_booking(&json!({"action":"slots","day":"2027-02-29"})).is_err());
        assert!(validate_booking(&json!({"action":"slots","day":"2028-02-29"})).is_ok());
    }
}
