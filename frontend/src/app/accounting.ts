export const financeViews = {
  accounts: "Financial statements",
  ledger: "General ledger",
  payables: "Supplier balances",
  bank: "Bank reconciliation",
  unmatched: "Unmatched postings",
  bankHistory: "Reconciliation history",
};

export const adjustmentAccounts = [
  "Bank",
  "Cash",
  "Bank fees",
  "Expenses",
  "Opening equity",
  "Interest income",
  "Other income",
];

// Exact arithmetic for the selection preview, including three-decimal currencies.
export function signedTotal(values: string[]): string {
  const total = values.reduce((sum, raw) => {
    const [units, fraction = ""] = raw.replace(/^-/, "").split(".");
    const value = BigInt(units) * 1000n + BigInt(fraction.padEnd(3, "0"));
    return sum + (raw.startsWith("-") ? -value : value);
  }, 0n);
  const n = total < 0n ? -total : total;
  return (
    (total < 0n ? "-" : "") +
    n / 1000n +
    "." +
    String(n % 1000n).padStart(3, "0")
  );
}

export function statementLines(input: string) {
  const rows = input.trim().split(/\r?\n/);
  if (rows[0].trim().toLowerCase() === "date,reference,amount") rows.shift();
  if (!rows.length || rows.length > 200)
    throw new Error("Enter 1 to 200 statement lines.");
  const seen = new Set<string>();
  return rows.map((line, index) => {
    const fields = line.split(",").map((value) => value.trim());
    const [day, reference, amount] = fields;
    const date = new Date(day);
    if (
      fields.length !== 3 ||
      !/^\d{4}-\d{2}-\d{2}$/.test(day) ||
      !Number.isFinite(date.valueOf()) ||
      date.toISOString().slice(0, 10) !== day ||
      !reference ||
      reference.length > 100 ||
      /["\u0000-\u001f]/.test(reference) ||
      !/^-?\d{1,12}(\.\d{1,3})?$/.test(amount) ||
      /^-?0+(\.0+)?$/.test(amount)
    )
      throw new Error(
        "Check date, reference and signed amount on row " + (index + 1) + ".",
      );
    const key = reference.toLowerCase();
    if (seen.has(key))
      throw new Error("Duplicate reference on row " + (index + 1) + ".");
    seen.add(key);
    return { day, reference, amount };
  });
}

export function ledgerCsv(rows: object[], currency: string, branch: string) {
  const fields = [
    "id",
    "at",
    "label",
    "kind",
    "source",
    "actor",
    "reference",
    "opening",
    "debit",
    "credit",
    "amount",
    "state",
    "note",
  ];
  const encode = (value: unknown, numeric = false) => {
    const text = String(value ?? "");
    if (numeric && /^-?\d+(\.\d+)?$/.test(text)) return text;
    // Untrusted references and notes must stay text in spreadsheet programs.
    const prefix = /^[\s]*[=+@-]|^[\t\r\n]/.test(text) ? "'" : "";
    return '"' + prefix + text.replace(/"/g, '""') + '"';
  };
  return [
    ["branch", "currency", ...fields].join(","),
    ...rows.map((row) => {
      const data = row as Record<string, unknown>;
      return [
        encode(branch),
        encode(currency),
        ...fields.map((key) =>
          encode(
            data[key],
            ["opening", "debit", "credit", "amount"].includes(key),
          ),
        ),
      ].join(",");
    }),
  ].join("\r\n");
}
