use crate::{
    access::gateway,
    api::{fields, str_field, uuid_field, ver},
    auth::Auth,
    db, domain,
    error::{ApiError, ApiResult},
    page, AppState,
};
use axum::{
    extract::{Query, State},
    http::HeaderMap,
    Extension, Json,
};
use chrono::NaiveDate;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Browse {
    branch: Option<Uuid>,
    section: String,
    from: Option<String>,
    through: Option<String>,
    #[serde(default)]
    q: String,
    #[serde(default)]
    page: u32,
    size: Option<u32>,
}
fn date(v: &str) -> ApiResult<NaiveDate> {
    NaiveDate::parse_from_str(v, "%Y-%m-%d")
        .ok()
        .filter(|d| d.to_string() == v && !v.starts_with("0000"))
        .ok_or_else(|| ApiError::invalid("day", "INVALID_DAY", "Select a valid business date."))
}
pub async fn list(
    State(s): State<AppState>,
    a: Auth,
    Query(q): Query<Browse>,
) -> ApiResult<Json<Value>> {
    let (t, u) = (a.tenant.id, a.user.id);
    let b = q.branch.or(a.user.desk_branch).unwrap_or(t);
    let limit = q.size.unwrap_or(25);
    if q.page > 1_000_000 || !(1..=100).contains(&limit) {
        return Err(ApiError::invalid(
            "page",
            "INVALID_PAGE",
            "Select a page size from 1 to 100.",
        ));
    }
    let accounting = matches!(
        q.section.as_str(),
        "accounts" | "ledger" | "payables" | "bank" | "unmatched" | "bankHistory"
    );
    let services = matches!(
        q.section.as_str(),
        "visits"
            | "contacts"
            | "rounds"
            | "team"
            | "timebook"
            | "materials"
            | "stockLog"
            | "remittance"
            | "settlements"
    );
    let formulary = matches!(q.section.as_str(), "products" | "pairs");
    if !accounting && !services && !formulary {
        domain::one_of(
            &q.section,
            &[
                "balances",
                "trial",
                "closings",
                "stock",
                "earnings",
                "rates",
                "documents",
                "jobs",
                "sources",
            ],
            "section",
        )?;
    }
    let search = domain::text(&q.q, "q", 160, false)?.to_lowercase();
    let (mut tx, rev) = page::snapshot(&s.pool, t).await?;
    let (zone,country,currency,today,_role):(String,String,String,NaiveDate,String)=sqlx::query_as(
  "SELECT desk_zone($1,$2),desk_country($1,$2),clinic_currency($1,$2),(now() AT TIME ZONE desk_zone($1,$2))::date,desk_guard($1,$2,$3)")
   .bind(t).bind(b).bind(u).fetch_one(&mut *tx).await?;
    let hi = q.through.as_deref().map(date).transpose()?.unwrap_or(today);
    let lo = q
        .from
        .as_deref()
        .map(date)
        .transpose()?
        .unwrap_or_else(|| hi - chrono::Duration::days(29));
    if (hi - lo).num_days() < 0 || (hi - lo).num_days() > 365 {
        return Err(ApiError::invalid(
            "from",
            "INVALID_DATE_RANGE",
            "Choose a range of up to 366 days.",
        ));
    }
    let mut rows: Vec<Value> = sqlx::query_scalar(if formulary {
        "SELECT * FROM formulary_rows($1,$2,$3,$4,$5,$6,$7,$8,$9)"
    } else if services {
        "SELECT * FROM service_rows($1,$2,$3,$4,$5,$6,$7,$8,$9)"
    } else if accounting {
        "SELECT * FROM accounting_rows($1,$2,$3,$4,$5,$6,$7,$8,$9)"
    } else {
        "SELECT * FROM desk_rows($1,$2,$3,$4,$5,$6,$7,$8,$9)"
    })
    .bind(t)
    .bind(b)
    .bind(u)
    .bind(&q.section)
    .bind(lo)
    .bind(hi)
    .bind(search)
    .bind(i64::from(q.page) * i64::from(limit))
    .bind(i64::from(limit) + 1)
    .fetch_all(&mut *tx)
    .await?;
    let more = rows.len() > limit as usize;
    rows.truncate(limit as usize);
    let summary: Value = if accounting {
        sqlx::query_scalar("SELECT accounting_summary($1,$2,$3,$4,$5)")
            .bind(t)
            .bind(b)
            .bind(&q.section)
            .bind(lo)
            .bind(hi)
            .fetch_one(&mut *tx)
            .await?
    } else if matches!(a.user.role.as_str(), "admin" | "billing")
        && matches!(q.section.as_str(), "balances" | "trial" | "closings")
    {
        sqlx::query_scalar("SELECT desk_summary($1,$2,$3,$4)")
            .bind(t)
            .bind(b)
            .bind(lo)
            .bind(hi)
            .fetch_one(&mut *tx)
            .await?
    } else {
        Value::Null
    };
    let profile: Option<Value> = if q.section == "documents" {
        sqlx::query_scalar("SELECT desk_profile($1,$2,$3)")
            .bind(t)
            .bind(b)
            .bind(hi)
            .fetch_one(&mut *tx)
            .await?
    } else {
        None
    };
    tx.commit().await?;
    Ok(Json(
        json!({"branch":b,"country":country,"zone":zone,"currency":currency,"profile":profile,"today":today,"from":lo,"through":hi,
 "summary":summary,"items":rows,"more":more,"size":limit,"page":q.page,"revision":rev.to_string()}),
    ))
}

