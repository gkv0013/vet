use crate::{
    auth::{self, Auth},
    db, domain,
    error::{ApiError, ApiResult},
    page, AppState,
};
use axum::{
    extract::{DefaultBodyLimit, Path, Query, State},
    http::{HeaderMap, HeaderValue},
    middleware,
    response::sse::{Event, KeepAlive, Sse},
    routing::{get, post, put},
    Json, Router,
};
use chrono::{DateTime, Duration, NaiveDate, Utc};
use serde_json::{json, Value};
use std::{convert::Infallible, time::Duration as StdDuration};
use tower_http::set_header::SetResponseHeaderLayer;
use uuid::Uuid;

pub fn router(state: AppState) -> Router {
    Router::new()
        .route(
            "/api/health",
            get(|| async { Json(json!({"status":"ok","version":env!("CARGO_PKG_VERSION")})) }),
        )
        .route("/api/ready", get(ready))
        .route(
            "/api/animals/{id}/booking-access",
            post(crate::hospital::access),
        )
        .route("/api/rooms", post(crate::rooms::host))
        .route("/api/owner-call", post(crate::rooms::guest))
        .route("/api/owner-booking", post(crate::hospital::booking))
        .route(
            "/api/admissions/{id}/observations",
            get(crate::hospital::observations).post(crate::hospital::observe),
        )
        .route("/api/work/{id}/supply", get(crate::hospital::supply))
        .route(
            "/api/modules/{module_id}/records/{id}/revisions",
            get(revisions),
        )
        .route(
            "/api/modules/{module_id}/records/{id}/transactions",
            get(crate::registers::view).post(crate::registers::execute),
        )
        .route("/api/register-tasks", get(crate::registers::tasks))
        .route("/api/auth/login", post(auth::login))
        .route(
            "/api/access",
            get(crate::access::staff).post(crate::access::manage),
        )
        .route(
            "/api/auth/methods",
            get(|| async {
                Json(json!({"sso":std::env::var("VET_SSO_KEY").is_ok_and(|v|v.len()>=32)}))
            }),
        )
        .route("/api/auth/activate", post(crate::access::activate))
        .route("/api/auth/federated", post(crate::access::federated))
        .route("/api/auth/factor", post(crate::access::factor))
        .route("/api/auth/me", get(auth::me))
        .route("/api/auth/logout", post(auth::logout))
        .route("/api/staff", get(staff))
        .route("/api/directory/search", post(crate::practice::directory))
        .route("/api/animals/{id}/chart", get(crate::practice::chart))
        .route("/api/animals/{id}/portrait", put(crate::practice::portrait))
        .route("/api/schedule/{day}", get(crate::practice::appointments))
        .route("/api/whiteboard", get(whiteboard))
        .route("/api/follow-ups", get(followups))
        .route("/api/owners", get(owners).post(create_owner))
        .route("/api/animals", get(animals).post(create_animal))
        .route("/api/admissions", post(create_admission))
        .route(
            "/api/admissions/{id}",
            get(admission).patch(update_admission),
        )
        .route("/api/admissions/{id}/condition", post(condition))
        .route("/api/admissions/{id}/tasks", post(create_tasks))
        .route("/api/tasks/{id}/outcome", post(task_outcome))
        .route("/api/admissions/{id}/results", post(create_result))
        .route("/api/results/{id}/transition", post(result_transition))
        .route("/api/admissions/{id}/handover", put(handover))
        .route(
            "/api/admissions/{id}/handover/accept",
            post(accept_handover),
        )
        .route(
            "/api/admissions/{id}/discharge-checklist",
            put(discharge_checklist),
        )
        .route("/api/admissions/{id}/discharge", post(discharge))
        .route(
            "/api/masters/{kind}",
            get(crate::masters::list).post(crate::masters::create),
        )
        .route("/api/masters/{kind}/{id}", put(crate::masters::update))
        .route("/api/work", get(crate::operations::list))
        .route("/api/work/{id}/history", get(crate::operations::history))
        .route("/api/work/{kind}", post(crate::operations::save))
        .route("/api/branches", get(crate::operations::branches))
        .route("/api/owner-summary", post(crate::operations::summary))
        .route("/api/modules", get(modules))
        .route(
            "/api/modules/{module_id}/records",
            get(records).post(create_record),
        )
        .route(
            "/api/modules/{module_id}/records/{id}",
            get(crate::practice::record).put(update_record),
        )
        .route("/api/audit", get(audit))
        .route("/api/audit/{id}/detail", get(audit_detail))
        .route("/api/internal/metrics", get(crate::metrics::scrape))
        .route("/api/desk", get(crate::desk::list).post(crate::desk::save))
        .route("/api/clinic/query", post(crate::clinic::list))
        .route("/api/expansion/{area}/query", post(crate::expansion::query))
        .route(
            "/api/expansion/{area}/command",
            post(crate::expansion::command),
        )
        .route("/api/clinic/command", post(crate::clinic::save))
        .route("/api/clinic/public", post(crate::clinic::public))
        .route("/api/internal/exchange", post(crate::desk::broker))
        .route("/api/internal/terminal", post(crate::connectors::terminal))
        .route("/api/internal/dispatch", post(crate::connectors::dispatch))
        .route(
            "/api/internal/statement",
            post(crate::connectors::statement),
        )
        .route(
            "/api/internal/settlement",
            post(crate::connectors::settlement),
        )
        .route(
            "/api/internal/diagnostics",
            post(crate::connectors::diagnostics),
        )
        .route("/api/operations", get(operations))
        .route("/api/events", get(events))
        .fallback(|| async { ApiError::missing() })
        .layer(DefaultBodyLimit::max(65536))
        .layer(middleware::from_fn(crate::contract::handle))
        .layer(SetResponseHeaderLayer::overriding(
            axum::http::header::CACHE_CONTROL,
            HeaderValue::from_static("no-store"),
        ))
        .layer(SetResponseHeaderLayer::if_not_present(
            axum::http::header::X_CONTENT_TYPE_OPTIONS,
            HeaderValue::from_static("nosniff"),
        ))
        .with_state(state)
}
pub(crate) fn fields(b: &Value, allowed: &[&str]) -> ApiResult<()> {
    let o = b.as_object().ok_or_else(|| {
        ApiError::invalid("request", "INVALID_BODY", "Request must be an object.")
    })?;
    for k in o.keys() {
        if !allowed.contains(&k.as_str()) {
            return Err(ApiError::invalid(
                k,
                "UNKNOWN_FIELD",
                "Remove the unexpected request field.",
            ));
        }
    }
    Ok(())
}
pub(crate) fn str_field(b: &Value, key: &str, required: bool, max: usize) -> ApiResult<String> {
    let s = match b.get(key) {
        None | Some(Value::Null) => "",
        Some(Value::String(s)) => s,
        _ => {
            return Err(ApiError::invalid(
                key,
                "INVALID_TYPE",
                format!("{key} must be text."),
            ))
        }
    };
    domain::text(s, key, max, required)
}
pub(crate) fn uuid_field(b: &Value, key: &str) -> ApiResult<Uuid> {
    Uuid::parse_str(b[key].as_str().unwrap_or("")).map_err(|_| {
        ApiError::invalid(
            key,
            "INVALID_ID",
            format!("{key} must be a valid identifier."),
        )
    })
}
pub(crate) fn ver(b: &Value) -> ApiResult<i64> {
    b["version"].as_i64().filter(|v| *v >= 0).ok_or_else(|| {
        ApiError::invalid(
            "version",
            "INVALID_VERSION",
            "An observed record version is required.",
        )
    })
}
fn timestamp(b: &Value, key: &str) -> ApiResult<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(b[key].as_str().unwrap_or(""))
        .map(|t| t.with_timezone(&Utc))
        .map_err(|_| {
            ApiError::invalid(
                key,
                "INVALID_TIMESTAMP",
                format!("{key} must include an ISO-8601 date, time and timezone."),
            )
        })
}
async fn staff(State(s): State<AppState>, a: Auth) -> ApiResult<Json<Value>> {
    let rows:Vec<Value>=sqlx::query_scalar("SELECT jsonb_build_object('id',id,'name',name,'email',email,'role',role) FROM app_users WHERE tenant_id=$1 AND active ORDER BY name").bind(a.tenant.id).fetch_all(&s.pool).await?;
    Ok(Json(json!(rows)))
}
async fn owners(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(1000, true, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let rows=sqlx::query_scalar("SELECT document FROM owner_documents WHERE tenant_id=$1 AND ($4='' OR strpos(lower(document::text),lower($4))>0) ORDER BY document->>'name',id LIMIT $2 OFFSET $3").bind(a.tenant.id).bind(p.limit+1).bind(p.offset).bind(&p.q).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}
async fn create_owner(
    State(s): State<AppState>,
    a: Auth,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse", "reception"])?;
    fields(&b, &["name", "phone", "email", "notes"])?;
    let name = str_field(&b, "name", true, 200)?;
    let phone = str_field(&b, "phone", false, 60)?;
    let email = str_field(&b, "email", false, 254)?;
    let notes = str_field(&b, "notes", false, 5000)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) = db::command_start(&mut tx, &a, &h, "owners.create", &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    let id = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO owners(id,tenant_id,name,phone,email,notes) VALUES($1,$2,$3,$4,$5,$6)",
    )
    .bind(id)
    .bind(a.tenant.id)
    .bind(name)
    .bind(phone)
    .bind(email)
    .bind(notes)
    .execute(&mut *tx)
    .await?;
    let value: Value =
        sqlx::query_scalar("SELECT document FROM owner_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    db::record_change(
        &mut tx,
        &a,
        "owner.created",
        "owner",
        id,
        "Owner registered",
    )
    .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &value).await?;
    tx.commit().await?;
    Ok(Json(value))
}
async fn animals(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(1000, true, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let rows=sqlx::query_scalar("SELECT document FROM animal_documents WHERE tenant_id=$1 AND ($4='' OR strpos(lower(document::text),lower($4))>0) ORDER BY document->>'name',id LIMIT $2 OFFSET $3").bind(a.tenant.id).bind(p.limit+1).bind(p.offset).bind(&p.q).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}
async fn create_animal(
    State(s): State<AppState>,
    a: Auth,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse", "reception"])?;
    fields(
        &b,
        &[
            "ownerId",
            "name",
            "species",
            "breed",
            "sex",
            "birthDate",
            "weightKg",
            "microchip",
            "alerts",
        ],
    )?;
    let owner = uuid_field(&b, "ownerId")?;
    let name = str_field(&b, "name", true, 200)?;
    let species = str_field(&b, "species", true, 80)?;
    let breed = str_field(&b, "breed", false, 120)?;
    let sex = str_field(&b, "sex", false, 60)?;
    let microchip = str_field(&b, "microchip", false, 100)?;
    if b.get("birthDate")
        .is_some_and(|v| !v.is_null() && !v.is_string())
    {
        return Err(ApiError::invalid(
            "birthDate",
            "INVALID_DATE",
            "Birth date must be a date string or null.",
        ));
    }
    let birth =
        match b["birthDate"].as_str().filter(|v| !v.is_empty()) {
            Some(v) => Some(NaiveDate::parse_from_str(v, "%Y-%m-%d").map_err(|_| {
                ApiError::invalid("birthDate", "INVALID_DATE", "Invalid birth date.")
            })?),
            None => None,
        };
    let weight = if b["weightKg"].is_null() {
        None
    } else {
        Some(
            b["weightKg"]
                .as_f64()
                .filter(|v| v.is_finite() && *v > 0.0 && *v <= 100000.0)
                .ok_or_else(|| {
                    ApiError::invalid(
                        "weightKg",
                        "INVALID_WEIGHT",
                        "Weight must be a positive number in kilograms.",
                    )
                })?,
        )
    };
    let alerts = b.get("alerts").cloned().unwrap_or_else(|| json!([]));
    if !alerts.as_array().is_some_and(|v| {
        v.len() <= 30 && v.iter().all(|v| v.as_str().is_some_and(|s| s.len() <= 200))
    }) {
        return Err(ApiError::invalid(
            "alerts",
            "INVALID_ALERTS",
            "Alerts must be a list of short text labels.",
        ));
    }
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) = db::command_start(&mut tx, &a, &h, "animals.create", &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    if let Some(birth_date) = birth {
        // Birth dates are calendar dates in the clinic's timezone, not UTC instants.
        let clinic_today: NaiveDate =
            sqlx::query_scalar("SELECT (CURRENT_TIMESTAMP AT TIME ZONE $1)::date")
                .bind(&a.tenant.time_zone)
                .fetch_one(&mut *tx)
                .await?;
        if birth_date > clinic_today {
            return Err(ApiError::invalid(
                "birthDate",
                "DATE_IN_FUTURE",
                "Birth date cannot be in the future in the clinic's timezone.",
            ));
        }
    }
    let owner_exists: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM owners WHERE tenant_id=$1 AND id=$2)")
            .bind(a.tenant.id)
            .bind(owner)
            .fetch_one(&mut *tx)
            .await?;
    if !owner_exists {
        return Err(ApiError::missing());
    }
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO animals(id,tenant_id,owner_id,name,species,breed,sex,birth_date,weight_kg,microchip,alerts) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9::float8,$10,$11)").bind(id).bind(a.tenant.id).bind(owner).bind(name).bind(species).bind(breed).bind(sex).bind(birth).bind(weight).bind(microchip).bind(alerts).execute(&mut *tx).await?;
    let value: Value =
        sqlx::query_scalar("SELECT document FROM animal_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    db::record_change(
        &mut tx,
        &a,
        "animal.created",
        "animal",
        id,
        "Animal registered",
    )
    .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &value).await?;
    tx.commit().await?;
    Ok(Json(value))
}
async fn whiteboard(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(500, false, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let total: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM admissions WHERE tenant_id=$1 AND discharged_at IS NULL",
    )
    .bind(a.tenant.id)
    .fetch_one(&mut *tx)
    .await?;
    let patients: Vec<Value> = sqlx::query_scalar("SELECT * FROM stay_page($1,false,$2,$3)")
        .bind(a.tenant.id)
        .bind(p.offset)
        .bind(p.limit)
        .fetch_all(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(
        json!({"patients":patients,"serverTime":Utc::now(),"revision":revision,"total":total,"limit":p.limit,"truncated":total>p.limit,"more":total>p.offset+p.limit}),
    ))
}
async fn followups(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(500, false, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let rows = sqlx::query_scalar("SELECT * FROM stay_page($1,true,$3,$2)")
        .bind(a.tenant.id)
        .bind(p.limit + 1)
        .bind(p.offset)
        .fetch_all(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}
async fn admission(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn create_admission(
    State(s): State<AppState>,
    a: Auth,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse", "reception"])?;
    fields(
        &b,
        &[
            "animalId",
            "ward",
            "bed",
            "reason",
            "attending",
            "nurse",
            "visitId",
        ],
    )?;
    let animal = uuid_field(&b, "animalId")?;
    let ward = str_field(&b, "ward", true, 100)?;
    let bed = str_field(&b, "bed", false, 80)?;
    let reason = str_field(&b, "reason", true, 2000)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) = db::command_start(&mut tx, &a, &h, "admissions.create", &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    let visit = b
        .get("visitId")
        .map(|_| uuid_field(&b, "visitId"))
        .transpose()?;
    if let Some(v) = visit {
        sqlx::query("SELECT clinic_lock($1)")
            .bind(a.tenant.id)
            .execute(&mut *tx)
            .await?;
        let valid:bool=sqlx::query_scalar("SELECT EXISTS(SELECT FROM module_records WHERE tenant_id=$1 AND module_id='appointments' AND id=$2 AND status='arrived' AND data->>'patient_id'=$3)")
            .bind(a.tenant.id).bind(v).bind(animal.to_string()).fetch_one(&mut *tx).await?;
        if !valid {
            return Err(ApiError::collision(
                "VISIT_PATIENT_MISMATCH",
                "visitId",
                "Choose the checked-in visit for this patient.",
            ));
        }
    }
    let attending = db::resolve_staff(
        &mut tx,
        a.tenant.id,
        &str_field(&b, "attending", false, 200)?,
        &["vet"],
        true,
    )
    .await?;
    let nurse = db::resolve_staff(
        &mut tx,
        a.tenant.id,
        &str_field(&b, "nurse", false, 200)?,
        &["vet", "nurse"],
        true,
    )
    .await?;
    let exists: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM animals WHERE tenant_id=$1 AND id=$2)")
            .bind(a.tenant.id)
            .bind(animal)
            .fetch_one(&mut *tx)
            .await?;
    if !exists {
        return Err(ApiError::missing());
    }
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO admissions(id,tenant_id,animal_id,ward,bed,reason,attending,nurse,visit_id) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9)").bind(id).bind(a.tenant.id).bind(animal).bind(ward).bind(bed).bind(reason).bind(attending).bind(nurse).bind(visit).execute(&mut *tx).await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?;
    db::record_change(
        &mut tx,
        &a,
        "admission.created",
        "admission",
        id,
        "Patient admitted",
    )
    .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn update_admission(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse", "reception"])?;
    fields(
        &b,
        &["version", "ward", "bed", "attending", "nurse", "stage"],
    )?;
    let expected = ver(&b)?;
    let stage = str_field(&b, "stage", true, 80)?;
    domain::one_of(
        &stage,
        &[
            "admitted",
            "active_care",
            "procedure",
            "recovery",
            "discharge_preparation",
        ],
        "stage",
    )?;
    let ward = str_field(&b, "ward", true, 100)?;
    let bed = str_field(&b, "bed", false, 80)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    domain::version(
        db::active_admission(&mut tx, a.tenant.id, id).await?,
        expected,
    )?;
    let attending = db::resolve_staff(
        &mut tx,
        a.tenant.id,
        &str_field(&b, "attending", false, 200)?,
        &["vet"],
        true,
    )
    .await?;
    let nurse = db::resolve_staff(
        &mut tx,
        a.tenant.id,
        &str_field(&b, "nurse", false, 200)?,
        &["vet", "nurse"],
        true,
    )
    .await?;
    sqlx::query("UPDATE admissions SET ward=$3,bed=$4,attending=$5,nurse=$6,stage=$7,version=version+1 WHERE tenant_id=$1 AND id=$2").bind(a.tenant.id).bind(id).bind(ward).bind(bed).bind(attending).bind(nurse).bind(stage).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "admission.updated",
        "admission",
        id,
        "Location, team or stay stage updated",
    )
    .await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn condition(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet"])?;
    fields(&b, &["version", "condition", "note"])?;
    let expected = ver(&b)?;
    let condition = str_field(&b, "condition", true, 80)?;
    domain::one_of(
        &condition,
        &["not_assessed", "stable", "monitoring", "priority_review"],
        "condition",
    )?;
    let note = str_field(&b, "note", true, 2000)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("admissions.{id}.condition"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    domain::version(
        db::active_admission(&mut tx, a.tenant.id, id).await?,
        expected,
    )?;
    sqlx::query("UPDATE admissions SET condition=$3,condition_assessed_at=now(),condition_assessed_by=$4,version=version+1 WHERE tenant_id=$1 AND id=$2").bind(a.tenant.id).bind(id).bind(&condition).bind(&a.user.name).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "condition.assessed",
        "admission",
        id,
        &format!("Clinical condition: {condition}. {note}"),
    )
    .await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn create_tasks(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    fields(
        &b,
        &["name", "kind", "dueAt", "repeatCount", "intervalMinutes"],
    )?;
    let name = str_field(&b, "name", true, 200)?;
    let kind = str_field(&b, "kind", true, 60)?;
    domain::one_of(
        &kind,
        &[
            "observation",
            "medication",
            "feeding",
            "procedure",
            "communication",
            "other",
        ],
        "kind",
    )?;
    if matches!(kind.as_str(), "medication" | "procedure") {
        a.require(&["vet"])?;
    }
    let due = timestamp(&b, "dueAt")?;
    let count = match b.get("repeatCount") {
        None => 1,
        Some(v) => v.as_i64().ok_or_else(|| {
            ApiError::invalid(
                "repeatCount",
                "INVALID_REPEAT_COUNT",
                "Repeat count must be an integer.",
            )
        })?,
    };
    let interval = match b.get("intervalMinutes") {
        None => 0,
        Some(v) => v.as_i64().ok_or_else(|| {
            ApiError::invalid(
                "intervalMinutes",
                "INVALID_INTERVAL",
                "Interval minutes must be an integer.",
            )
        })?,
    };
    if count > i32::MAX as i64 || count < i32::MIN as i64 {
        return Err(ApiError::invalid(
            "repeatCount",
            "INVALID_REPEAT_COUNT",
            "Invalid repeat count.",
        ));
    }
    domain::recurrence(count as i32, interval)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("admissions.{id}.tasks"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    db::active_admission(&mut tx, a.tenant.id, id).await?;
    let current: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM care_tasks WHERE tenant_id=$1 AND admission_id=$2",
    )
    .bind(a.tenant.id)
    .bind(id)
    .fetch_one(&mut *tx)
    .await?;
    if current + count > 2000 {
        return Err(ApiError::invalid(
            "repeatCount",
            "TASK_LIMIT_REACHED",
            "This admission has reached its supported care occurrence limit.",
        ));
    }
    let mut rows = Vec::new();
    for i in 0..count {
        let task_id = Uuid::new_v4();
        let when = due
            .checked_add_signed(Duration::minutes(interval * i))
            .ok_or_else(|| {
                ApiError::invalid(
                    "intervalMinutes",
                    "INVALID_INTERVAL",
                    "Invalid schedule interval.",
                )
            })?;
        sqlx::query("INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at) VALUES($1,$2,$3,$4,$5,$6)").bind(task_id).bind(a.tenant.id).bind(id).bind(&name).bind(&kind).bind(when).execute(&mut *tx).await?;
        let v: Value =
            sqlx::query_scalar("SELECT document FROM task_documents WHERE tenant_id=$1 AND id=$2")
                .bind(a.tenant.id)
                .bind(task_id)
                .fetch_one(&mut *tx)
                .await?;
        rows.push(v);
    }
    db::record_change(
        &mut tx,
        &a,
        "care.scheduled",
        "admission",
        id,
        &format!("{count} care occurrence(s) scheduled"),
    )
    .await?;
    let v = json!(rows);
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn task_outcome(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    fields(&b, &["version", "status", "actualAt", "note"])?;
    let expected = ver(&b)?;
    let status = str_field(&b, "status", true, 50)?;
    if status == "cancelled" {
        a.require(&["vet"])?;
    }
    let actual = timestamp(&b, "actualAt")?;
    let note = str_field(&b, "note", false, 5000)?;
    domain::outcome(&status, actual, Utc::now(), &note)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) = db::command_start(&mut tx, &a, &h, &format!("tasks.{id}.outcome"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    // All inpatient commands acquire the parent admission before the child row.
    // This serializes departure with outcome reconciliation and avoids lock inversion.
    let admission_id: Uuid =
        sqlx::query_scalar("SELECT admission_id FROM care_tasks WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    db::lock_admission(&mut tx, a.tenant.id, admission_id).await?;
    let (version,old_status):(i64,String)=sqlx::query_as("SELECT version,status FROM care_tasks WHERE tenant_id=$1 AND id=$2 AND admission_id=$3 FOR UPDATE").bind(a.tenant.id).bind(id).bind(admission_id).fetch_one(&mut *tx).await?;
    domain::version(version, expected)?;
    if old_status != "scheduled" {
        return Err(ApiError::collision(
            "OUTCOME_ALREADY_RECORDED",
            "status",
            "This occurrence already has an outcome. Its factual history cannot be overwritten.",
        ));
    }
    let (admitted,departed,kind):(DateTime<Utc>,Option<DateTime<Utc>>,String)=sqlx::query_as("SELECT a.admitted_at,a.discharged_at,t.kind FROM admissions a JOIN care_tasks t ON t.tenant_id=a.tenant_id AND t.admission_id=a.id WHERE a.tenant_id=$1 AND a.id=$2 AND t.id=$3").bind(a.tenant.id).bind(admission_id).bind(id).fetch_one(&mut *tx).await?;
    if actual < admitted {
        return Err(ApiError::invalid(
            "actualAt",
            "BEFORE_ADMISSION",
            "The actual time cannot precede this admission.",
        ));
    }
    if status == "completed"
        && !matches!(kind.as_str(), "communication" | "other")
        && departed.is_some_and(|departure| actual > departure)
    {
        return Err(ApiError::invalid("actualAt","AFTER_DISCHARGE","Inpatient care can be recorded later, but its actual completion time must be before departure. Reconcile unperformed work with an explicit exception."));
    }
    sqlx::query("UPDATE care_tasks SET status=$3,actual_at=$4,recorded_at=now(),performed_by=$5,note=$6,version=version+1 WHERE tenant_id=$1 AND id=$2").bind(a.tenant.id).bind(id).bind(&status).bind(actual).bind(&a.user.name).bind(&note).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "care.outcome_recorded",
        "care_task",
        id,
        &format!("Care outcome: {status}"),
    )
    .await?;
    let v: Value =
        sqlx::query_scalar("SELECT document FROM task_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn create_result(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    fields(&b, &["name"])?;
    let name = str_field(&b, "name", true, 200)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("admissions.{id}.results"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    db::active_admission(&mut tx, a.tenant.id, id).await?;
    let result_id = Uuid::new_v4();
    sqlx::query("INSERT INTO lab_results(id,tenant_id,admission_id,name,history) VALUES($1,$2,$3,$4,$5)")
        .bind(result_id)
        .bind(a.tenant.id)
        .bind(id)
        .bind(name)
        .bind(json!([{"fromStatus":null,"toStatus":"ordered","summary":"","actor":a.user.name,"actorId":a.user.id,"at":Utc::now()}]))
        .execute(&mut *tx)
        .await?;
    db::record_change(
        &mut tx,
        &a,
        "diagnostic.ordered",
        "result",
        result_id,
        "Diagnostic work requested",
    )
    .await?;
    let v: Value =
        sqlx::query_scalar("SELECT document FROM result_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(result_id)
            .fetch_one(&mut *tx)
            .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn result_transition(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    fields(&b, &["version", "status", "summary"])?;
    let expected = ver(&b)?;
    let status = str_field(&b, "status", true, 50)?;
    if status == "reviewed" {
        a.require(&["vet"])?;
    }
    let summary = str_field(
        &b,
        "summary",
        matches!(status.as_str(), "resulted" | "reviewed" | "communicated"),
        10000,
    )?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("results.{id}.transition"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    let (version, old_status): (i64, String) = sqlx::query_as(
        "SELECT version,status FROM lab_results WHERE tenant_id=$1 AND id=$2 FOR UPDATE",
    )
    .bind(a.tenant.id)
    .bind(id)
    .fetch_one(&mut *tx)
    .await?;
    domain::version(version, expected)?;
    domain::result_transition(&old_status, &status)?;
    let event = json!([{"fromStatus":old_status,"toStatus":status,"summary":summary,"actor":a.user.name,"actorId":a.user.id,"at":Utc::now()}]);
    sqlx::query("UPDATE lab_results SET status=$3,summary=CASE WHEN $4='' THEN summary ELSE $4 END,reviewed_by=CASE WHEN $3='reviewed' THEN $5 ELSE reviewed_by END,reviewed_at=CASE WHEN $3='reviewed' THEN now() ELSE reviewed_at END,version=version+1,history=history || $6::jsonb WHERE tenant_id=$1 AND id=$2").bind(a.tenant.id).bind(id).bind(&status).bind(summary).bind(&a.user.name).bind(event).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "diagnostic.transitioned",
        "result",
        id,
        &format!("Diagnostic status: {status}"),
    )
    .await?;
    let v: Value =
        sqlx::query_scalar("SELECT document FROM result_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn handover(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    fields(&b, &["version", "note", "toStaff"])?;
    let expected = ver(&b)?;
    let note = str_field(&b, "note", true, 10000)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    db::active_admission(&mut tx, a.tenant.id, id).await?;
    let (target_id, target) = db::resolve_staff_identity(
        &mut tx,
        a.tenant.id,
        &str_field(&b, "toStaff", true, 200)?,
        &["vet", "nurse"],
    )
    .await?;
    let existing: Option<(i64,Value)> = sqlx::query_as(
        "SELECT version,to_jsonb(handovers)-'tenant_id' FROM handovers WHERE tenant_id=$1 AND admission_id=$2 FOR UPDATE",
    )
    .bind(a.tenant.id)
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?;
    domain::version(existing.as_ref().map(|x| x.0).unwrap_or(0), expected)?;
    sqlx::query("INSERT INTO handovers(tenant_id,admission_id,note,from_staff,to_staff,to_staff_id) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(tenant_id,admission_id) DO UPDATE SET note=EXCLUDED.note,from_staff=EXCLUDED.from_staff,to_staff=EXCLUDED.to_staff,to_staff_id=EXCLUDED.to_staff_id,accepted_at=NULL,accepted_by=NULL,version=handovers.version+1").bind(a.tenant.id).bind(id).bind(note).bind(&a.user.name).bind(target).bind(target_id).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "handover.updated",
        "admission",
        id,
        &format!(
            "Handover prepared; recipient acceptance pending. Previous handover: {}",
            existing.map(|x| x.1).unwrap_or(Value::Null)
        ),
    )
    .await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?["handover"].clone();
    tx.commit().await?;
    Ok(Json(v))
}
async fn accept_handover(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse"])?;
    fields(&b, &["version"])?;
    let expected = ver(&b)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) = db::command_start(
        &mut tx,
        &a,
        &h,
        &format!("admissions.{id}.handover.accept"),
        &b,
    )
    .await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    db::active_admission(&mut tx, a.tenant.id, id).await?;
    let (version,to_staff,accepted):(i64,Option<Uuid>,bool)=sqlx::query_as("SELECT version,to_staff_id,accepted_at IS NOT NULL FROM handovers WHERE tenant_id=$1 AND admission_id=$2 FOR UPDATE").bind(a.tenant.id).bind(id).fetch_one(&mut *tx).await?;
    domain::version(version, expected)?;
    if to_staff != Some(a.user.id) {
        return Err(ApiError::forbidden());
    }
    if accepted {
        return Err(ApiError::collision(
            "HANDOVER_ALREADY_ACCEPTED",
            "version",
            "This handover has already been accepted.",
        ));
    }
    sqlx::query("UPDATE handovers SET accepted_at=now(),accepted_by=$3,version=version+1 WHERE tenant_id=$1 AND admission_id=$2").bind(a.tenant.id).bind(id).bind(&a.user.name).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "handover.accepted",
        "admission",
        id,
        "Handover responsibility accepted by designated recipient",
    )
    .await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?["handover"].clone();
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn discharge_checklist(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse", "reception"])?;
    let flags = [
        "medicalApproved",
        "instructionsReady",
        "medicinesReady",
        "followUpAssigned",
        "ownerInformed",
    ];
    fields(
        &b,
        &[
            "version",
            "medicalApproved",
            "instructionsReady",
            "medicinesReady",
            "followUpAssigned",
            "ownerInformed",
        ],
    )?;
    let expected = ver(&b)?;
    let mut checklist = serde_json::Map::new();
    for flag in flags {
        checklist.insert(
            flag.to_owned(),
            Value::Bool(b[flag].as_bool().ok_or_else(|| {
                ApiError::invalid(
                    flag,
                    "INVALID_BOOLEAN",
                    format!("{flag} must be true or false."),
                )
            })?),
        );
    }
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    domain::version(
        db::active_admission(&mut tx, a.tenant.id, id).await?,
        expected,
    )?;
    let current: Value =
        sqlx::query_scalar("SELECT discharge FROM admissions WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    if current["medicalApproved"] != b["medicalApproved"] {
        a.require(&["vet"])?;
    }
    sqlx::query(
        "UPDATE admissions SET discharge=$3,version=version+1 WHERE tenant_id=$1 AND id=$2",
    )
    .bind(a.tenant.id)
    .bind(id)
    .bind(Value::Object(checklist))
    .execute(&mut *tx)
    .await?;
    db::record_change(
        &mut tx,
        &a,
        "discharge.checklist_updated",
        "admission",
        id,
        "Discharge checklist updated; patient has not departed",
    )
    .await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn discharge(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet", "nurse", "reception"])?;
    fields(&b, &["version", "note", "disposition"])?;
    let expected = ver(&b)?;
    let note = str_field(&b, "note", true, 5000)?;
    let disposition = if b.get("disposition").is_none() {
        "routine".to_owned()
    } else {
        str_field(&b, "disposition", true, 40)?
    };
    domain::one_of(
        &disposition,
        &["routine", "transfer", "against_advice", "deceased"],
        "disposition",
    )?;
    let routine = disposition == "routine";
    if !routine {
        a.require(&["vet"])?;
    }
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("admissions.{id}.discharge"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    domain::version(
        db::active_admission(&mut tx, a.tenant.id, id).await?,
        expected,
    )?;
    if routine {
        sqlx::query("SELECT clinic_lock($1)")
            .bind(a.tenant.id)
            .execute(&mut *tx)
            .await?;
        crate::hospital::clear_departure(&mut tx, a.tenant.id, id).await?;
    }
    let value = db::admission(&mut tx, a.tenant.id, id).await?;
    if routine
        && ![
            "medicalApproved",
            "instructionsReady",
            "medicinesReady",
            "followUpAssigned",
            "ownerInformed",
        ]
        .iter()
        .all(|f| value["discharge"][f].as_bool() == Some(true))
    {
        return Err(ApiError::collision(
            "CHECKLIST_INCOMPLETE",
            "disposition",
            "Complete the discharge checklist before recording departure.",
        ));
    }
    let overdue:i64=sqlx::query_scalar("SELECT count(*) FROM care_tasks WHERE tenant_id=$1 AND admission_id=$2 AND status='scheduled' AND due_at<=now()").bind(a.tenant.id).bind(id).fetch_one(&mut *tx).await?;
    if routine && overdue > 0 {
        return Err(ApiError::collision(
            "CARE_PENDING",
            "disposition",
            "Resolve due or overdue care explicitly before departure.",
        ));
    }
    let pending:i64=sqlx::query_scalar("SELECT count(*) FROM lab_results WHERE tenant_id=$1 AND admission_id=$2 AND status<>'communicated'").bind(a.tenant.id).bind(id).fetch_one(&mut *tx).await?;
    if pending > 0 && value["attending"].as_str().unwrap_or("").is_empty() {
        if routine {
            return Err(ApiError::collision(
                "FOLLOW_UP_UNASSIGNED",
                "attending",
                "Assign a veterinarian responsible for pending diagnostic follow-up.",
            ));
        }
        sqlx::query("UPDATE admissions SET attending=$3 WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .bind(&a.user.name)
            .execute(&mut *tx)
            .await?;
    }
    sqlx::query("UPDATE admissions SET stage='discharged',discharged_at=now(),disposition=$3,departure_note=$4,version=version+1 WHERE tenant_id=$1 AND id=$2").bind(a.tenant.id).bind(id).bind(&disposition).bind(&note).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "patient.departed",
        "admission",
        id,
        &format!("Actual departure recorded: {disposition}. {note}"),
    )
    .await?;
    let v = db::admission(&mut tx, a.tenant.id, id).await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn modules(State(s): State<AppState>, a: Auth) -> Json<Value> {
    Json(Value::Array(permitted_modules(&s, &a).cloned().collect()))
}
fn permitted_modules<'a>(s: &'a AppState, a: &'a Auth) -> impl Iterator<Item = &'a Value> {
    s.catalog.as_array().into_iter().flatten().filter(move |m| {
        match m["group"].as_str().unwrap_or("") {
            "Platform and governance" => a.user.role == "admin",
            "Finance" => matches!(a.user.role.as_str(), "admin" | "billing" | "vet"),
            "Stock and procurement" => {
                matches!(a.user.role.as_str(), "admin" | "inventory" | "vet")
            }
            "Clinical care" | "Hospital care" | "Diagnostics" | "Medicines" | "Specialty care"
            | "Regional services" => matches!(a.user.role.as_str(), "admin" | "vet" | "nurse"),
            "Access and identity" | "Client services" | "Practice operations" => true,
            _ => false,
        }
    })
}

pub(crate) fn readable(s: &AppState, a: &Auth) -> Vec<String> {
    permitted_modules(s, a)
        .filter_map(|m| m["id"].as_str().map(str::to_owned))
        .collect()
}
pub(crate) fn module_read_allowed(s: &AppState, a: &Auth, id: &str) -> ApiResult<()> {
    if !s
        .catalog
        .as_array()
        .into_iter()
        .flatten()
        .any(|m| m["id"] == id)
    {
        return Err(ApiError::missing());
    }
    if !permitted_modules(s, a).any(|m| m["id"] == id) {
        return Err(ApiError::forbidden());
    }
    Ok(())
}
pub(crate) fn module_write_allowed(s: &AppState, a: &Auth, module_id: &str) -> ApiResult<()> {
    let m = s
        .catalog
        .as_array()
        .and_then(|v| v.iter().find(|m| m["id"].as_str() == Some(module_id)))
        .ok_or_else(ApiError::missing)?;
    let group = m["group"].as_str().unwrap_or("");
    match group {
        "Clinical care" | "Hospital care" | "Diagnostics" | "Medicines" | "Specialty care"
        | "Regional services" => a.require(&["admin", "vet", "nurse"]),
        "Finance" => a.require(&["admin", "billing"]),
        "Stock and procurement" => a.require(&["admin", "inventory"]),
        "Platform and governance" => a.require(&["admin"]),
        "Access and identity" | "Client services" | "Practice operations" => {
            a.require(&["admin", "vet", "nurse", "reception", "billing", "inventory"])
        }
        _ => Err(ApiError::forbidden()),
    }
}
async fn records(
    State(s): State<AppState>,
    a: Auth,
    Path(module_id): Path<String>,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    module_read_allowed(&s, &a, &module_id)?;
    let p = filter.validate(1000, true, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let rows=sqlx::query_scalar("SELECT md.document || coalesce((
      SELECT jsonb_build_object('transaction',jsonb_build_object('state',coalesce(w.state,e.state),'version',e.source_version,
        'assigned',e.result->>'assigned','due',e.result->>'due'))
      FROM register_events e LEFT JOIN clinic_entries w ON w.tenant_id=e.tenant_id AND w.id=e.work_id
        AND clinic_form()->w.kind->'read' ? $6
      WHERE e.tenant_id=md.tenant_id AND e.record_id=md.id ORDER BY e.step DESC LIMIT 1
    ),'{}') FROM module_documents md WHERE tenant_id=$1 AND module_id=$5
    AND ($4='' OR strpos(lower(concat_ws(' ',document->>'title',document->>'status',document->'data')),lower($4))>0)
    ORDER BY updated_at DESC,id LIMIT $2 OFFSET $3").bind(a.tenant.id).bind(p.limit+1).bind(p.offset).bind(&p.q).bind(&module_id).bind(&a.user.role).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}
fn require_clinical_attestation(a: &Auth, module: &str, status: &str) -> ApiResult<()> {
    if matches!(
        (module, status),
        ("consultations", "signed" | "amended")
            | ("prescriptions", "authorized")
            | ("travel_certificates", "signed" | "issued")
    ) {
        a.require(&["vet"])?;
    }
    Ok(())
}

async fn clinical_context(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    a: &Auth,
    module: &str,
    reason: &str,
) -> ApiResult<()> {
    if matches!(
        module,
        "consultations" | "travel_certificates" | "prescriptions"
    ) {
        sqlx::query("SELECT set_config('app.actor_id',$1,true),set_config('app.request_id',$2,true),set_config('app.reason',$3,true)")
         .bind(a.user.id.to_string()).bind(a.request_id.ok_or_else(ApiError::internal)?.to_string()).bind(reason).execute(&mut **tx).await?;
    }
    Ok(())
}
async fn revisions(
    State(s): State<AppState>,
    a: Auth,
    Path((module, id)): Path<(String, Uuid)>,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse"])?;
    module_read_allowed(&s, &a, &module)?;
    let p = filter.validate(50, false, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let items=sqlx::query_scalar("SELECT jsonb_build_object('version',r.version,'at',r.recorded_at,'actor',r.actor_name,'actorId',r.actor_id,'requestId',r.request_id,'reason',r.reason,'title',r.title,'status',r.status,'data',r.data)
     FROM clinical_revisions r JOIN module_records m ON m.id=r.record_id AND m.tenant_id=r.tenant_id
     WHERE r.tenant_id=$1 AND r.record_id=$2 AND m.module_id=$3 ORDER BY r.version DESC LIMIT $4 OFFSET $5")
    .bind(a.tenant.id).bind(id).bind(module).bind(p.limit+1).bind(p.offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(items, revision))
}
async fn create_record(
    State(s): State<AppState>,
    a: Auth,
    Path(module_id): Path<String>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    module_write_allowed(&s, &a, &module_id)?;
    fields(&b, &["title", "status", "data"])?;
    let title = str_field(&b, "title", true, 200)?;
    let status = str_field(&b, "status", true, 80)?;
    let data = b.get("data").cloned().unwrap_or_else(|| json!({}));
    domain::validate_module(&s.catalog, &module_id, &title, &status, &data)?;
    require_clinical_attestation(&a, &module_id, &status)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    if module_id == "appointments" {
        sqlx::query("SELECT set_config('app.actor_id',$1,true), clinic_lock($2)")
            .bind(a.user.id.to_string())
            .bind(a.tenant.id)
            .execute(&mut *tx)
            .await?;
    }
    let (key, old) =
        db::command_start(&mut tx, &a, &h, &format!("modules.{module_id}.create"), &b).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    let id = Uuid::new_v4();
    clinical_context(&mut tx, &a, &module_id, "").await?;
    sqlx::query("INSERT INTO module_records(id,tenant_id,module_id,title,status,data) VALUES($1,$2,$3,$4,$5,$6)").bind(id).bind(a.tenant.id).bind(&module_id).bind(title).bind(status).bind(data).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "module.record_created",
        &module_id,
        id,
        "Module documentation record created; no external or ledger side effects",
    )
    .await?;
    let v: Value =
        sqlx::query_scalar("SELECT document FROM module_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    db::command_finish(&mut tx, a.tenant.id, key, &v).await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn update_record(
    State(s): State<AppState>,
    a: Auth,
    Path((module_id, id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    module_write_allowed(&s, &a, &module_id)?;
    fields(
        &b,
        &["version", "title", "status", "data", "amendmentReason"],
    )?;
    let reason = str_field(&b, "amendmentReason", false, 500)?;
    let expected = ver(&b)?;
    let title = str_field(&b, "title", true, 200)?;
    let status = str_field(&b, "status", true, 80)?;
    let data = b.get("data").cloned().unwrap_or_else(|| json!({}));
    domain::validate_module(&s.catalog, &module_id, &title, &status, &data)?;
    require_clinical_attestation(&a, &module_id, &status)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    if module_id == "appointments" {
        sqlx::query("SELECT set_config('app.actor_id',$1,true), clinic_lock($2)")
            .bind(a.user.id.to_string())
            .bind(a.tenant.id)
            .execute(&mut *tx)
            .await?;
    }
    let (current, previous_status):(i64, String)=sqlx::query_as("SELECT version,status FROM module_records WHERE tenant_id=$1 AND module_id=$2 AND id=$3 FOR UPDATE").bind(a.tenant.id).bind(&module_id).bind(id).fetch_one(&mut *tx).await?;
    domain::version(current, expected)?;
    require_clinical_attestation(&a, &module_id, &previous_status)?;
    clinical_context(&mut tx, &a, &module_id, &reason).await?;
    sqlx::query("UPDATE module_records SET title=$4,status=$5,data=$6,version=version+1,updated_at=now() WHERE tenant_id=$1 AND module_id=$2 AND id=$3").bind(a.tenant.id).bind(&module_id).bind(id).bind(title).bind(status).bind(data).execute(&mut *tx).await?;
    db::record_change(
        &mut tx,
        &a,
        "module.record_updated",
        &module_id,
        id,
        "Module documentation record updated; no external or ledger side effects",
    )
    .await?;
    let v: Value =
        sqlx::query_scalar("SELECT document FROM module_documents WHERE tenant_id=$1 AND id=$2")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    tx.commit().await?;
    Ok(Json(v))
}
async fn audit(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet"])?;
    let p = filter.validate(500, true, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let rows=sqlx::query_scalar("SELECT jsonb_build_object('id',id,'at',at,'actor',actor,'actorId',actor_id,'requestId',request_id,'action',action,'entityType',entity_type,'entityId',entity_id,'summary',preview,'hasDetail',sensitive)
    FROM (SELECT ev.*, action IN ('condition.assessed','patient.departed') AS sensitive,
        CASE WHEN action IN ('condition.assessed','patient.departed') THEN 'Clinical note hidden' ELSE summary END AS preview
        FROM audit_events ev WHERE tenant_id=$1) feed
    WHERE ($4='' OR strpos(lower(concat_ws(' ',actor,action,entity_type,entity_id,preview,actor_id,request_id)),lower($4))>0)
    ORDER BY id DESC LIMIT $2 OFFSET $3").bind(a.tenant.id).bind(p.limit+1).bind(p.offset).bind(&p.q).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}
async fn audit_detail(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<i64>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet"])?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let summary:String=sqlx::query_scalar("SELECT summary FROM audit_events WHERE tenant_id=$1 AND id=$2 AND action IN ('condition.assessed','patient.departed')")
        .bind(a.tenant.id).bind(id).fetch_one(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(json!({"summary":summary})))
}
async fn ready(State(s): State<AppState>) -> ApiResult<Json<Value>> {
    match tokio::time::timeout(
        StdDuration::from_secs(2),
        sqlx::query("SELECT 1 FROM tenants LIMIT 1").execute(&s.pool),
    )
    .await
    {
        Ok(Ok(_)) => Ok(Json(json!({"status":"ready"}))),
        _ => Err(ApiError::new(
            axum::http::StatusCode::SERVICE_UNAVAILABLE,
            "not_ready",
            "Service is not ready.",
        )),
    }
}
async fn operations(State(s): State<AppState>, a: Auth) -> ApiResult<Json<Value>> {
    a.require(&["admin"])?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let pending: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM outbox WHERE tenant_id=$1 AND processed_at IS NULL",
    )
    .bind(a.tenant.id)
    .fetch_one(&mut *tx)
    .await?;
    let lag:i64=sqlx::query_scalar("SELECT coalesce(extract(epoch FROM now()-min(created_at))::bigint,0) FROM outbox WHERE tenant_id=$1 AND processed_at IS NULL").bind(a.tenant.id).fetch_one(&mut *tx).await?;
    let processed: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM outbox WHERE tenant_id=$1 AND processed_at IS NOT NULL",
    )
    .bind(a.tenant.id)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(
        json!({"requests":crate::metrics::summary(),"oldestPendingSeconds":lag,"poolSize":s.pool.size(),"poolIdle":s.pool.num_idle(),"pendingInternalEvents":pending,"processedInternalEvents":processed,"externalIntegrationsConnected":false}),
    ))
}
async fn events(
    State(s): State<AppState>,
    a: Auth,
) -> Sse<impl futures_core::Stream<Item = Result<Event, Infallible>>> {
    let mut rx = s.changes.subscribe();
    let tenant = a.tenant.id.to_string();
    let pool = s.pool.clone();
    let session = a.session_hash.clone();
    let stream = async_stream::stream! {
     let mut session_check=tokio::time::interval(StdDuration::from_secs(20));
     yield Ok(Event::default().event("changed").data(json!({"revision":Utc::now().timestamp_millis()}).to_string()));
     loop{
      tokio::select!{
       notice=rx.recv()=>{match notice{Ok(id) if id==tenant=>{yield Ok(Event::default().event("changed").data(json!({"revision":Utc::now().timestamp_millis()}).to_string()));},Err(tokio::sync::broadcast::error::RecvError::Lagged(_))=>{yield Ok(Event::default().event("changed").data("{}"));},Err(tokio::sync::broadcast::error::RecvError::Closed)=>break,_=>{}}},
       _=session_check.tick()=>{
        let valid=sqlx::query_scalar::<_,bool>("SELECT EXISTS(SELECT 1 FROM sessions s JOIN app_users u ON u.id=s.user_id WHERE s.token_hash=$1 AND s.expires_at>now() AND u.active)").bind(&session).fetch_one(&pool).await.unwrap_or(false);
        if !valid{yield Ok(Event::default().event("session_expired").data("{}"));break}
       }
      }
     }
    };
    Sse::new(stream).keep_alive(KeepAlive::new().interval(StdDuration::from_secs(10)))
}
