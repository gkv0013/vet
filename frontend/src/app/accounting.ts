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

export const reportCurrencies = ["INR","AED","SAR","GBP"];
export type Conversion = { currency: string; rate: string };

export function converted(amount: string, rate: string) {
  if (!/^\d{1,8}(\.\d{1,8})?$/.test(rate) || !/[1-9]/.test(rate))
    throw Error("Use a positive exchange rate with up to eight decimal places.");
  if (!/^-?\d+(\.\d+)?$/.test(amount)) throw Error("Expected a decimal amount.");
  const digits = (n: string) => (n.split(".")[1] || "").length;
  const divisor = 10n ** BigInt(digits(amount) + digits(rate));
  const raw = BigInt(amount.replace(/[-.]/g, "")) * BigInt(rate.replace(".", "")) * 100n;
  const rounded = (raw + divisor / 2n) / divisor;
  return (amount.startsWith("-") && rounded ? "-" : "") + rounded / 100n + "." + String(rounded % 100n).padStart(2,"0");
}

export function ledgerCsv(rows: object[], currency: string, branch: string, fx?: Conversion) {
  if (fx && (!reportCurrencies.includes(fx.currency) || fx.currency === currency))
    throw Error("Select a different reporting currency.");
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
    ["branch", "currency", ...fields, ...(fx ? ["report_currency", "manual_rate", "report_opening", "report_debit", "report_credit", "report_amount"] : [])].join(","),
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
        ...(fx ? [encode(fx.currency), encode(fx.rate,true),
          ...["opening","debit","credit","amount"].map(key => {
            const n = String(data[key] ?? "");
            return /^-?\d+(\.\d+)?$/.test(n) ? converted(n, fx.rate) : "";
          })] : []),
      ].join(",");
    }),
  ].join("\r\n");
}
