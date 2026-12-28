import { Component, computed, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";

type Row = Record<string, string | number | null>;
type Page = { items: Row[]; more: boolean };
const tabs: Record<string, string> = {
  accounts: "Bank accounts|الحسابات المصرفية",
  postings: "Unmatched postings|القيود غير المطابقة",
  statements: "Statement lines|حركات الكشف",
  closings: "Closing history|سجل الإقفال",
  contracts: "Contract changes|تعديلات العقود",
  contributions: "Payroll rules|قواعد الرواتب",
  payouts: "Payroll settlements|تسويات الرواتب",
  transfers: "Branch transfers|تحويلات الفروع",
  payments: "Payment corrections|تصحيحات المدفوعات",
};
const operations: Record<string, string> = {
  accountClose: "Close account|إقفال الحساب",
  assign: "Assign posting to account|تعيين القيد للحساب",
  match: "Match posting|مطابقة القيد",
  realize: "Post FX difference and match|ترحيل فرق الصرف والمطابقة",
  amendContract: "Apply new terms|تطبيق الشروط الجديدة",
  contribution: "Save rule|حفظ القاعدة",
  payNet: "Record net payment|تسجيل دفع الصافي",
  payEmployer: "Record employer contribution|تسجيل مساهمة صاحب العمل",
  payDeductions: "Record deductions remittance|تسجيل تحويل الاستقطاعات",
  interbranch: "Record both entries|تسجيل القيدين",
  correctPayment: "Offset unsettled transfer|عكس تحويل غير منفذ",
};

@Component({
  selector: "vet-finance-v2",
  standalone: true,
  imports: [FormsModule],
  templateUrl: "./finance-v2.component.html",
  styles: [`
    :host { display:block; min-width:0 }
    section { padding:clamp(.5rem,2vw,1.5rem); max-width:100% }
    nav,.line { display:flex; flex-wrap:wrap; align-items:end; gap:.6rem; margin-block:1rem }
    label { display:grid; gap:.35rem; font-weight:600; flex:1; min-width:min(12rem,100%) }
    input,select { max-width:100%; min-width:0; padding:.68rem; border-radius:.6rem; border:1px solid #9dbab6; font:inherit }
    .grid { overflow:auto; max-height:26rem }
    table { border-collapse:collapse; width:100%; font-size:.93rem }
    td,th { padding:.65rem; text-align:start; border-block-end:1px solid #c7dbd5; overflow-wrap:anywhere; min-width:6rem }
    th { position:sticky; top:0; background:#ebf5f2; color:#173d34 }
    .button { height:auto; white-space:normal }
    .selected { background:#ddf6ee; color:#13392e }
    .panel { padding:1rem; margin-block:1rem }
    .muted { font-size:.92rem }
  `],
})
export class FinanceV2Component {
  private readonly api = inject(ApiService);
  private readonly prefs = inject(PreferencesService);
  readonly user = this.api.session()!.user;
  readonly admin = this.user.role === "admin";
  readonly allowed = this.admin || this.user.role === "billing";
  readonly tabs = Object.keys(tabs).slice(0, this.admin ? undefined : 4);
  readonly rows = signal<Row[]>([]);
  readonly branches = signal<Row[]>([]);
  readonly recipients = signal<Row[]>([]);
  readonly tab = signal("accounts");
  readonly selection = signal<Row | null>(null);
  readonly account = signal<Row | null>(null);
  readonly posting = signal<Row | null>(null);
  readonly busy = signal(false);
  readonly error = signal("");
  readonly message = signal("");
  readonly columns = computed(() => {
    const hidden = ["id", "assignment", "version", "revision", "previous", "destination", "rules"];
    return [...new Set(this.rows().flatMap(row => Object.keys(row)))].filter(k => !hidden.includes(k));
  });
  readonly action = computed(() => {
    const row = this.selection();
    switch (this.tab()) {
      case "accounts": return row && this.admin ? "accountClose" : "";
      case "postings": return row ? "assign" : "";
      case "statements":
        if (!row || !this.posting()) return "";
        if (Number(row["amount"]) === Number(this.posting()?.["amount"])) return "match";
        return this.admin && this.account()?.["currency"] !== this.account()?.["bankCurrency"] ? "realize" : "";
      case "contracts": return row ? "amendContract" : "";
      case "contributions": return "contribution";
      case "payouts": return row?.["status"] === "posted" ? "payout" : "";
      case "transfers": return "interbranch";
      case "payments": return row?.["status"] === "posted" && !row["matched"] ? "correctPayment" : "";
      default: return "";
    }
  });
  branch = this.user.deskBranch || this.api.session()!.tenant.id;
  q = "";
  day = "";
  offset = 0;
  more = false;
  values: Record<string,string|number|boolean> = {};
  payout = "payNet";

  constructor() {
    if (this.allowed) void this.init();
  }

  t(key: string) {
    const label = tabs[key] || operations[key] || key;
    const [en, ar] = label.split("|");
    return this.prefs.rtl() && ar ? ar : this.prefs.text(en);
  }
  title(key: string) {
    return this.t(key.replace(/([A-Z])/g," $1").replace(/^./, c => c.toUpperCase()));
  }
  format(value: unknown) {
    if (Array.isArray(value)) return value.map(v => v.code+" · "+v.employee+" / "+v.employer).join(", ");
    return value == null ? "—" : String(value);
  }

  private async options(action: string, branch: string) {
    const result: Row[] = [];
    let page: Page;
    do {
      page = await this.api.post<Page>("/clinic/query", { action, branch, offset: result.length });
      result.push(...page.items);
    } while (page.more && page.items.length);
    return result;
  }
  private async init() {
    this.busy.set(true);
    try {
      this.branches.set(await this.options("branches", this.branch));
      await this.load();
    } catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
  async destination(id: string) {
    this.values["destinationAccount"] = "";
    this.recipients.set([]);
    this.busy.set(true);
    try { this.recipients.set(await this.options("accountList", id)); }
    catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
  changeBranch() {
    this.day = "";
    this.account.set(null);
    this.posting.set(null);
    this.open("accounts");
  }
  open(key: string) {
    this.q = "";
    this.tab.set(key);
    this.message.set("");
    this.recipients.set([]);
    void this.load();
  }
  async load(offset = 0) {
    this.error.set("");
    this.busy.set(true);
    this.selection.set(null);
    this.values = {};
    this.rows.set([]);
    this.offset = offset;
    this.more = false;
    try {
      const page = await this.api.post<Page>("/expansion/finance/query", {
        branch:this.branch, action:this.tab(), account:this.account()?.["id"],
        q:this.q, offset, day:this.tab()==="accounts" ? this.day || undefined : undefined,
      });
      this.more = page.more;
      this.rows.set(page.items);
    } catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
  select(row: Row) {
    this.selection.set(row);
    this.error.set("");
    this.message.set("");
    this.values = {};
    if (this.tab() === "accounts") {
      this.account.set(row);
      this.posting.set(null);
      this.values["day"] = String(row["day"]);
    } else if (this.tab() === "postings") {
      this.posting.set(row);
    } else if (this.tab() === "contracts") {
      for (const f of ["hours","price","factor","withhold"]) this.values[f] = String(row[f]);
    }
  }
  private fail(e: unknown) {
    this.error.set(e instanceof Error ? e.message : this.t("Could not complete the operation|تعذر إكمال العملية"));
  }
  async submit() {
    if (this.busy() || !this.action()) return;
    this.busy.set(true);
    this.error.set("");
    const row = this.selection();
    const post = this.posting();
    try {
      const action = this.action() === "payout" ? this.payout : this.action();
      const result = await this.api.post<{id:string}>("/expansion/finance/command", {
        ...this.values, action, branch:this.branch, account:this.account()?.["id"],
        id:row?.["id"], revision:row?.["revision"], source:post?.["id"],
        assignment:post?.["assignment"], version:action==="correctPayment" ? row?.["version"] : post?.["version"],
        lineVersion:row?.["version"],
      });
      this.message.set(this.t("Saved|تم الحفظ")+" · "+result.id);
      this.posting.set(null);
      if (this.tab()==="accounts") this.account.set(null);
      this.recipients.set([]);
      await this.load();
    } catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
}
