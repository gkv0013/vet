import { expect, it } from "vitest";
import { checkReplacement, draftSlot, inspectDeviceDraft, lockDeviceDraft } from "./device-drafts";

const owner = {
  tenant: "clinic", user: "vet", branch: "east", visit: "visit", patient: "pet",
  visitVersion: 2, patientVersion: 3,
};
const pass = "fictional device passphrase";

it("refuses a device draft that could not be reopened", async () => {
  await expect(lockDeviceDraft(owner, {body: "x".repeat(10001)}, pass)).rejects.toThrow();
  await expect(lockDeviceDraft(owner, {body: " "}, pass)).rejects.toThrow();
});

it("keeps only encrypted consultation notes, with a scoped lookup and revision", async () => {
  const copy = await lockDeviceDraft(owner, {body: "Local note", phone: "private-number"}, pass);
  expect(Object.keys(copy).sort()).toEqual(["payload", "revision", "token"]);
  expect(await copy.payload.text()).not.toContain("Local note");
  expect(await draftSlot(owner)).toMatch(/^[a-f0-9]{64}$/);
  const fresh = await inspectDeviceDraft(owner, copy, pass);
  expect(fresh.stale).toBe(false);
  expect(fresh.review.notes).toEqual({body: "Local note", objective: "", assessment: "", plan: ""});
  const changed = {...owner, patientVersion: 4};
  expect(await draftSlot(owner)).toBe(await draftSlot(changed));
  expect((await inspectDeviceDraft(changed, copy, pass)).stale).toBe(true);
  expect((await inspectDeviceDraft({...owner, visitVersion: 4}, copy, pass)).stale).toBe(true);
  await expect(inspectDeviceDraft(changed, {...copy, revision: "2/4"}, pass)).rejects.toThrow();
});

it("isolates account, branch, patient and visit and handles conflicting copies", async () => {
  const copy = await lockDeviceDraft(owner, {plan: "Trial"}, pass);
  for (const key of ["tenant", "user", "branch", "visit", "patient"]) {
    const other = {...owner, [key]: "other"};
    expect(await draftSlot(other)).not.toBe(await draftSlot(owner));
    await expect(inspectDeviceDraft(other, copy, pass)).rejects.toThrow();
  }
  await expect(inspectDeviceDraft(owner, copy, "another passphrase")).rejects.toThrow();
  expect(() => checkReplacement(copy, null)).toThrow();
  expect(() => checkReplacement(copy, "older")).toThrow();
  expect(() => checkReplacement(undefined, copy.token)).toThrow();
  expect(() => checkReplacement(undefined, null)).not.toThrow();
  expect(() => checkReplacement(copy, copy.token)).not.toThrow();
}, 10000);
