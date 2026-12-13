//! Administrator-maintained clinic reference data. Clinical records keep their saved values.
use crate::{
    auth::Auth,
    db, domain,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{
    extract::{Path, Query, State},
    http::HeaderMap,
    Json,
};
use serde::Deserialize;
use serde_json::Value;
use uuid::Uuid;

const KINDS: &[&str] = &[
    "departments",
    "specialties",
    "locations",
    "designations",
    "species",
    "breeds",
    "wards",
    "kennels",
    "complaints",
    "diagnoses",
    "vitals",
    "procedures",
    "vaccines",
    "services",
    "tests",
    "specimens",
    "laboratories",
    "products",
    "medicines",
    "units",
    "suppliers",
    "manufacturers",
    "tariffs",
    "taxes",
    "discounts",
    "payers",
];

fn check_kind(kind: &str) -> ApiResult<()> {
    if !KINDS.contains(&kind) {
        return Err(ApiError::missing());
    }
    Ok(())
}

pub async fn list(
    State(state): State<AppState>,
    user: Auth,
    Path(kind): Path<String>,
    Query(filter): Query<crate::page::Filter>,
) -> ApiResult<Json<Value>> {
    check_kind(&kind)?;
    let p = filter.validate(0, true, true)?;
    let tenant = user.tenant.id;
    let admin = user.user.role == "admin";
    let (mut tx, revision) = crate::page::snapshot(&state.pool, tenant).await?;
    // Unpaged requests supply legacy selection controls.
    let items: Vec<Value> = sqlx::query_scalar(
        "SELECT document FROM master_documents WHERE tenant_id=$1 AND kind=$2 AND (active OR $3)
         AND ($4 IN ('','all') OR active=($4='active')) AND ($5='' OR strpos(lower(concat_ws(' ',name,document->>'code',document->>'notes',document->>'parentName')),lower($5))>0)
         ORDER BY lower(name),id LIMIT NULLIF($6::bigint,0) OFFSET $7",
    ).bind(tenant).bind(&kind).bind(admin).bind(&p.status).bind(&p.q).bind(p.limit).bind(p.offset).fetch_all(&mut *tx).await?;
    if p.limit == 0 {
        tx.commit().await?;
        return Ok(Json(Value::Array(items)));
    }
    let (all,active,total):(i64,i64,i64)=sqlx::query_as("SELECT count(*),count(*) FILTER(WHERE active),count(*) FILTER(WHERE
     ($4 IN ('','all') OR active=($4='active')) AND ($5='' OR strpos(lower(concat_ws(' ',name,document->>'code',document->>'notes',document->>'parentName')),lower($5))>0))
     FROM master_documents WHERE tenant_id=$1 AND kind=$2 AND (active OR $3)").bind(tenant).bind(&kind).bind(admin).bind(&p.status).bind(&p.q).fetch_one(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(
        serde_json::json!({"items":items,"total":total,"all":all,"active":active,"more":p.offset+p.limit<total,"revision":revision.to_string()}),
    ))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Input {
    code: String,
    name: String,
    #[serde(default)]
    notes: String,
    parent_id: Option<Uuid>,
    amount: Option<serde_json::Number>,
    active: bool,
    version: Option<i64>,
}

pub async fn create(
    State(s): State<AppState>,
    a: Auth,
    Path(kind): Path<String>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    save(s, a, kind, None, h, b).await
}
pub async fn update(
    State(s): State<AppState>,
    a: Auth,
    Path((kind, id)): Path<(String, Uuid)>,
    h: HeaderMap,
    Json(b): Json<Value>,
) -> ApiResult<Json<Value>> {
    save(s, a, kind, Some(id), h, b).await
}

