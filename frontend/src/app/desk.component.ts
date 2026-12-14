import { Component, DestroyRef, inject, signal, computed } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { takeUntilDestroyed } from "@angular/core/rxjs-interop";
import {
  financeViews,
  ledgerCsv,
  signedTotal,
  statementLines,
  adjustmentAccounts,
} from "./accounting";
import { ActivatedRoute, Router, RouterLink } from "@angular/router";
import { ApiService } from "./api.service";
import { message } from "./practice";
import { ModalComponent } from "./shared/modal.component";
import { PagerComponent } from "./paging";
import { PreferencesService } from "./preferences.service";

interface Branch {
  id: string;
  name: string;
}
interface Profile {
  taxId: string;
  legalName: string;
  address: string;
  day: string;
  locale: string;
}
interface Entry extends Partial<Branch> {
  opening?: string;
  source?: string;
  locked?: boolean;
  paid?: string;
  label?: string;
  kind?: string;
  version?: number;
  state?: string;
  at?: string;
  amount?: string;
  owner?: string;
  insurer?: string;
  share?: string;
  total?: string;
  method?: string;
  provider?: string;
  debit?: string;
  credit?: string;
  actor?: string;
  note?: string;
  expected?: string;
  variance?: string;
  product?: string;
  quantity?: number;
  unit?: string;
  expiry?: string;
  effective?: string;
  through?: string;
  payer?: string;
  category?: string;
  base?: string;
  species?: string;
  invoice?: string;
  profile?: Profile;
  review?: string;
  reviewer?: string;
  route?: string;
  tax?: string;
  validUntil?: string;
  administration?: string;
  frequency?: string;
  licence?: string;
  lines?: {
    name: string;
    qty: string;
    total: string;
    price: string;
    tax: string;
    discount: string;
  }[];
  reference?: string;
  url?: string;
  reason?: string;
  attempts?: number;
  outcome?: string;
  providerStatus?: string;
  channel?: string;
  email?: string;
  role?: string;
  active?: boolean;
  mfa?: boolean;
  federated?: boolean;
  invited?: boolean;
  sessions?: number;
  branch?: string;
  canReinvite?: boolean;
}
interface Page {
  items: Entry[];
  page: number;
  more: boolean;
  revision: string;
  country?: string;
  currency?: string;
  zone?: string;
  today?: string;
  from?: string;
  through?: string;
  profile?: Profile;
  summary?: Record<string, string>;
}
interface Ops {
  poolIdle: number;
  poolSize: number;
  oldestPendingSeconds: number;
  pendingInternalEvents: number;
}
type Label = [string, string, string];
const sections: Label[] = [
  ["balances", "Receivables", "الذمم المدينة"],
  ["rates", "Tariffs", "التسعير"],
  ["earnings", "Commissions", "العمولات"],
  ["stock", "Stock value", "قيمة المخزون"],
  ["trial", "Trial balance", "ميزان المراجعة"],
  ["accounts", financeViews.accounts, "القوائم المالية"],
  ["ledger", financeViews.ledger, "دفتر الأستاذ"],
  ["payables", financeViews.payables, "أرصدة الموردين"],
  ["bank", financeViews.bank, "التسوية البنكية"],
  ["unmatched", financeViews.unmatched, "قيود غير مطابقة"],
  ["bankHistory", financeViews.bankHistory, "سجل التسوية"],
  ["closings", "Cash close", "إقفال الصندوق"],
  ["documents", "Country review", "المراجعة المحلية"],
  ["sources", "Send & export", "الإرسال والتصدير"],
  ["jobs", "Exchange log", "سجل التبادل"],
  ["access", "Staff access", "حسابات الموظفين"],
  ["security", "My security", "أمان حسابي"],
];
const commands: Record<string, [string, string]> = {
  adjust: ["Post adjustment", "تسجيل قيد"],
  offset: ["Clear reversal pair", "تسوية القيد وعكسه"],
  undoOffset: ["Reopen pair", "إعادة فتح التسوية"],
  reverse: ["Reverse posting", "عكس القيد"],
  paySupplier: ["Record payment", "تسجيل دفعة"],
  importBank: ["Import statement", "استيراد كشف"],
  match: ["Match postings", "مطابقة القيود"],
  unmatch: ["Undo match", "إلغاء المطابقة"],
  voidLine: ["Void line", "إلغاء السطر"],
  closeBank: ["Sign off period", "اعتماد الفترة"],
  collect: ["Post receipt", "تسجيل الدفعة"],
  allocate: ["Set insurer share", "تحديد حصة التأمين"],
  approve: ["Approve", "اعتماد"],
  settle: ["Settle", "تسوية"],
  cost: ["Set unit cost", "تكلفة الوحدة"],
  close: ["Close day", "إقفال اليوم"],
  profile: ["New tax profile", "ملف ضريبي جديد"],
  review: ["Record evidence", "تسجيل الإثبات"],
  invoiceXml: ["UBL review XML", "نسخة مراجعة UBL"],
  view: ["Preview", "عرض"],
  queue: ["Queue", "إضافة للطابور"],
  export: ["Export FHIR", "تصدير FHIR"],
  import: ["Import response", "استيراد الرد"],
  cancel: ["Cancel job", "إلغاء المهمة"],
  retry: ["Retry", "إعادة المحاولة"],
  invite: ["Add staff", "إضافة موظف"],
  reinvite: ["New invitation", "دعوة جديدة"],
  enable: ["Enable", "تفعيل"],
  disable: ["Disable", "تعطيل"],
  revoke: ["Sign out devices", "إنهاء الجلسات"],
  begin: ["Set up authenticator", "تفعيل المصادقة"],
  confirm: ["Verify code", "تأكيد الرمز"],
};
const routes: Record<string, string[]> = {
  IN: ["GST review", "IRN"],
  SA: ["Clearance", "Reporting"],
  AE: ["ASP", "VAT review"],
  GB: ["VAT review"],
};
@Component({
  selector: "vet-desk",
  imports: [FormsModule, RouterLink, ModalComponent, PagerComponent],
  templateUrl: "./desk.component.html",
  styleUrl: "./desk.component.css",
})
export class DeskComponent {
  readonly api = inject(ApiService);
  readonly session = this.api.session()!;
  readonly user = this.session.user;
  readonly role = this.user.role;
  readonly admin = this.role === "admin";
  readonly lang = signal(inject(PreferencesService).rtl());
  readonly tabs = sections.filter(([id]) => {
    switch (id) {
      case "security":
        return true;
      case "access":
        return this.admin;
      case "stock":
        return this.admin || this.role === "inventory";
      case "documents":
        return this.admin || ["billing", "vet"].includes(this.role);
      case "sources":
      case "jobs":
        return this.role !== "inventory";
      default:
        return this.admin || this.role === "billing";
    }
  });
  readonly totals: Label[] = [
    ["due", "Outstanding now", "المستحق الآن"],
    ["billed", "Invoiced", "الفواتير"],
    ["collected", "Receipts", "المقبوضات"],
    ["credits", "Credits", "الإشعارات الدائنة"],
    ["cash", "Cash movement", "حركة النقد"],
  ];
  readonly branches = signal<Branch[]>([this.session.tenant]);
  readonly page = signal<Page | null>(null);
  readonly ops = signal<Ops | null>(null);
  readonly section = signal(this.tabs[0][0]);
  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly error = signal("");
  readonly success = signal("");
  readonly action = signal("");
  readonly issue = signal("");
  readonly sso = signal(false);
  readonly enrolled = signal(!!this.user.mfa);
  readonly secret = signal("");
  readonly invite = signal("");
  selected: Entry = {};
  form: Record<string, string> = {};
  branch = this.user.deskBranch || this.session.tenant.id;
  from = "";
  through = "";
  q = "";
  readonly adjustmentAccounts = adjustmentAccounts;
  readonly router = inject(Router);
  private readonly route = inject(ActivatedRoute);
  readonly candidates = signal<Page | null>(null);
  readonly chosen = signal<Entry[]>([]);
  readonly finding = signal(false);
  readonly exporting = signal(false);
  private candidateRequest?: AbortController;
  matchQuery = "";
  readonly statement = signal("");
  readonly bankTotals: Label[] = [
    ["statement", "Statement balance", "رصيد الكشف"],
    ["book", "Book balance", "رصيد الدفتر"],
    ["difference", "Difference", "الفرق"],
  ];
  readonly profitTotals: Label[] = [
    ["profit", "Net income", "صافي الدخل"],
    ["income", "Income", "الدخل"],
    ["expenses", "Expenses", "المصروفات"],
    ["debit", "Total debits", "إجمالي المدين"],
    ["credit", "Total credits", "إجمالي الدائن"],
  ];
  readonly supplierTotals: Label[] = [
    ["payable", "Due to suppliers", "المستحق للموردين"],
    ["received", "Net receipts", "صافي الاستلام"],
    ["paid", "Paid", "المدفوع"],
    ["supplierCredit", "Supplier credit", "رصيد المورد"],
  ];
  accounting() {
    return Object.hasOwn(financeViews, this.section());
  }
  metrics() {
    if (!this.accounting()) return this.totals;
    if (this.section() === "payables") return this.supplierTotals;
    return ["accounts", "ledger"].includes(this.section())
      ? this.profitTotals
      : this.bankTotals;
  }
  navigate(id: string) {
    if (this.user.deskBranch || this.section() === id) this.pick(id);
    else void this.router.navigate(["/desk"], { queryParams: { view: id } });
  }
  async findCandidates(page = 0) {
    this.candidateRequest?.abort();
    const req = (this.candidateRequest = new AbortController());
    this.candidates.set(null);
    this.finding.set(true);
    this.issue.set("");
    const query = new URLSearchParams({
      section: "unmatched",
      branch: this.branch,
      q: this.matchQuery.trim(),
      page: String(page),
      size: "10",
    });
    try {
      const result = await this.api.get<Page>("/desk?" + query, req.signal);
      if (!req.signal.aborted) this.candidates.set(result);
    } catch (e) {
      if (!req.signal.aborted) this.issue.set(message(e));
    } finally {
      if (!req.signal.aborted) this.finding.set(false);
    }
  }
  isChosen(row: Entry) {
    return this.chosen().some((x) => x.id === row.id);
  }
  toggle(row: Entry) {
    this.chosen.update((rows) =>
      this.isChosen(row) ? rows.filter((x) => x.id !== row.id) : [...rows, row],
    );
  }
  difference() {
    const n = this.selected.amount || "0";
    return signedTotal([
      ...this.chosen().map((x) => x.amount!),
      n.startsWith("-") ? n.slice(1) : "-" + n,
    ]);
  }
  async readStatement(event: Event) {
    const input = event.target as HTMLInputElement;
    const request = ++this.fileRequest;
    const file = input.files?.[0];
    if (!file) return;
    this.issue.set("");
    this.statement.set("");
    try {
      if (file.size > 64000)
        throw new Error(
          this.t(
            "Choose a CSV under 64 KB.",
            "اختر ملفاً أصغر من 64 كيلوبايت.",
          ),
        );
      const data = await file.text();
      if (request !== this.fileRequest) return;
      statementLines(data);
      this.statement.set(data);
    } catch (e) {
      this.issue.set(message(e));
    }
    input.value = "";
  }
  async exportLedger() {
    const current = this.page();
    if (
      !current ||
      this.exporting() ||
      !["accounts", "ledger"].includes(this.section())
    )
      return;
    const section = this.section();
    const query = new URLSearchParams({
      branch: this.branch,
      section,
      from: current.from!,
      through: current.through!,
      q: this.appliedSearch,
      size: "100",
    });
    this.exporting.set(true);
    this.error.set("");
    try {
      const rows: Entry[] = [];
      for (let page = 0; ; page++) {
        if (page >= 100)
          throw new Error(
            this.t(
              "Narrow the range to 10,000 rows.",
              "حدد فترة أقل من ١٠٠٠٠ صف.",
            ),
          );
        query.set("page", String(page));
        const part = await this.api.get<Page>(
          "/desk?" + query,
          this.life.signal,
        );
        if (current !== this.page()) return;
        if (part.revision !== current.revision)
          throw new Error(
            this.t(
              "Data changed. Refresh before exporting.",
              "تغيرت البيانات. قم بالتحديث قبل التصدير.",
            ),
          );
        rows.push(...part.items);
        if (!part.more) break;
      }
      const link = document.createElement("a");
      link.href = URL.createObjectURL(
        new Blob(["\uFEFF", ledgerCsv(rows, current.currency!, this.branch)], {
          type: "text/csv;charset=utf-8",
        }),
      );
      link.download = section + "-" + current.through + ".csv";
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 5000);
    } catch (e) {
      if (!this.life.signal.aborted) this.error.set(message(e));
    } finally {
      this.exporting.set(false);
    }
  }
  private appliedSearch = "";
  private fileRequest = 0;

  private request?: AbortController;
  private readonly life = new AbortController();
  constructor() {
    inject(DestroyRef).onDestroy(() => {
      this.request?.abort();
      this.life.abort();
      this.candidateRequest?.abort();
    });
    if (this.admin)
      void this.api
        .get<{ sso: boolean }>("/auth/methods")
        .then((r) => this.sso.set(r.sso))
        .catch(() => {});
    if (!this.user.deskBranch)
      void this.api
        .get<Branch[]>("/branches", this.life.signal)
        .then((bs) =>
          this.branches.set([
            this.session.tenant,
            ...bs.filter((b) => b.id !== this.session.tenant.id),
          ]),
        )
        .catch((e) => this.error.set(message(e)));
    if (this.user.deskBranch) void this.load();
    else
      this.route.queryParamMap
        .pipe(takeUntilDestroyed())
        .subscribe((params) => {
          const view = params.get("view");
          if (this.action()) this.dismiss();
          this.pick(
            this.tabs.find(([id]) => id === view)?.[0] ?? this.tabs[0][0],
          );
        });
  }
  t(en: string, ar: string) {
    return this.lang() ? ar : en;
  }
  caption(action: string) {
    return this.t(...commands[action]);
  }
  tabName() {
    const [, en, ar] = this.tabs.find(([id]) => id === this.section())!;
    return this.t(en, ar);
  }
  branchName(id?: string) {
    return this.branches().find((b) => b.id === id)?.name || id;
  }
  private readonly formatters = computed(() => {
    const currency = this.page()?.currency || this.session.tenant.currency;
    const fmt = new Intl.NumberFormat(this.lang() ? "ar" : "en", {
      style: "currency",
      currency,
      currencyDisplay: "code",
    });
    const digits = fmt.resolvedOptions().maximumFractionDigits ?? 2;
    const display = new Intl.NumberFormat(this.lang() ? "ar" : "en", {
      minimumIntegerDigits: Math.max(1, digits),
      useGrouping: false,
    });
    return { fmt, digits, display };
  });
  money(n?: string) {
    if (n == null) return "—";
    const { fmt, digits, display } = this.formatters();
    const [whole, fraction = ""] = String(n).split(".");
    const units = whole === "-0" ? -0 : BigInt(whole);
    const decimals = fraction.padEnd(digits, "0").slice(0, digits);
    return fmt
      .formatToParts(units)
      .map((part) =>
        part.type === "fraction"
          ? display.format(Number(decimals))
          : part.value,
      )
      .join("");
  }
  date(value?: string) {
    return value
      ? new Intl.DateTimeFormat(this.lang() ? "ar" : "en-GB", {
          dateStyle: "medium",
          timeZone: this.page()?.zone,
        }).format(new Date(value))
      : "";
  }
  pick(id: string, resetDates = false) {
    this.section.set(id);
    this.q = "";
    this.success.set("");
    if (resetDates) this.from = this.through = "";
    void this.load();
  }
  async load(index = 0) {
    this.request?.abort();
    const req = (this.request = new AbortController());
    this.loading.set(true);
    this.page.set(null);
    this.error.set("");
    const id = this.section();
    try {
      if (id === "security") {
        if (this.admin)
          this.ops.set(await this.api.get<Ops>("/operations", req.signal));
        return;
      }
      const p = new URLSearchParams({
        page: String(index),
        size: "25",
        q: this.q.trim(),
      });
      if (id !== "access") {
        p.set("section", id);
        p.set("branch", this.branch);
        if (this.from && id !== "unmatched" && id !== "payables")
          p.set("from", this.from);
        if (this.through && id !== "payables") p.set("through", this.through);
      }
      const page = await this.api.get<Page>(
        (id === "access" ? "/access?" : "/desk?") + p,
        req.signal,
      );
      if (req.signal.aborted) return;
      if (page.from && page.through) {
        this.from = page.from;
        this.through = page.through;
      }
      if (!page.items.length && index > 0) {
        void this.load(index - 1);
        return;
      }
      this.appliedSearch = p.get("q") || "";
      this.page.set(page);
    } catch (e) {
      if (!req.signal.aborted) this.error.set(message(e));
    } finally {
      if (!req.signal.aborted) this.loading.set(false);
    }
  }
  actions(row: Entry): string[] {
    switch (this.section()) {
      case "bank":
        if (row.locked) return [];
        return row.state === "open"
          ? ["match", "voidLine"]
          : row.state === "matched"
            ? ["unmatch"]
            : [];
      case "payables":
        return row.state === "due" ? ["paySupplier"] : [];
      case "ledger":
        if (
          this.admin &&
          row.kind === "reversal" &&
          (row.debit === "Bank" || row.credit === "Bank")
        )
          return [row.state === "offset" ? "undoOffset" : "offset"];
        return this.admin &&
          row.state === "posted" &&
          ["adjustment", "supplier_payment"].includes(row.kind || "")
          ? ["reverse"]
          : [];
      case "balances":
        return ["collect", "allocate"];
      case "earnings":
        return row.state === "approved"
          ? ["settle"]
          : this.admin && row.state === "pending"
            ? ["approve"]
            : [];
      case "stock":
        return row.unit == null ? ["cost"] : [];
      case "documents":
        return row.review && row.kind === "invoice"
          ? ["view", "invoiceXml"]
          : row.review || !row.profile
            ? ["view"]
            : ["view", "review"];
      case "sources":
        return ["queue"];
      case "jobs":
        if (
          row.state === "ready" &&
          ["claim", "diagnostic"].includes(row.kind || "")
        )
          return ["export", "import", "cancel"];
        if (row.state === "failed")
          return (row.attempts ?? 0) < 5 ? ["retry", "cancel"] : ["cancel"];
        return row.state === "queued" ? ["cancel"] : [];
      case "access":
        return row.role === "admin"
          ? []
          : row.active
            ? ["revoke", "disable"]
            : row.canReinvite
              ? ["reinvite", ...(row.invited ? ["disable"] : [])]
              : ["enable"];
      default:
        return [];
    }
  }
  paths() {
    return this.selected.kind === "prescription"
      ? ["Prescriber"]
      : routes[this.page()?.country || ""] || [];
  }
  open(action: string, row: Entry = {}) {
    this.issue.set("");
    this.success.set("");
    this.selected = row;
    this.statement.set("");
    this.chosen.set([]);
    this.candidates.set(null);
    this.matchQuery = "";
    this.form = {};
    if (action === "adjust") this.form = { debit: "Bank fees", credit: "Bank" };
    if (action === "paySupplier") this.form = { amount: row.amount || "" };
    if (action === "closeBank") {
      const page = this.page()!;
      const previous = new Date(Date.parse(page.today!) - 86400000)
        .toISOString()
        .slice(0, 10);
      this.form = {
        day: page.through! < page.today! ? page.through! : previous,
      };
    }
    if (action === "match") void this.findCandidates();
    if (action === "collect")
      this.form = { method: "Cash", amount: row.owner || "" };
    if (action === "allocate") this.form = { amount: row.share || "" };
    if (action === "invite") this.form = { role: "reception" };
    if (action === "profile")
      this.form = {
        day: this.page()?.today || "",
        locale: this.lang() ? "ar" : "en",
      };
    if (action === "review") this.form = { route: this.paths()[0] };
    if (action === "import" && row.kind === "diagnostic")
      this.form = { priority: "Routine" };
    this.action.set(action);
  }
  dismiss() {
    if (this.saving()) return;
    this.form = {};
    this.candidateRequest?.abort();
    ++this.fileRequest;
    this.selected = {};
    this.action.set("");
    this.secret.set("");
    this.invite.set("");
    this.issue.set("");
  }
  async submit() {
    if (
      this.saving() ||
      (this.action() === "match" &&
        (!this.chosen().length || this.difference() !== "0.000"))
    )
      return;
    const action = this.action(),
      row = this.selected,
      staff = this.section() === "access",
      factor = this.section() === "security";
    const body: Record<string, unknown> = { action, ...this.form };
    if (row.id) {
      body["id"] = ["reverse", "offset", "undoOffset"].includes(action)
        ? row.source
        : row.id;
      body["version"] = row.version;
    }
    if (!factor && !staff) body["branch"] = this.branch;
    if (staff) {
      if (
        !body["branch"] ||
        !["inventory", "billing"].includes(this.form["role"])
      )
        delete body["branch"];
      if (!body["subject"]) delete body["subject"];
    }
    this.issue.set("");
    ++this.fileRequest;
    this.saving.set(true);
    try {
      if (this.accounting()) body["currency"] = this.page()?.currency;
      if (action === "importBank")
        body["lines"] = statementLines(this.statement());
      if (action === "match")
        body["sources"] = this.chosen().map((row) => row.id);
      if (action === "import")
        body["resource"] = JSON.parse(this.form["resource"]);
      const result = await this.api.post<{
        resource?: unknown;
        xml?: string;
        secret?: string;
        code?: string;
      }>(
        factor ? "/auth/factor" : staff ? "/access" : "/desk",
        body,
        undefined,
        this.life.signal,
      );
      if (this.life.signal.aborted) return;
      this.form = {};
      this.secret.set("");
      if (result.secret) {
        this.secret.set(result.secret);
        this.action.set("confirm");
        return;
      }
      if (action === "confirm") this.enrolled.set(true);
      if (result.resource) this.download(result.resource);
      if (result.xml) this.download(result.xml);
      this.action.set("");
      this.invite.set(result.code || "");
      this.success.set(
        this.t(
          "Saved. Refresh to see later changes.",
          "تم الحفظ. حدّث لعرض التغييرات.",
        ),
      );
      if (action === "queue") this.navigate("jobs");
      else if (action === "importBank") {
        const dates = (body["lines"] as ReturnType<typeof statementLines>)
          .map((line) => line.day)
          .sort();
        this.through = dates[dates.length - 1];
        this.from = dates[0];
        if (Date.parse(this.through) - Date.parse(this.from) > 365 * 86400000)
          this.from = "";
        this.q = "";
        this.statement.set("");
        await this.load();
      } else await this.load(this.page()?.page || 0);
    } catch (e) {
      this.issue.set(
        e instanceof SyntaxError
          ? this.t("Check the JSON syntax.", "تحقق من صيغة JSON.")
          : message(e),
      );
    } finally {
      this.saving.set(false);
    }
  }
  download(data: unknown) {
    const xml = typeof data === "string";
    const link = document.createElement("a");
    link.href = URL.createObjectURL(
      new Blob([xml ? data : JSON.stringify(data, null, 2)], {
        type: xml ? "application/xml" : "application/json",
      }),
    );
    link.download = "review-" + this.selected.id + (xml ? ".xml" : ".json");
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 5000);
  }
  print() {
    window.print();
  }
}
