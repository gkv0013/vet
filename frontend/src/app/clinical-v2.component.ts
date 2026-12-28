import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";

type RecordRow = { id: string; [key: string]: unknown };
type ListPage = { items: RecordRow[]; more: boolean };
type InputType = "text" | "date" | "number" | "memo" | "check" | "datetime-local" | "lookup" | "choice";
type Field = { key: string; label: string; type: InputType; optional?: boolean };
const views: Record<string, string> = {
  imaging: "PACS studies|دراسات التصوير", viewer: "PACS viewer|عارض الصور",
  decisions: "Consent review|مراجعة الموافقة", orders: "Prescriptions|الوصفات",
  patients: "Prescribe|وصفة جديدة", ward: "Inpatients|المرضى المنومون",
  tasks: "Care tasks|مهام الرعاية", observations: "Observations|الملاحظات",
};
const labels: Record<string, string> = {
  setViewer: "Set viewer|تعيين العارض", disableViewer: "Disable viewer|تعطيل العارض",
  linkStudy: "Link study|ربط الدراسة", unlinkStudy: "Unlink study|إلغاء ربط الدراسة",
  viewStudy: "Prepare viewer link|تجهيز رابط العارض",
  consent: "Verify authorization|التحقق من الموافقة", withdraw: "Withdraw authorization|سحب الموافقة",
  prescribe: "Create draft|إنشاء مسودة", authorise: "Authorize|اعتماد", stop: "Stop order|إيقاف الوصفة",
  substitute: "Stop and authorize replacement|إيقاف واعتماد البديل", dispense: "Dispense|صرف",
  cancelDraft: "Cancel draft|إلغاء المسودة", observe: "Record observations|تسجيل القياسات",
  assess: "Assess condition|تقييم الحالة", handover: "Send handover|تسليم المناوبة",
  accept: "Accept handover|قبول المناوبة", outcome: "Record outcome|تسجيل النتيجة", ...views,
};
const fields: Record<string, [string, InputType]> = {
  uid: ["Study Instance UID|معرف الدراسة", "text"], endpoint: ["Approved HTTPS viewer URL|رابط عارض الصور المعتمد", "text"],
  note: ["Review note or reason|ملاحظة المراجعة أو السبب", "memo"],
  checked: ["I reviewed the details and confirm this decision|راجعت التفاصيل وأؤكد القرار", "check"],
  product: ["Product|المنتج", "lookup"], quantity: ["Units|الوحدات", "number"],
  body: ["Veterinary instructions|تعليمات الطبيب البيطري", "memo"],
  route: ["Route|طريقة الإعطاء", "text"], frequency: ["Frequency|التكرار", "text"],
  through: ["Last dispensing date|آخر تاريخ للصرف", "date"], reference: ["Reference|المرجع", "text"],
  lot: ["Batch|الدفعة", "lookup"], recipient: ["Receiving clinician|المستلم", "lookup"],
  pulse: ["Pulse / min|النبض في الدقيقة", "number"], temperatureC: ["Temperature °C|الحرارة °م", "number"],
  respirations: ["Breaths / min|التنفس في الدقيقة", "number"], weightKg: ["Weight kg|الوزن كغ", "number"],
  condition: ["Condition|الحالة", "choice"], status: ["Outcome|النتيجة", "choice"],
  actual: ["Actual time on this device|الوقت الفعلي بحسب الجهاز", "datetime-local"],
};
const prescription = "product quantity body route frequency through";
const forms: Record<string, string> = {
  setViewer: "endpoint note checked", disableViewer: "note checked",
  linkStudy: "uid note checked", unlinkStudy: "note checked", viewStudy: "checked",
  consent: "note checked", withdraw: "note checked", prescribe: prescription,
  authorise: "checked", substitute: prescription + " note checked", stop: "note checked",
  cancelDraft: "checked", dispense: "lot quantity reference checked",
  observe: "weightKg? temperatureC? pulse? respirations? note?", assess: "condition note",
  handover: "recipient note", accept: "checked", outcome: "status actual note?",
};
const empty: ListPage = { items: [], more: false };

@Component({
  standalone: true,
  selector: "vet-clinical-v2",
  imports: [FormsModule],
  templateUrl: "./clinical-v2.component.html",
  styleUrl: "./clinical-v2.component.css",
})
export class ClinicalV2Component {
  private readonly api = inject(ApiService);
  readonly preferences = inject(PreferencesService);
  readonly session = this.api.session()!;
  readonly role = this.session.user.role;
  readonly tabs = this.role === "vet" ? ["decisions", "orders", "patients", "ward", "imaging"]
    : this.role === "nurse" ? ["ward"] : this.role === "inventory" ? ["orders"]
    : this.role === "admin" ? ["orders", "ward", "viewer"] : [];
  readonly viewerUrl = signal("");
  readonly branches = signal<RecordRow[]>([]);
  readonly page = signal<ListPage>(empty);
  readonly choices = signal<ListPage>(empty);
  readonly busy = signal(false);
  readonly message = signal("");
  readonly error = signal("");
  readonly options: Record<string, string[]> = {
    condition: ["stable","monitoring","priority_review"], status: ["completed","held","not_performed"],
  };
  readonly labels = labels;
  branch = this.session.user.deskBranch || this.session.tenant.id;
  view = this.tabs[0];
  filter = "";
  offset = 0;
  term = "";
  choiceOffset = 0;
  lookup = "";
  stay?: RecordRow;
  row?: RecordRow;
  action = "";
  inputs: Field[] = [];
  values: Record<string, string | number | boolean> = {};

  constructor() {
    if (this.tabs.length) void this.start();
  }

