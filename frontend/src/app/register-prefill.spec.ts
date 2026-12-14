import { describe, expect, it } from "vitest";
import type { ModuleRecord } from "./models";
import { registerDefaults } from "./register-prefill";

function defaults(kind: string, data: Record<string, unknown>) {
  return registerDefaults({ title: "Example", data } as ModuleRecord, kind, "Asia/Kolkata");
}

describe("register transaction review", () => {
  it("keeps prescription, batch and quantity together", () => {
    expect(defaults("dispense", {
      prescription_id: "rx", batch_id: "lot", quantity: 2, patient_id: "patient",
    })).toMatchObject({ref: "rx", lot: "lot", quantity: "2", patient: "patient"});
  });

  it("does not infer billable lines or select a product by description", () => {
    expect(defaults("invoice", {charge_lines: "Some text"}).lines).toBeUndefined();
    expect(defaults("prescription", {medicine: "Some text"}).product).toBeUndefined();
  });

  it("uses the clinic date for prescription expiry", () => {
    expect(defaults("prescription", {valid_until: "2026-12-12T21:00:00Z"}).through).toBe("2026-12-13");
  });

  it("keeps receipt method and decimal amount and normalizes imaging modalities", () => {
    expect(defaults("payment", {amount: 12.5, method: "Bank transfer"}))
      .toMatchObject({amount: "12.5", method: "Transfer"});
    expect(defaults("imaging", {modality: "Radiography"}).method).toBe("X-ray");
  });
});
