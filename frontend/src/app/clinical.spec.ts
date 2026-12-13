import { describe, expect, it } from "vitest";
import {
  attentionReasons,
  dateText,
  isOverdue,
  localInput,
  overdueTasks,
  pendingResults,
  preciseLocalInput,
  reviewResults,
  zonedIso,
} from "./clinical";
import type { Admission, CareTask } from "./models";

const task = (overrides: Partial<CareTask> = {}): CareTask => ({
  id: "task-1",
  admissionId: "stay-1",
  name: "Observation",
  kind: "observation",
  dueAt: "2026-12-13T06:00:00Z",
  status: "scheduled",
  actualAt: null,
  recordedAt: null,
  performedBy: null,
  note: null,
  version: 1,
  ...overrides,
});
const stay = (overrides: Partial<Admission> = {}): Admission => ({
  id: "stay-1",
  animalId: "animal-1",
  animalName: "Milo",
  species: "Dog",
  ownerName: "Demo Owner",
  ward: "General",
  bed: "A1",
  condition: "not_assessed",
  conditionAssessedAt: null,
  conditionAssessedBy: null,
  reason: "Observation",
  attending: "Dr Maya",
  nurse: "Nurse Asha",
  stage: "admitted",
  admittedAt: "2026-12-12T06:00:00Z",
  dischargedAt: null,
  version: 1,
  alerts: [],
  tasks: [],
  results: [],
  handover: null,
  discharge: {
    medicalApproved: false,
    instructionsReady: false,
    medicinesReady: false,
    followUpAssigned: false,
    ownerInformed: false,
  },
  ...overrides,
});

describe("Care timing is separate from clinical condition", () => {
  const now = Date.parse("2026-12-13T07:00:00Z");
  it("only flags scheduled overdue occurrences; preserves explicit exceptions and completed facts", () => {
    const tasks = [
      "scheduled",
      "completed",
      "held",
      "not_performed",
      "cancelled",
    ].map((status) => task({ status }));
    expect(tasks.filter((t) => isOverdue(t, now)).map((t) => t.status)).toEqual(
      ["scheduled"],
    );
  });
  it("does not call a future occurrence overdue and treats the due instant as due now", () => {
    expect(isOverdue(task({ dueAt: "2026-12-13T08:00:00Z" }), now)).toBe(false);
    expect(isOverdue(task({ dueAt: "2026-12-13T07:00:00Z" }), now)).toBe(false);
  });
  it("keeps a patient with no plan and no assigned team visible in the attention reasons", () => {
    expect(attentionReasons(stay({ attending: "", nurse: "" }), now)).toEqual(
      expect.arrayContaining([
        "Clinical assessment not recorded",
        "Attending not assigned",
        "Nursing responsibility not assigned",
        "Care plan has no scheduled tasks",
      ]),
    );
  });
  it("does not infer a clinical condition from care completion or overdue work", () => {
    const assessed = stay({ condition: "stable", tasks: [task()] });
    expect(attentionReasons(assessed, now)).toEqual([
      "1 overdue care occurrence",
    ]);
    expect(assessed.condition).toBe("stable");
    const unknown = stay({ tasks: [task({ status: "completed" })] });
    expect(attentionReasons(unknown, now)).toContain(
      "Clinical assessment not recorded",
    );
    expect(unknown.condition).toBe("not_assessed");
  });
  it("keeps each recurrence independently pending", () => {
    const p = stay({
      tasks: [
        task({ id: "one", status: "completed" }),
        task({ id: "two" }),
        task({ id: "three", dueAt: "2026-12-13T08:00:00Z" }),
      ],
    });
    expect(overdueTasks(p, now).map((t) => t.id)).toEqual(["two"]);
  });
  it("tracks clinician priority and unaccepted handover independently", () => {
    const p = stay({
      condition: "priority_review",
      tasks: [task({ status: "completed" })],
      handover: {
        fromStaff: "Dr Maya",
        toStaff: "Dr Omar",
        note: "Review pending",
        acceptedAt: null,
        acceptedBy: null,
        version: 1,
      },
    });
    expect(attentionReasons(p, now)).toEqual([
      "Clinician priority review",
      "Handover awaiting acceptance",
    ]);
  });
});

describe("Clinic-local scheduling converts to UTC", () => {
  it("preserves the instant of immediate care entry after a new admission", () => {
    const admittedAt = "2026-12-13T04:00:29.375Z";
    const performedAt = "2026-12-13T04:00:29.527Z";
    const entry = preciseLocalInput(performedAt, "Asia/Kolkata");
    expect(entry).toBe("2026-12-13T09:30:29.527");
    expect(zonedIso(entry, "Asia/Kolkata")).toBe(performedAt);
    expect(Date.parse(zonedIso(entry, "Asia/Kolkata"))).toBeGreaterThan(
      Date.parse(admittedAt),
    );
  });
  it("uses India half-hour offset without the computer time zone", () => {
    expect(zonedIso("2026-12-13T09:30", "Asia/Kolkata")).toBe(
      "2026-12-13T04:00:00Z",
    );
    expect(localInput("2026-12-13T04:00:00Z", "Asia/Kolkata")).toBe(
      "2026-12-13T09:30",
    );
  });
  it("supports Gulf zones independently from India", () => {
    expect(zonedIso("2026-12-13T09:30", "Asia/Dubai")).toBe(
      "2026-12-13T05:30:00Z",
    );
    expect(zonedIso("2026-12-13T09:30", "Asia/Riyadh")).toBe(
      "2026-12-13T06:30:00Z",
    );
  });
  it("rejects spring-forward local times that do not exist", () => {
    expect(() => zonedIso("2026-03-08T02:30", "America/New_York")).toThrow(
      "ambiguous or does not exist",
    );
  });
  it("rejects repeated fall-back times instead of silently picking an occurrence", () => {
    expect(() => zonedIso("2026-11-01T01:30", "America/New_York")).toThrow(
      "ambiguous or does not exist",
    );
  });
  it("formats missing and malformed timestamps honestly", () => {
    expect(dateText(null, "Asia/Dubai")).toBe("Not recorded");
    expect(dateText("not-a-time", "Asia/Dubai")).toBe("Unknown time");
  });
});

describe("Result states retain review responsibility", () => {
  it("distinguishes missing reports from reports waiting for a veterinarian", () => {
    const p = stay({
      results: [
        "ordered",
        "collected",
        "resulted",
        "reviewed",
        "communicated",
      ].map((status, i) => ({
        id: `result-${i}`,
        admissionId: "stay-1",
        name: "Manual test",
        status,
        summary: null,
        reviewedBy: null,
        reviewedAt: null,
        version: 1,
      })),
    });
    expect(pendingResults(p)).toBe(3);
    expect(reviewResults(p)).toBe(1);
  });
});