fn validate_accounting(body: &Value, action: &str) -> ApiResult<&'static str> {
    let mut allowed = vec!["action", "branch", "currency", "note"];
    if matches!(
        action,
        "match" | "unmatch" | "voidLine" | "paySupplier" | "reverse" | "offset" | "undoOffset"
    ) {
        uuid_field(body, "id")?;
        ver(body)?;
        allowed.extend(["id", "version"]);
    }
    str_field(body, "currency", true, 3)?;
    str_field(body, "note", true, 300)?;
    if matches!(action, "adjust" | "paySupplier" | "reverse") {
        str_field(body, "reference", true, 100)?;
        allowed.push("reference");
    }
    if matches!(action, "adjust" | "paySupplier" | "closeBank") {
        str_field(body, "amount", true, 17)?;
        allowed.push("amount");
    }
    match action {
        "adjust" => {
            for account in ["debit", "credit"] {
                str_field(body, account, true, 40)?;
                allowed.push(account);
            }
        }
        "closeBank" => {
            date(&str_field(body, "day", true, 10)?)?;
            allowed.push("day");
        }
        "importBank" => {
            allowed.push("lines");
            let lines = body["lines"]
                .as_array()
                .filter(|v| (1..=200).contains(&v.len()))
                .ok_or_else(|| {
                    ApiError::invalid(
                        "lines",
                        "INVALID_STATEMENT",
                        "Provide 1 to 200 statement lines.",
                    )
                })?;
            for line in lines {
                fields(line, &["reference", "day", "amount"])?;
                str_field(line, "reference", true, 100)?;
                date(&str_field(line, "day", true, 10)?)?;
                str_field(line, "amount", true, 17)?;
            }
        }
        "match" => {
            allowed.push("sources");
            let sources = body["sources"]
                .as_array()
                .filter(|v| (1..=50).contains(&v.len()))
                .ok_or_else(|| {
                    ApiError::invalid("sources", "INVALID_MATCH", "Select 1 to 50 postings.")
                })?;
            for id in sources {
                Uuid::parse_str(id.as_str().unwrap_or("")).map_err(|_| {
                    ApiError::invalid("sources", "INVALID_ID", "Select a valid posting.")
                })?;
            }
        }
        _ => {}
    }
    fields(body, &allowed)?;
    Ok("accounting")
}

