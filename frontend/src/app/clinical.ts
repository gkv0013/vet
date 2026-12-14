import { Temporal } from "@js-temporal/polyfill";
import type { Admission, CareTask } from "./models";

export const label = (value: string | null | undefined): string =>
  (value ?? "").replace(/_/g, " ").replace(/\b\w/g, (c) => c.toUpperCase());
export const isOverdue = (task: CareTask, now: number): boolean =>
  task.status === "scheduled" && Date.parse(task.dueAt) < now;
export const overdueTasks = (admission: Admission, now: number): CareTask[] =>
  admission.tasks.filter((t) => isOverdue(t, now));
export const pendingResults = (admission: Admission): number =>
  admission.results.filter(
    (r) => !["reviewed", "communicated"].includes(r.status),
  ).length;
export const reviewResults = (admission: Admission): number =>
  admission.results.filter((r) => r.status === "resulted").length;
export function attentionReasons(admission: Admission, now: number): string[] {
  const reasons: string[] = [];
  if (admission.condition === "priority_review")
    reasons.push("Clinician priority review");
  if (admission.condition === "not_assessed")
    reasons.push("Clinical assessment not recorded");
  if (!admission.attending?.trim()) reasons.push("Attending not assigned");
  if (!admission.nurse?.trim())
    reasons.push("Nursing responsibility not assigned");
  const overdue = overdueTasks(admission, now).length;
  if (overdue)
    reasons.push(
      `${overdue} overdue care occurrence${overdue === 1 ? "" : "s"}`,
    );
  const results = reviewResults(admission);
  if (results)
    reasons.push(
      `${results} result${results === 1 ? "" : "s"} awaiting clinical review`,
    );
  if (!admission.tasks.length) reasons.push("Care plan has no scheduled tasks");
  if (admission.handover && !admission.handover.acceptedAt)
    reasons.push("Handover awaiting acceptance");
  return reasons;
}
export function localInput(iso: string, zone: string): string {
  return Temporal.Instant.from(iso)
    .toZonedDateTimeISO(zone)
    .toPlainDateTime()
    .toString({ smallestUnit: "minute" });
}
export function preciseLocalInput(iso: string, zone: string): string {
  return Temporal.Instant.from(iso)
    .toZonedDateTimeISO(zone)
    .toPlainDateTime()
    .toString({ smallestUnit: "millisecond" });
}
export function zonedIso(value: string, zone: string): string {
  if (!value) throw new Error("Enter a date and time.");
  try {
    return Temporal.PlainDateTime.from(value)
      .toZonedDateTime(zone, { disambiguation: "reject" })
      .toInstant()
      .toString();
  } catch {
    throw new Error(
      "That local time is ambiguous or does not exist in the clinic time zone. Choose another time.",
    );
  }
}
export function dateText(
  iso: string | null | undefined,
  zone: string,
  includeDate = false,
): string {
  if (!iso) return "Not recorded";
  const date = new Date(iso);
  if (!Number.isFinite(date.getTime())) return "Unknown time";
  return new Intl.DateTimeFormat(typeof document !== "undefined" && document.documentElement.lang === "ar" ? "ar-EG-u-ca-gregory-nu-latn" : "en", {
    timeZone: zone,
    ...(includeDate ? ({ day: "2-digit", month: "short" } as const) : {}),
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).format(date);
}
export function dueText(task: CareTask, now: number, zone: string): string {
  if (task.status !== "scheduled") return label(task.status);
  const minutes = Math.floor((Date.parse(task.dueAt) - now) / 60000);
  if (minutes < 0) return `${Math.abs(minutes)} min overdue`;
  if (minutes < 1) return "Due now";
  if (minutes < 60) return `Due in ${minutes} min`;
  return `Due ${dateText(task.dueAt, zone)}`;
}
