import { describe, expect, it } from "vitest";
import { parseSheet } from "./clinic-csv";
import { actions, areas, fields } from "./clinic-catalog";

describe("Clinic imports and actions", () => {
  it("preserves bank reference punctuation and decimal precision", () => {
    const input = '\uFEFFday,reference,amount\r\n2026-12-12,"Bank, ""C""",-10.030\r\n';
    expect(parseSheet(input, true)).toEqual([
      { day: "2026-12-12", reference: 'Bank, "C"', amount: "-10.030" },
    ]);
  });

  it("requires every column and rejects oversize imports", () => {
    const header = "key,owner,phone,animal,species\n";
    const row = "ID,Sample,+123456,Milo,Dog\n";
    expect(parseSheet(header + row, false)[0].phone).toBe("+123456");
    expect(() => parseSheet(header + row, true)).toThrow();
    expect(() => parseSheet(header + row.repeat(101), false)).toThrow();
    expect(() => parseSheet(header + 'X,Y,,A,B', false)).toThrow();
    expect(() => parseSheet(header + 'X,"Y,Z,A,B', false)).toThrow();
  });

  it("resolves every field in each staff action", () => {
    for (const area of areas) {
      for (const key of area.actions) {
        expect(actions[key]).toBeDefined();
        for (const name of actions[key][1].split(" ")) {
          expect(fields[name.replace("?", "")]).toBeDefined();
        }
      }
    }
  });
});