fn validate(body: &Value) -> ApiResult<&'static str> {
    let op = body["action"].as_str().unwrap_or("");
    if matches!(op, "excludePair" | "retirePair") {
        let mut allowed = vec!["branch", "action", "id", "version", "note"];
        if op == "excludePair" {
            allowed.push("reference");
            str_field(body, "reference", true, 32)?;
        }
        fields(body, &allowed)?;
        uuid_field(body, "id")?;
        ver(body)?;
        str_field(body, "note", true, 600)?;
        return Ok("formulary");
    }
    if matches!(
        op,
        "adjust"
            | "paySupplier"
            | "reverse"
            | "closeBank"
            | "importBank"
            | "match"
            | "unmatch"
            | "voidLine"
            | "offset"
            | "undoOffset"
    ) {
        return validate_accounting(body, op);
    }
    if matches!(
        op,
        "clockIn"
            | "clockOut"
            | "leave"
            | "approveLeave"
            | "declineLeave"
            | "grossPay"
            | "credential"
            | "carePlan"
            | "completePlan"
            | "contact"
            | "fluid"
            | "temperature"
            | "holdLot"
            | "releaseLot"
            | "supplierBill"
            | "adjudicate"
    ) {
        uuid_field(body, "id")?;
        ver(body)?;
        str_field(body, "note", true, 600)?;
        if body.get("day").is_some() {
            date(&str_field(body, "day", true, 10)?)?;
        }
        return Ok("service");
    }
    let mut allowed = vec!["action", "branch"];
    if !matches!(op, "profile" | "close") {
        uuid_field(body, "id")?;
        ver(body)?;
        allowed.extend(["id", "version"]);
    }
    let (service, extra): (&str, &[&str]) = match op {
        "allocate" | "cost" => ("finance", &["amount", "note"]),
        "collect" => ("finance", &["amount", "note", "method"]),
        "approve" | "settle" => ("finance", &[]),
        "close" => ("finance", &["opening", "amount", "day", "note"]),
        "profile" => (
            "documents",
            &["day", "locale", "taxId", "legalName", "address"],
        ),
        "review" => ("documents", &["reference", "route", "licence", "note"]),
        "invoiceXml" => ("documents", &[]),
        "queue" | "export" | "cancel" | "retry" => ("exchange", &[]),
        "import" => ("exchange", &["resource", "priority"]),
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Select a desk action.",
            ))
        }
    };
    allowed.extend_from_slice(extra);
    fields(body, &allowed)?;
    for &key in extra {
        if key == "resource" {
            let resource = &body[key];
            if !resource.is_object() || resource.get("basedOn").is_some_and(|x| !x.is_array()) {
                return Err(ApiError::invalid(
                    key,
                    "INVALID_RESOURCE",
                    "Supply one structured response.",
                ));
            }
            continue;
        }
        let text = str_field(
            body,
            key,
            !matches!(key, "licence" | "priority"),
            if key == "address" { 500 } else { 300 },
        )?;
        if key == "day" {
            date(&text)?;
        }
        if key == "priority" && !text.is_empty() {
            domain::one_of(&text, &["Routine", "Urgent", "Critical"], key)?;
        }
        if matches!(key, "opening" | "amount")
            && !text.bytes().all(|b| b.is_ascii_digit() || b == b'.')
        {
            return Err(ApiError::invalid(
                key,
                "INVALID_MONEY",
                "Use decimal units.",
            ));
        }
    }
    Ok(service)
}
pub async fn save(
    State(s): State<AppState>,
    a: Auth,
    headers: HeaderMap,
    Json(mut body): Json<Value>,
) -> ApiResult<Json<Value>> {
    let b = uuid_field(&body, "branch")?;
    let service = validate(&body)?;
    if body["action"] == "import" && body.get("priority").is_none() {
        body["priority"] = json!("Routine");
    }
    let sql = match service {
        "formulary" => "SELECT formulary_save($1,$2,$3,$4)",
        "service" => "SELECT service_save($1,$2,$3,$4)",
        "accounting" if matches!(body["action"].as_str(), Some("offset" | "undoOffset")) => {
            "SELECT accounting_offset($1,$2,$3,$4)"
        }
        "accounting" => "SELECT accounting_save($1,$2,$3,$4)",
        "finance" => "SELECT desk_finance($1,$2,$3,$4)",
        "exchange" => "SELECT desk_exchange($1,$2,$3,$4)",
        _ => "SELECT desk_documents($1,$2,$3,$4)",
    };
    let t = a.tenant.id;
    let mut tx = db::tenant_tx(&s.pool, t).await?;
    let (key, old) = db::command_start(&mut tx, &a, &headers, "desk.execute", &body).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    sqlx::query("SELECT set_config('app.request_id',$1,true)")
        .bind(a.request_id.ok_or_else(ApiError::internal)?.to_string())
        .execute(&mut *tx)
        .await?;
    let saved: Value = sqlx::query_scalar(sql)
        .bind(t)
        .bind(b)
        .bind(a.user.id)
        .bind(&body)
        .fetch_one(&mut *tx)
        .await?;
    let record = uuid_field(&saved, "id")?;
    let event = format!("desk.{}", body["action"].as_str().unwrap_or_default());
    db::record_change(
        &mut tx,
        &a,
        &event,
        service,
        record,
        "Branch operation recorded",
    )
    .await?;
    db::command_finish(&mut tx, t, key, &saved).await?;
    tx.commit().await?;
    Ok(Json(saved))
}

