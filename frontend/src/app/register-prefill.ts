import type { ModuleRecord } from "./models";
import { localInput } from "./clinical";

// Suggestions only. Never convert narrative line items, payer names, drug
// descriptions or free-text IDs into priced lines or authoritative quantities.
export function registerDefaults(source: ModuleRecord, kind: string, zone: string) {
  const d = source.data;
  const fields: Record<string, string> = {};
  function put(key: string, value: unknown) {
    if (value != null && value !== "") fields[key] = String(value);
  }
  function time(key: string, value: unknown) {
    if (typeof value === "string" && value) put(key, localInput(value, zone));
  }
  put("patient", d["patient_id"] ?? d["dam_patient_id"] ?? d["patient_scope"] ?? d["patient_or_visit_group"]);
  put("branch", d["branch_id"] ?? d["source_location_id"]);
  put("provider", d["surgeon_staff_id"] ?? d["preferred_clinician_id"] ?? d["staff_id"]);
  put("resource", d["resource_id"]);
  time("start", d["starts_at"] ?? d["planned_at"] ?? d["scheduled_at"] ?? d["available_from"]);
  time("end", d["ends_at"] ?? d["expires_at"] ?? d["available_until"]);
  const names: Record<string, string> = {
    offer: "service", queue: "presenting_signs", encounter: "chief_complaint", surgery: "procedure",
    purchase: "purchase_reference", plan: "plan_name", message: "purpose", herd: "group_name",
    stay: "service_type", prevention: "care_item", lot: "batch_number", video: "service_class",
    policy: "name", claim: "policy_number", shift: "resource_name", imaging: "body_region",
  };
  put("name", d[names[kind]] ?? d["provider_reference"] ?? source.title);
  put("body", d["subjective"] ?? d["goals"] ?? d["interpretation"]);
  switch (kind) {
    case "queue":
      if (d["recorded_priority"] !== "Not yet assessed")
        put("priority", d["recorded_priority"] === "Routine assessment" ? "Routine" : "Priority");
      break;
    case "imaging":
      put("method", d["modality"] === "Radiography" ? "X-ray" : d["modality"] === "Endoscopy" ? "Other" : d["modality"]);
      break;
    case "prevention":
      put("method", d["prevention_type"] === "Parasite prevention" ? "Deworming" : d["prevention_type"]);
      put("batch", d["product_batch"]);
      if (d["performed_at"]) put("period", localInput(String(d["performed_at"]), zone).slice(0,10));
      if (d["next_review_at"]) put("through", localInput(String(d["next_review_at"]), zone).slice(0,10));
      break;
    case "encounter":
      for (const key of ["objective","assessment","plan"]) put(key, d[key]);
      break;
    case "prescription":
      put("quantity", d["quantity_authorized"]);
      put("body", d["dose_basis"]);
      put("frequency", d["frequency"]);
      put("route", d["route"]);
      if (d["valid_until"]) put("through", localInput(String(d["valid_until"]), zone).slice(0,10));
      break;
    case "dispense":
      put("ref", d["prescription_id"] ?? d["source_event_id"]);
      put("lot", d["batch_id"]);
      put("quantity", d["quantity"]);
      break;
    case "movement":
      put("ref", d["batch_id"]);
      put("quantity", d["quantity"]);
      put("method", d["movement_type"] === "Transfer" ? "Transfer" : "Issue");
      put("destination", d["destination_location_id"]);
      break;
    case "lot":
    case "return":
      put("ref", d["source_event_id"]);
      put("quantity", d["quantity"]);
      put("through", d["expiry_date"]);
      if (kind === "lot") put("name", d["batch_id"]);
      break;
    case "payment":
    case "deposit":
    case "refund": {
      const methods: Record<string,string> = { "Bank transfer":"Transfer", "Card provider":"Card", "UPI provider":"UPI" };
      put("amount", d["amount"]);
      put("method", methods[String(d["method"])] ?? d["method"]);
      put("reason", d["reason"]);
      break;
    }
    case "claim":
      put("ref", d["invoice_id"]);
      put("amount", d["claimed_amount"]);
      break;
    case "result":
      put("ref", d["order_id"]);
      put("externalId", d["source_result_id"]);
      break;
    case "anaesthesia":
      put("ref", d["procedure_id"]);
      put("body", d["preassessment"]);
      break;
    case "message":
      put("body", d["message"]);
      put("method", d["channel"]);
      put("authority", d["consent_scope"]);
      break;
    case "herd": put("quantity", d["head_count"]); break;
    case "exchange": put("system", d["provider"]); break;
    case "offer": time("expires", d["offer_expires_at"]); break;
    case "shift": put("resource", d["resource_name"]); break;
    case "policy": put("effective", d["effective_from"]); break;
  }
  return fields;
}