fn amount_text(
    currency: &str,
    kind: &str,
    amount: Option<&serde_json::Number>,
) -> ApiResult<Option<String>> {
    let percentage = matches!(kind, "discounts" | "taxes");
    if !(percentage || kind == "tariffs") {
        return if amount.is_none() {
            Ok(None)
        } else {
            Err(ApiError::invalid(
                "amount",
                "AMOUNT_NOT_ALLOWED",
                "This list has no amount.",
            ))
        };
    }
    let number =
        amount.ok_or_else(|| ApiError::invalid("amount", "REQUIRED", "A value is required."))?;
    let raw = number.to_string();
    let value = number
        .as_f64()
        .ok_or_else(|| ApiError::invalid("amount", "INVALID_NUMBER", "Invalid number."))?;
    let digits = if percentage {
        2
    } else {
        match currency {
            "KWD" | "OMR" | "BHD" | "JOD" | "TND" | "IQD" | "LYD" => 3,
            "JPY" | "KRW" | "VND" | "CLP" | "XOF" | "XAF" | "XPF" | "RWF" | "BIF" | "DJF"
            | "GNF" | "KMF" | "PYG" | "UGX" | "VUV" => 0,
            _ => 2,
        }
    };
    if !(0.0..10_000_000_000.0).contains(&value)
        || raw.contains(['e', 'E'])
        || raw
            .split_once('.')
            .is_some_and(|(_, frac)| frac.trim_end_matches('0').len() > digits)
    {
        return Err(ApiError::invalid(
            "amount",
            "INVALID_AMOUNT",
            format!("Use a non-negative amount with up to {digits} decimal places."),
        ));
    }
    if percentage && value > 100.0 {
        return Err(ApiError::invalid(
            "amount",
            "INVALID_PERCENTAGE",
            "Use a percentage from 0 to 100.",
        ));
    }
    Ok(Some(raw))
}