pub async fn broker(
    State(s): State<AppState>,
    Extension(trace): Extension<Uuid>,
    h: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    gateway(&h, "VET_BRIDGE_KEY")?;
    let code = str_field(&body, "tenant", true, 80)?;
    let action = str_field(&body, "action", true, 20)?;
    match action.as_str() {
        "take" => {
            fields(&body, &["tenant", "action", "kind"])?;
            domain::one_of(
                &str_field(&body, "kind", true, 16)?,
                &["payment", "whatsapp", "email", "sms"],
                "kind",
            )?;
        }
        "paid" | "ready" | "expired" => {
            fields(
                &body,
                &[
                    "tenant",
                    "action",
                    "id",
                    "lease",
                    "reference",
                    "url",
                    "amountMinor",
                    "client",
                    "currency",
                    "live",
                ],
            )?;
            if !body["amountMinor"].is_i64() {
                return Err(ApiError::invalid(
                    "amountMinor",
                    "INVALID_MONEY",
                    "Expected minor units.",
                ));
            }
        }
        "failed" | "uncertain" | "accepted" => {
            fields(&body, &["tenant", "action", "id", "lease", "reference"])?
        }
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Check the callback type.",
            ))
        }
    }
    if action != "take" {
        uuid_field(&body, "id")?;
        uuid_field(&body, "lease")?;
    }
    let t: Uuid = sqlx::query_scalar("SELECT id FROM tenants WHERE code=$1")
        .bind(code)
        .fetch_one(&s.pool)
        .await?;
    let mut tx = db::tenant_tx(&s.pool, t).await?;
    sqlx::query("SELECT set_config('app.request_id',$1,true)")
        .bind(trace.to_string())
        .execute(&mut *tx)
        .await?;
    let response = sqlx::query_scalar("SELECT desk_broker($1,$2)")
        .bind(t)
        .bind(body)
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(response))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn accounting_validates_before_posting() {
        let mut batch = json!({"action":"importBank","currency":"GBP","note":"demo","lines":[{"day":"2026-02-28","reference":"DEP-1","amount":"-10.45"}]});
        assert_eq!(validate(&batch).unwrap(), "accounting");
        batch["lines"][0]["day"] = json!("2026-02-29");
        assert!(validate(&batch).is_err());
        batch["lines"] = json!([]);
        assert!(validate(&batch).is_err());
        let mut payment = json!({"action":"paySupplier","currency":"INR","id":Uuid::new_v4(),"amount":"7","note":"demo","reference":"S1"});
        assert!(validate(&payment).is_err());
        payment["version"] = json!(1);
        assert!(validate(&payment).is_ok());
        payment["role"] = json!("admin");
        assert!(validate(&payment).is_err());
    }

    #[test]
    fn rejects_bad_dates_and_unknown_fields() {
        assert!(date("2026-02-29").is_err());
        assert!(validate(&json!({"action":"close","opening":"4","amount":"3.75","day":"2026-04-30","note":"Demo"})).is_ok());
        assert!(validate(&json!({"action":"close","opening":"0","amount":"2","day":"2026-04-30","note":"OK","actor":"spoof"})).is_err());
    }
}
