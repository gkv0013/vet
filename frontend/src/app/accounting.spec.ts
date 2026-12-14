import { describe, expect, it } from "vitest";
import { ledgerCsv, signedTotal, statementLines } from "./accounting";
describe("Accounting interchange", () => {
  it("totals signed amounts without floating point rounding", () => {
    expect(signedTotal(["999999999999.019", "-0.009", "0.99"])).toBe(
      "1000000000000.000",
    );
    expect(signedTotal(["-.025", "-1", "1"])).toBe("-0.025");
  });
  it("accepts a plain signed bank export with an optional header", () => {
    expect(
      statementLines("date,reference,amount\r\n2026-02-28, A1, -1.23"),
    ).toEqual([{ day: "2026-02-28", reference: "A1", amount: "-1.23" }]);
  });
  it("rejects malformed, zero, duplicate and oversized batches", () => {
    const line = "2026-04-01,B1,12";
    for (const data of [
      "",
      "2026-02-30,A1,2",
      line + "e2",
      line + ",3",
      line + "\n" + line.toLowerCase(),
      line.replace(",12", ",-0.00"),
      Array(201).fill(line).join("\n"),
    ])
      expect(() => statementLines(data)).toThrow();
  });
  it("escapes quoted text and formula prefixes and keeps exact decimals", () => {
    const text = ledgerCsv(
      [{ label: '="A"', note: " +formula", amount: "-2.50" }],
      "INR",
      "site",
    );
    expect(text).toContain('\'=""A""');
    expect(text).toContain("' +formula");
    expect(text).toContain(",-2.50,");
  });
});