  text(pair: string) {
    const [en, ar] = pair.split("|");
    return this.preferences.rtl() && ar ? ar : en;
  }
  title(key: string) {
    const raw = key.replace(/([A-Z])/g, " $1").replaceAll("_", " ").replace(/^./, ch => ch.toUpperCase());
    return fields[key] ? this.text(fields[key][0]) : this.preferences.text(raw);
  }
  details(row: RecordRow) {
    return Object.entries(row)
      .filter(([key, value]) => !["id","mine","version","step","patientVersion","handoverVersion","name","attachment","viewer","enabled"].includes(key)
        && value != null && value !== "")
      .map(([key, value]) => ({ key, value: Array.isArray(value) ? value.join(", ") || "—" : String(value) }));
  }
  allowed(row: RecordRow): string[] {
    if (this.view === "viewer") return row["endpoint"] ? ["setViewer", "disableViewer"] : ["setViewer"];
    if (this.view === "imaging") {
      if (row["attachment"]) return row["enabled"] ? ["viewStudy", "unlinkStudy"] : ["unlinkStudy"];
      return row["endpoint"] ? ["linkStudy"] : [];
    }
    if (this.view === "patients") return ["prescribe"];
    if (this.view === "decisions") return row["state"] === "review" ? ["consent"]
      : row["state"] === "verified" ? ["withdraw"] : [];
    if (this.view === "ward") return ["observations", "tasks", ...(this.role === "admin" ? []
      : ["observe", "assess", "handover", ...(row["mine"] ? ["accept"] : [])])];
    if (this.view === "tasks" && this.role !== "admin" && row["state"] === "scheduled"
        && row["type"] !== "medication") return ["outcome"];
    if (this.view !== "orders" || this.role === "admin") return [];
    if (row["state"] === "draft" && row["mine"]) return ["authorise", "cancelDraft"];
    if (row["state"] !== "authorised" && row["state"] !== "partial") return [];
    return this.role === "inventory" ? ["dispense"] : ["dispense", "stop", ...(row["mine"] ? ["substitute"] : [])];
  }

  private async start() {
    this.busy.set(true);
    try {
      const page = await this.api.post<ListPage>("/clinic/query", { branch: this.branch, action: "branches" });
      this.branches.set(page.items);
      await this.refresh();
    } catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
  private fail(e: unknown) {
    this.error.set(e instanceof Error ? e.message : this.text("Request failed.|فشل الطلب."));
  }
  private query(action: string, q: string, offset: number, id?: string) {
    return this.api.post<ListPage>("/expansion/clinical/query", { branch: this.branch, action, q, offset, id });
  }
  async refresh(offset = 0) {
    this.close();
    this.offset = offset;
    this.error.set("");
    this.busy.set(true);
    this.page.set(empty);
    try { this.page.set(await this.query(this.view, this.filter, offset, this.stay?.id)); }
    catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
  open(view: string, stay?: RecordRow) {
    this.stay = stay;
    this.view = view;
    this.filter = "";
    this.message.set("");
    void this.refresh();
  }
  close() {
    this.viewerUrl.set("");
    this.values = {};
    this.action = "";
    this.row = undefined;
    this.lookup = "";
    this.inputs = [];
    this.choices.set(empty);
    this.term = "";
  }
  select(row: RecordRow, action: string) {
    if (action in views) { this.open(action, row); return; }
    this.close();
    this.row = row;
    if (action === "linkStudy" && row["suggestedUid"]) this.values["uid"] = String(row["suggestedUid"]);
    this.action = action;
    this.message.set("");
    this.error.set("");
    this.inputs = forms[action].split(" ").map(raw => {
      const key = raw.replace("?", "");
      const [label, type] = fields[key];
      return {key, label, type, optional: raw.endsWith("?")};
    });
    this.lookup = this.inputs.find(x => x.type === "lookup")?.key || "";
    if (this.lookup) void this.loadChoices();
  }
  async loadChoices(offset = 0) {
    this.choices.set(empty);
    this.choiceOffset = offset;
    this.error.set("");
    this.busy.set(true);
    delete this.values[this.lookup];
    try {
      const kind = this.lookup === "lot" ? "lots" : this.lookup === "product" ? "products" : "team";
      this.choices.set(await this.query(kind, this.term, offset, this.row?.id));
    } catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
  async save() {
    if (this.busy() || !this.row || this.viewerUrl()) return;
    const current = this.row;
    const target = this.stay || current;
    const body: Record<string, unknown> = {
      branch: this.branch, action: this.action, id: target.id, version: target["version"],
      step: current["step"], patientVersion: current["patientVersion"] ?? current["version"],
      handoverVersion: target["handoverVersion"],
      viewer: current["viewer"], attachment: current["attachment"],
    };
    if (this.stay) Object.assign(body,{task: current.id, taskVersion: current["version"]});
    this.error.set("");
    this.busy.set(true);
    try {
      for (const input of this.inputs) {
        const v = this.values[input.key];
        if (v === undefined || v === null || v === false || v === "") {
          if (!input.optional) throw Error(this.text(input.label));
          continue;
        }
        body[input.key] = input.key === "actual" ? new Date(String(v)).toISOString() : v;
      }
      const result = await this.api.post<{url?:string}>("/expansion/clinical/command",body);
      if (this.action === "viewStudy" && result.url) {
        this.viewerUrl.set(result.url);
        return;
      }
      if (this.stay || this.view === "patients") {
        this.view = this.stay ? "ward" : "orders";
        this.stay = undefined;
        this.filter = "";
        this.offset = 0;
      }
      this.message.set(this.text("Saved.|تم الحفظ."));
      await this.refresh(this.offset);
    } catch (e) { this.fail(e); }
    finally { this.busy.set(false); }
  }
}
