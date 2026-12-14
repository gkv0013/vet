import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { arabic } from "./arabic";
import { arabicTitle } from "./navigation-ar";
import type { ModuleDefinition } from "./models";

describe("Arabic interface", () => {
  it("covers every register, action, field, option and state in the shipped catalog", () => {
    const modules: ModuleDefinition[] = JSON.parse(
      readFileSync(new URL("../../../docs/module-catalog.json", import.meta.url), "utf8"),
    );
    expect(modules.length).toBeGreaterThanOrEqual(60);
    const keys = modules.flatMap(m => [
      m.name, m.description, m.group, m.primaryAction, ...m.states,
      ...m.fields.flatMap(field => [field.label, ...(field.options ?? [])]),
    ]);
    const missing = [...new Set(keys)].filter(k => !/[ء-ي]/.test(arabicTitle(k)));
    expect(missing).toEqual([]);
  });

  it("uses canonical English keys and keeps unknown identifiers intact", () => {
    for (const [key, value] of Object.entries(arabic)) {
      expect(arabicTitle(key)).toBe(value);
      expect(value).toMatch(/[ء-ي]/);
    }
    expect(arabicTitle("awaiting_review")).toBe("بانتظار المراجعة");
    expect(arabicTitle("  Active  ")).toBe("  نشط  ");
    for (const text of ["Milo 123 • منى", "__proto__", "constructor", "AED", "DX-100", ""]) {
      expect(arabicTitle(text)).toBe(text);
    }
  });

  it("retains counts and the original support reference", () => {
    expect(arabicTitle("3 min overdue")).toContain("3 دقيقة");
    expect(arabicTitle("Due in 12 min")).toContain("12 دقيقة");
    expect(arabicTitle("2 results awaiting clinical review")).toContain("2");
    expect(arabicTitle("Sign in to continue. Reference VV-10.")).toContain("VV-10");
  });
});
