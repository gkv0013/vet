import { Component, DestroyRef, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { RouterLink } from "@angular/router";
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
  ["closings", "Cash close", "إقفال الصندوق"],
  ["documents", "Country review", "المراجعة المحلية"],
  ["sources", "Send & export", "الإرسال والتصدير"],
  ["jobs", "Exchange log", "سجل التبادل"],
  ["access", "Staff access", "حسابات الموظفين"],
  ["security", "My security", "أمان حسابي"],
];
const commands: Record<string, [string, string]> = {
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
  private request?: AbortController;
  private readonly life = new AbortController();
  constructor() {
    inject(DestroyRef).onDestroy(() => {
      this.request?.abort();
      this.life.abort();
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
    void this.load();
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
  money(n?: string) {
    if (n == null) return "—";
    const currency = this.page()?.currency || this.session.tenant.currency;
    return new Intl.NumberFormat(this.lang() ? "ar" : "en", {
      style: "currency",
      currency,
      currencyDisplay: "code",
    }).format(Number(n));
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
        if (this.from) p.set("from", this.from);
        if (this.through) p.set("through", this.through);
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
      this.page.set(page);
    } catch (e) {
      if (!req.signal.aborted) this.error.set(message(e));
    } finally {
      if (!req.signal.aborted) this.loading.set(false);
    }
  }
  actions(row: Entry): string[] {
    switch (this.section()) {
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
    this.form = {};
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
    this.selected = {};
    this.action.set("");
    this.secret.set("");
    this.invite.set("");
    this.issue.set("");
  }
  async submit() {
    if (this.saving()) return;
    const action = this.action(),
      row = this.selected,
      staff = this.section() === "access",
      factor = this.section() === "security";
    const body: Record<string, unknown> = { action, ...this.form };
    if (row.id) {
      body["id"] = row.id;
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
    this.saving.set(true);
    try {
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
      if (action === "queue") this.pick("jobs", true);
      else await this.load(this.page()?.page || 0);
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