async fn save(
    s: AppState,
    a: Auth,
    kind: String,
    id: Option<Uuid>,
    headers: HeaderMap,
    body: Value,
) -> ApiResult<Json<Value>> {
    a.require(&["admin"])?;
    check_kind(&kind)?;
    let input: Input = crate::contract::decode(
        body.clone(),
        &[
            "code", "name", "notes", "parentId", "amount", "active", "version",
        ],
        &["code", "name", "active"],
    )?;
    if input.version.is_some_and(|v| v < 0) || (id.is_none() && body.get("version").is_some()) {
        return Err(ApiError::invalid(
            "version",
            "INVALID_VERSION",
            "Only updates take the current record version.",
        ));
    }
    let code = input.code.trim().to_ascii_uppercase();
    if code.is_empty()
        || code.len() > 32
        || !code.as_bytes()[0].is_ascii_alphanumeric()
        || !code
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
    {
        return Err(ApiError::invalid("code","INVALID_CODE","Enter a code of 1–32 letters or digits. Dots, dashes and underscores may follow the first character."));
    }
    let name = domain::text(&input.name, "name", 80, true)?;
    let notes = domain::text(&input.notes, "notes", 500, false)?;
    let amount = amount_text(&a.tenant.currency, &kind, input.amount.as_ref())?;
    let parent_kind = match kind.as_str() {
        "specialties" => Some("departments"),
        "breeds" => Some("species"),
        "kennels" => Some("wards"),
        "tariffs" => Some("services"),
        _ => None,
    };
    if parent_kind.is_some() != input.parent_id.is_some() {
        return Err(ApiError::invalid(
            "parentId",
            "INVALID_PARENT",
            "Check the parent selection for this list.",
        ));
    }
    if id.is_some() != input.version.is_some() {
        return Err(ApiError::invalid(
            "version",
            "INVALID_VERSION",
            "Updates require the version of the selected entry.",
        ));
    }
    let tenant = a.tenant.id;
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let receipt = if id.is_none() {
        let (key, cached) = db::command_start(
            &mut tx,
            &a,
            &headers,
            &format!("masters.{kind}.create"),
            &body,
        )
        .await?;
        if let Some(previous) = cached {
            tx.commit().await?;
            return Ok(Json(previous));
        }
        Some(key)
    } else {
        None
    };
    // Serialize setup writes within a clinic so an active child cannot race parent deactivation.
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1::text, 74193))")
        .bind(tenant.to_string())
        .execute(&mut *tx)
        .await?;
    let target = id.unwrap_or_else(Uuid::new_v4);
    let mut action = "master.created";
    if let Some(version) = input.version {
        let (current, was_active): (i64, bool) = sqlx::query_as(
            "SELECT version, active FROM master_entries
            WHERE tenant_id=$1 AND kind=$2 AND id=$3 FOR UPDATE",
        )
        .bind(tenant)
        .bind(&kind)
        .bind(target)
        .fetch_one(&mut *tx)
        .await?;
        if current != version {
            return Err(ApiError::collision(
                "VERSION_CONFLICT",
                "version",
                "This entry changed. Close the editor, refresh and retry.",
            ));
        }
        action = match (was_active, input.active) {
            (true, false) => "master.deactivated",
            (false, true) => "master.reactivated",
            _ => "master.updated",
        };
        if !input.active {
            let linked: bool = sqlx::query_scalar(
                "SELECT EXISTS(SELECT 1 FROM master_entries
                WHERE tenant_id=$1 AND parent_id=$2 AND active)",
            )
            .bind(tenant)
            .bind(target)
            .fetch_one(&mut *tx)
            .await?;
            if linked {
                return Err(ApiError::collision(
                    "MASTER_HAS_DEPENDENTS",
                    "active",
                    "Move or deactivate the linked active entries first.",
                ));
            }
            if kind == "species" && was_active {
                let remains: bool = sqlx::query_scalar(
                    "SELECT EXISTS(SELECT 1 FROM master_entries
                    WHERE tenant_id=$1 AND kind='species' AND active AND id<>$2)",
                )
                .bind(tenant)
                .bind(target)
                .fetch_one(&mut *tx)
                .await?;
                if !remains {
                    return Err(ApiError::collision(
                        "LAST_ACTIVE_SPECIES",
                        "active",
                        "Keep at least one species active for patient registration.",
                    ));
                }
            }
        }
    }
    if let (Some(parent), Some(expected)) = (input.parent_id, parent_kind) {
        let valid: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM master_entries
            WHERE tenant_id=$1 AND kind=$2 AND id=$3 AND (active OR NOT $4))",
        )
        .bind(tenant)
        .bind(expected)
        .bind(parent)
        .bind(input.active)
        .fetch_one(&mut *tx)
        .await?;
        if !valid {
            return Err(ApiError::invalid(
                "parentId",
                "INVALID_PARENT",
                "Select a valid parent in this clinic. Active entries require an active parent.",
            ));
        }
    }
    let duplicate: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM master_entries WHERE tenant_id=$1 AND kind=$2 AND id<>$3
         AND (code=$4 OR (lower(name)=lower($5) AND parent_id IS NOT DISTINCT FROM $6)))",
    )
    .bind(tenant)
    .bind(&kind)
    .bind(target)
    .bind(&code)
    .bind(&name)
    .bind(input.parent_id)
    .fetch_one(&mut *tx)
    .await?;
    if duplicate {
        return Err(ApiError::collision(
            "MASTER_DUPLICATE",
            "code",
            "That code or name is already in use. Check inactive entries too.",
        ));
    }
    let sql = if id.is_none() {
        "INSERT INTO master_entries(tenant_id,kind,id,code,name,parent_id,amount,notes,active)
         VALUES($1,$2,$3,$4,$5,$6,$7::text::numeric,$8,$9)"
    } else {
        "UPDATE master_entries SET code=$4,name=$5,parent_id=$6,amount=$7::text::numeric,
         notes=$8,active=$9,version=version+1,updated_at=now() WHERE tenant_id=$1 AND kind=$2 AND id=$3"
    };
    sqlx::query(sql)
        .bind(tenant)
        .bind(&kind)
        .bind(target)
        .bind(&code)
        .bind(&name)
        .bind(input.parent_id)
        .bind(amount.as_deref())
        .bind(&notes)
        .bind(input.active)
        .execute(&mut *tx)
        .await?;
    let saved: Value =
        sqlx::query_scalar("SELECT document FROM master_documents WHERE tenant_id=$1 AND id=$2")
            .bind(tenant)
            .bind(target)
            .fetch_one(&mut *tx)
            .await?;
    db::record_change(
        &mut tx,
        &a,
        action,
        "master",
        target,
        &format!("{kind} · {code} · {name}"),
    )
    .await?;
    if let Some(key) = receipt {
        db::command_finish(&mut tx, tenant, key, &saved).await?;
    }
    tx.commit().await?;
    Ok(Json(saved))
}
