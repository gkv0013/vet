use argon2::{password_hash::SaltString, Argon2, PasswordHasher};
use chrono::{Duration, Utc};
use serde_json::json;
use sqlx::PgPool;
use uuid::Uuid;

pub async fn seed(pool: &PgPool, password: &str) -> Result<(), Box<dyn std::error::Error>> {
    if password.len() < 12 {
        return Err("DEMO_PASSWORD must contain at least 12 characters".into());
    }
    let salt = SaltString::generate(&mut rand::rngs::OsRng);
    let password_hash = Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .map_err(|_| "Demo password hashing failed")?
        .to_string();
    let users = [
        ("doctor@demo.vet", "Dr Maya", "vet"),
        ("doctor2@demo.vet", "Dr Omar", "vet"),
        ("nurse@demo.vet", "Nurse Asha", "nurse"),
        ("nurse2@demo.vet", "Tech Ravi", "nurse"),
        ("reception@demo.vet", "Reception Team", "reception"),
        ("admin@demo.vet", "Clinic Admin", "admin"),
        ("billing@demo.vet", "Billing Team", "billing"),
        ("inventory@demo.vet", "Inventory Team", "inventory"),
    ];
    for (index, code, name, country, currency, tz) in [
        (
            1,
            "demo",
            "Demonstration Veterinary Hospital",
            "IN",
            "INR",
            "Asia/Kolkata",
        ),
        (
            2,
            "demo2",
            "Second Demonstration Clinic",
            "AE",
            "AED",
            "Asia/Dubai",
        ),
    ] {
        let tenant = Uuid::parse_str(&format!("10000000-0000-0000-0000-{index:012}"))?;
        let mut tx = pool.begin().await?;
        let inserted=sqlx::query("INSERT INTO tenants(id,code,name,country,currency,time_zone) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(code) DO NOTHING")
   .bind(tenant).bind(code).bind(name).bind(country).bind(currency).bind(tz).execute(&mut *tx).await?.rows_affected();
        for (email, staff, role) in users {
            sqlx::query("INSERT INTO app_users(id,tenant_id,name,email,role,password_hash) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(tenant_id,email) DO NOTHING")
    .bind(Uuid::new_v4()).bind(tenant).bind(staff).bind(email).bind(role).bind(&password_hash).execute(&mut *tx).await?;
        }
        if inserted == 0 {
            tx.commit().await?;
            continue;
        }
        sqlx::query("SELECT set_config('app.tenant_id',$1,true)")
            .bind(tenant.to_string())
            .execute(&mut *tx)
            .await?;
        let now = Utc::now();
        let specimens = [
            (
                "Rocky",
                "Dog",
                "Critical care",
                "ICU 01",
                "priority_review",
                "Dr Maya",
                "Nurse Asha",
                "active_care",
                "Post-procedure monitoring",
            ),
            (
                "Luna",
                "Cat",
                "General ward",
                "CAT 03",
                "monitoring",
                "Dr Omar",
                "Nurse Asha",
                "active_care",
                "Observation and diagnostic workup",
            ),
            (
                "Bella",
                "Dog",
                "Recovery",
                "REC 02",
                "stable",
                "Dr Maya",
                "Tech Ravi",
                "recovery",
                "Procedure recovery",
            ),
            (
                "Milo",
                "Cat",
                "Isolation",
                "ISO 01",
                "stable",
                "Dr Omar",
                "Tech Ravi",
                "active_care",
                "Isolation care",
            ),
            (
                "Zara",
                "Dog",
                "Recovery",
                "REC 04",
                "stable",
                "Dr Maya",
                "Nurse Asha",
                "discharge_preparation",
                "Discharge preparation",
            ),
            (
                "Simba",
                "Cat",
                "General ward",
                "CAT 05",
                "not_assessed",
                "",
                "",
                "admitted",
                "Admission assessment pending",
            ),
            (
                "Coco",
                "Rabbit",
                "General ward",
                "EXO 01",
                "monitoring",
                "Dr Maya",
                "Tech Ravi",
                "active_care",
                "Observation and feeding review",
            ),
            (
                "Bruno",
                "Dog",
                "Critical care",
                "ICU 02",
                "priority_review",
                "Dr Omar",
                "Nurse Asha",
                "active_care",
                "Close observation",
            ),
        ];
        let count = if index == 1 { 8 } else { 2 };
        for (n, (animal_name, species, ward, bed, condition, attending, nurse, stage, reason)) in
            specimens.into_iter().take(count).enumerate()
        {
            let owner = Uuid::new_v4();
            let animal = Uuid::new_v4();
            let admission = Uuid::new_v4();
            sqlx::query("INSERT INTO owners(id,tenant_id,name,email,notes) VALUES($1,$2,$3,$4,$5)")
                .bind(owner)
                .bind(tenant)
                .bind(format!("Demo owner {}", n + 1))
                .bind(format!("owner{}@example.invalid", n + 1))
                .bind("Fictional demonstration record; no external communications.")
                .execute(&mut *tx)
                .await?;
            let alerts = match n {
                0 => json!(["Allergy alert — review chart"]),
                3 => json!(["Isolation precautions"]),
                7 => json!(["Handling alert"]),
                _ => json!([]),
            };
            sqlx::query("INSERT INTO animals(id,tenant_id,owner_id,name,species,alerts) VALUES($1,$2,$3,$4,$5,$6)").bind(animal).bind(tenant).bind(owner).bind(animal_name).bind(species).bind(alerts).execute(&mut *tx).await?;
            sqlx::query("INSERT INTO admissions(id,tenant_id,animal_id,ward,bed,reason,condition,condition_assessed_at,condition_assessed_by,attending,nurse,stage,admitted_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)")
    .bind(admission).bind(tenant).bind(animal).bind(ward).bind(bed).bind(reason).bind(condition)
    .bind(if condition=="not_assessed"{None}else{Some(now-Duration::minutes(15))}).bind(if attending.is_empty(){None}else{Some(attending)})
    .bind(attending).bind(nurse).bind(stage).bind(now-Duration::hours(3)).execute(&mut *tx).await?;
            if condition != "not_assessed" {
                let offset = match n {
                    0 => -20,
                    1 => 0,
                    7 => -15,
                    _ => 30,
                };
                let (task_name, kind) = if n == 4 {
                    ("Prepare owner instructions", "communication")
                } else {
                    ("Nursing observations", "observation")
                };
                sqlx::query("INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at) VALUES($1,$2,$3,$4,$5,$6)").bind(Uuid::new_v4()).bind(tenant).bind(admission).bind(task_name).bind(kind).bind(now+Duration::minutes(offset)).execute(&mut *tx).await?;
                if n != 4 {
                    sqlx::query("INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at) VALUES($1,$2,$3,'Care-plan review','other',$4)").bind(Uuid::new_v4()).bind(tenant).bind(admission).bind(now+Duration::minutes(90)).execute(&mut *tx).await?;
                }
                sqlx::query("INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at,status,actual_at,recorded_at,performed_by,note) VALUES($1,$2,$3,'Comfort check','observation',$4,'completed',$4,$4,$5,'Fictional demo event')").bind(Uuid::new_v4()).bind(tenant).bind(admission).bind(now-Duration::minutes(30)).bind(nurse).execute(&mut *tx).await?;
                let recipient: Uuid =
                    sqlx::query_scalar("SELECT id FROM app_users WHERE tenant_id=$1 AND name=$2")
                        .bind(tenant)
                        .bind(nurse)
                        .fetch_one(&mut *tx)
                        .await?;
                sqlx::query("INSERT INTO handovers(tenant_id,admission_id,note,from_staff,to_staff,to_staff_id) VALUES($1,$2,$3,$4,$5,$6)").bind(tenant).bind(admission).bind("Review outstanding tasks and results. This is a fictional handover for testing.").bind(attending).bind(nurse).bind(recipient).execute(&mut *tx).await?;
            }
            if [0, 1, 3, 7].contains(&n) {
                let status = if [1, 7].contains(&n) {
                    "resulted"
                } else {
                    "ordered"
                };
                let summary = if status == "resulted" {
                    "Fictional report ready for clinician review. No clinical values supplied."
                } else {
                    ""
                };
                sqlx::query("INSERT INTO lab_results(id,tenant_id,admission_id,name,status,summary,history) VALUES($1,$2,$3,'Demonstration diagnostic report',$4,$5,$6)").bind(Uuid::new_v4()).bind(tenant).bind(admission).bind(status).bind(summary).bind(json!([{"fromStatus":null,"toStatus":status,"summary":summary,"actor":"Demo initializer","at":now}])).execute(&mut *tx).await?;
            }
        }
        sqlx::query("INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary) VALUES($1,'Demo initializer','demo.seeded','tenant',$2,'Fictional demonstration data created')").bind(tenant).bind(tenant.to_string()).execute(&mut *tx).await?;
        tx.commit().await?;
    }
    Ok(())
}
