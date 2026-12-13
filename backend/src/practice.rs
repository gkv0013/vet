//! Authenticated patient directory, chart and appointment reads.
use crate::{
    auth::Auth,
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{
    extract::{Path, Query, State},
    Json,
};
use chrono::NaiveDate;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Search {
    #[serde(default)]
    q: String,
    #[serde(default)]
    page: u32,
    #[serde(default)]
    owners: bool,
    owner_id: Option<Uuid>,
    animal_id: Option<Uuid>,
}

// A POST keeps phone numbers and owner names out of request URLs and access logs.
pub async fn directory(
    State(s): State<AppState>,
    a: Auth,
    Json(input): Json<Value>,
) -> ApiResult<Json<Value>> {
    let filter: Search =
        crate::contract::decode(input, &["q", "page", "owners", "ownerId", "animalId"], &[])?;
    let q = filter.q.trim();
    if q.len() > 256 || filter.page > 100_000 {
        return Err(ApiError::invalid(
            "request",
            "INVALID_SEARCH",
            "Shorten the search or start on the first page.",
        ));
    }
    let digits: String = q.chars().filter(char::is_ascii_digit).collect();
    let phone = if q.chars().any(char::is_alphabetic) {
        ""
    } else {
        &digits
    };
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let offset = i64::from(filter.page) * 24;
    let mut items: Vec<Value> = if filter.owners {
        sqlx::query_scalar(r#"
            SELECT d.document || jsonb_build_object('petCount',
                (SELECT count(*) FROM animals p WHERE p.tenant_id=o.tenant_id AND p.owner_id=o.id))
            FROM owners o JOIN owner_documents d ON (d.tenant_id,d.id)=(o.tenant_id,o.id)
            WHERE o.tenant_id=$1 AND ($2='' OR strpos(lower(o.name), lower($2))>0
              OR strpos(lower(o.email),lower($2))>0 OR ($3<>'' AND strpos(regexp_replace(o.phone,'[^0-9]','','g'), $3)>0))
              AND ($5::uuid IS NULL OR o.id=$5)
            ORDER BY lower(o.name), o.id LIMIT 25 OFFSET $4
        "#).bind(a.tenant.id).bind(q).bind(phone).bind(offset).bind(filter.owner_id)
           .fetch_all(&mut *tx).await?
    } else {
        sqlx::query_scalar(r#"
            SELECT d.document || jsonb_build_object('phone',o.phone,'admissionId',active.id,'ward',active.ward,'bed',active.bed)
            FROM animals p JOIN owners o ON (o.tenant_id,o.id)=(p.tenant_id,p.owner_id)
            JOIN animal_documents d ON (d.tenant_id,d.id)=(p.tenant_id,p.id)
            LEFT JOIN admissions active ON (active.tenant_id,active.animal_id)=(p.tenant_id,p.id)
               AND active.discharged_at IS NULL
            WHERE p.tenant_id=$1 AND ($2='' OR strpos(lower(p.name),lower($2))>0 OR strpos(lower(o.name),lower($2))>0
              OR strpos(lower(p.microchip),lower($2))>0 OR strpos(lower(p.breed),lower($2))>0
              OR strpos(lower(p.species),lower($2))>0 OR starts_with(p.id::text,lower($2))
              OR ($3<>'' AND strpos(regexp_replace(o.phone,'[^0-9]','','g'), $3)>0))
              AND ($5::uuid IS NULL OR p.owner_id=$5) AND ($6::uuid IS NULL OR p.id=$6)
            ORDER BY lower(p.name), p.id LIMIT 25 OFFSET $4
        "#).bind(a.tenant.id).bind(q).bind(phone).bind(offset).bind(filter.owner_id).bind(filter.animal_id)
           .fetch_all(&mut *tx).await?
    };
    tx.commit().await?;
    let more = items.len() > 24;
    items.truncate(24);
    Ok(Json(json!({"items":items, "more":more})))
}

pub async fn chart(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Query(filter): Query<crate::page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(200, false, false)?;
    let (mut tx, revision) = crate::page::snapshot(&s.pool, a.tenant.id).await?;
    let patient:Value=sqlx::query_scalar(r#"
        SELECT d.document || jsonb_build_object('phone',o.phone,'portrait',p.portrait,
           'admissionId',active.id,'ward',active.ward,'bed',active.bed)
        FROM animals p JOIN animal_documents d ON (d.tenant_id,d.id)=(p.tenant_id,p.id)
        JOIN owners o ON (o.tenant_id,o.id)=(p.tenant_id,p.owner_id)
        LEFT JOIN admissions active ON (active.tenant_id,active.animal_id)=(p.tenant_id,p.id) AND active.discharged_at IS NULL
        WHERE p.tenant_id=$1 AND p.id=$2
    "#).bind(a.tenant.id).bind(id).fetch_optional(&mut *tx).await?.ok_or_else(ApiError::missing)?;
    let mut events:Vec<Value>=sqlx::query_scalar(r#"
        SELECT jsonb_build_object('at',at,'kind',kind,'title',title,'detail',detail,'stay',stay,'record',record,'workId',work_id,'visitId',visit_id)
        FROM (
          SELECT admitted_at AS at,'Admission' AS kind,reason AS title,ward AS detail,id AS stay,NULL::jsonb AS record,NULL::uuid AS work_id,NULL::uuid AS visit_id,id AS event_id
            FROM admissions WHERE tenant_id=$1 AND animal_id=$2
          UNION ALL
          SELECT discharged_at,'Departure',reason,ward,id,NULL,NULL,NULL,id FROM admissions
            WHERE tenant_id=$1 AND animal_id=$2 AND discharged_at IS NOT NULL
          UNION ALL
          SELECT t.actual_at,'Care',t.name,t.status,h.id,NULL,NULL,NULL,t.id FROM care_tasks t
            JOIN admissions h ON (h.tenant_id,h.id)=(t.tenant_id,t.admission_id)
            WHERE h.tenant_id=$1 AND h.animal_id=$2 AND t.actual_at IS NOT NULL
          UNION ALL
          SELECT r.updated_at,r.module_id,r.title,r.status,NULL,md.document,NULL,NULL,r.id FROM module_records r
            JOIN module_documents md ON (md.tenant_id,md.id)=(r.tenant_id,r.id)
            WHERE r.tenant_id=$1 AND r.module_id=ANY($6) AND r.data ? 'patient_id' AND r.data->>'patient_id'=($2::uuid)::text
          UNION ALL
          SELECT e.updated,e.kind,e.label,e.state,NULL,NULL,e.id,e.visit_id,e.id
          FROM clinic_entries e
          JOIN jsonb_each(clinic_form()) f ON f.key=e.kind AND (f.value->'read') ? ($3::text)
          WHERE e.tenant_id=$1 AND e.patient=$2
            AND e.kind IN ('encounter','prescription','lab','imaging','result','surgery','anaesthesia',
                           'treatment','prevention','dispense','return','invoice','payment','refund')
        ) history ORDER BY at DESC, kind, title, event_id LIMIT $4 OFFSET $5
    "#).bind(a.tenant.id).bind(id).bind(&a.user.role).bind(p.limit+1).bind(p.offset).bind(crate::api::readable(&s,&a)).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let more = events.len() > p.limit as usize;
    events.truncate(p.limit as usize);
    Ok(Json(
        json!({"patient":patient,"events":events,"more":more,"revision":revision.to_string()}),
    ))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Photo {
    version: i64,
    image: Option<String>,
}

fn photo_input(input: Value) -> ApiResult<Photo> {
    let body: Photo = crate::contract::decode(input, &["version", "image"], &["version", "image"])?;
    if body.version < 0 {
        return Err(ApiError::invalid(
            "version",
            "INVALID_VERSION",
            "Supply the current record version.",
        ));
    }
    if let Some(img) = &body.image {
        let data = img
            .strip_prefix("data:image/jpeg;base64,")
            .unwrap_or_default();
        if !data.starts_with("/9j/")
            || data.len() > 48000
            || !data
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"+/=".contains(&b))
        {
            return Err(ApiError::invalid(
                "image",
                "INVALID_PHOTO",
                "Choose a smaller JPEG photo.",
            ));
        }
    }
    Ok(body)
}

pub async fn portrait(
    State(s): State<AppState>,
    a: Auth,
    Path(id): Path<Uuid>,
    Json(input): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin", "vet", "nurse", "reception"])?;
    let body = photo_input(input)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let actual: i64 =
        sqlx::query_scalar("SELECT version FROM animals WHERE tenant_id=$1 AND id=$2 FOR UPDATE")
            .bind(a.tenant.id)
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?
            .ok_or_else(ApiError::missing)?;
    crate::domain::version(actual, body.version)?;
    sqlx::query("UPDATE animals SET portrait=$3,version=version+1 WHERE tenant_id=$1 AND id=$2")
        .bind(a.tenant.id)
        .bind(id)
        .bind(body.image)
        .execute(&mut *tx)
        .await?;
    db::record_change(
        &mut tx,
        &a,
        "animal.portrait",
        "animal",
        id,
        "Patient photo updated",
    )
    .await?;
    tx.commit().await?;
    Ok(Json(json!({"version":actual+1})))
}

pub async fn appointments(
    State(s): State<AppState>,
    a: Auth,
    Path(day): Path<NaiveDate>,
    Query(filter): Query<crate::page::Filter>,
) -> ApiResult<Json<Value>> {
    let p = filter.validate(500, false, false)?;
    let (mut tx, revision) = crate::page::snapshot(&s.pool, a.tenant.id).await?;
    let mut items:Vec<Value>=sqlx::query_scalar(r#"
        SELECT md.document || jsonb_build_object('patientName',p.name,'ownerName',o.name,'species',p.species)
        FROM (SELECT tenant_id,id,data,(data->>'starts_at')::timestamptz AS start_time
              FROM module_records WHERE tenant_id=$1 AND module_id='appointments'
              AND pg_input_is_valid(data->>'starts_at','timestamp with time zone') OFFSET 0) r
        JOIN module_documents md ON (md.tenant_id,md.id)=(r.tenant_id,r.id)
        LEFT JOIN animals p ON p.tenant_id=r.tenant_id AND p.id=CASE
            WHEN pg_input_is_valid(r.data->>'patient_id','uuid') THEN (r.data->>'patient_id')::uuid END
        LEFT JOIN owners o ON o.tenant_id=p.tenant_id AND o.id=p.owner_id
        WHERE r.start_time >= ($2::date::timestamp AT TIME ZONE $3)
          AND r.start_time < (($2::date+1)::timestamp AT TIME ZONE $3)
        ORDER BY r.start_time,r.id LIMIT $4 OFFSET $5
    "#).bind(a.tenant.id).bind(day).bind(&a.tenant.time_zone).bind(p.limit+1).bind(p.offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let more = items.len() > p.limit as usize;
    items.truncate(p.limit as usize);
    Ok(Json(
        json!({"items":items,"more":more,"revision":revision.to_string()}),
    ))
}

pub async fn record(
    State(s): State<AppState>,
    a: Auth,
    Path((module, id)): Path<(String, Uuid)>,
) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    crate::api::module_read_allowed(&s, &a, &module)?;
    let record: Value = sqlx::query_scalar(
        "SELECT document FROM module_documents WHERE tenant_id=$1 AND module_id=$2 AND id=$3",
    )
    .bind(a.tenant.id)
    .bind(module)
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(ApiError::missing)?;
    tx.commit().await?;
    Ok(Json(record))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_explicit_null_can_remove_a_portrait() {
        let missing = photo_input(json!({"version":1}))
            .err()
            .expect("missing image");
        assert_eq!(missing.reason, "REQUIRED");
        assert_eq!(missing.field.as_deref(), Some("image"));
        assert!(photo_input(json!({"version":1,"img":null})).is_err());
        assert!(photo_input(json!({"version":1,"image":false})).is_err());
        assert!(photo_input(json!({"version":1,"image":null}))
            .unwrap()
            .image
            .is_none());
    }
}
