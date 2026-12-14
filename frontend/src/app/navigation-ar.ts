import { arabic } from "./arabic";

function lookup(key: string): string | undefined {
  const normalized = key.toLowerCase().replace(/[_\s]+/g, " ");
  return Object.hasOwn(arabic, normalized) ? arabic[normalized] : undefined;
}

/** Translate interface text only. Keep unknown labels and reference values intact. */
export function arabicTitle(label: string): string {
  const key = label.trim();
  if (!key) return label;
  const exact = lookup(key);
  if (exact) return label.replace(key, () => exact);

  // Legacy formatters compose these labels for both the UI and English exports.
  if (/^\d/.test(key)) {
    return key
      .replace(/^(\d+) min overdue$/, "متأخر بمقدار $1 دقيقة")
      .replace(/^(\d+) overdue care occurrences?$/, "مهام الرعاية المتأخرة: $1")
      .replace(/^(\d+) results? awaiting clinical review$/, "نتائج بانتظار المراجعة السريرية: $1")
      .replace(/^(\d+) yr (\d+) mo$/, "$1 سنة و$2 شهر")
      .replace(/^(\d+) mo$/, "$1 شهر");
  }
  const reference = key.match(/^(.+) Reference ([\w-]+)\.$/);
  if (reference) return (lookup(reference[1]) ?? reference[1]) + " المرجع \u2066" + reference[2] + "\u2069.";
  return label
    .replace(/^Due in (\d+) min$/, "يحين خلال $1 دقيقة")
    .replace(/^Due (\d.*)$/, "الموعد $1");
}
