import { PreferencesService } from "./preferences.service";
import { TranslatePipe } from "./translate.pipe";
import { ImagePreviewComponent } from "./image-preview.component";
import { lotSymbol } from "./local-media";
import { sealDraft, readDraft, relatedNotes, reviewPassages } from "./visit-drafts";
import { deviceDraft, DeviceDraft, DraftOwner, draftRevision, inspectDeviceDraft, lockDeviceDraft } from "./device-drafts";
import { NgTemplateOutlet } from "@angular/common";
import { ApiError, ApiIssuesDirective } from "./api-contract";
import { PagedList, PagerComponent, completePages } from "./paging";
import { Component, computed, inject, signal, DestroyRef } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ActivatedRoute, RouterLink } from "@angular/router";
import { takeUntilDestroyed } from "@angular/core/rxjs-interop";
import { ApiService } from "./api.service";
import { Practice, message, isId, Pet } from "./practice";
import { ModuleRecord } from "./models";
import { registerDefaults } from "./register-prefill";
import { Transactions, transactionPath } from "./register-transactions.component";
import { combineLatest } from "rxjs";
import { dateText, localInput, zonedIso } from "./clinical";
import { LookupComponent } from "./lookup.component";
import { ModalComponent } from "./shared/modal.component";
import { IconComponent } from "./art.component";
import { ClinicNavigation } from "./clinic-menu";
import { decimals } from "./work-menu";

type Field = { key: string; label: string; type: string; required: boolean };
type Move = { label: string; to: string; from: string[]; roles: string[] };
type Form = {
  title: string;
  hint: string;
  write: string[];
  fields: Field[];
  moves: Move[];
};
type Line = {
  tariff: string;
  qty: number;
  name?: string;
  price?: number;
  discount?: number;
  tax?: number;
  total?: number;
  commission?: number;
};
type VisitContext = {
  id: string;
  version: number;
  patient: Pet;
  branch: string;
  clinician: string;
  service: string;
  starts: string;
  status: string;
};
const visitSteps: Record<string, string> = {
  queue: "Queue",
  encounter: "Consultation",
  lab: "Lab",
  imaging: "Imaging",
  result: "Results",
  prescription: "Prescription",
  dispense: "Dispensing",
  treatment: "Charges",
  invoice: "Invoices",
  payment: "Receipts",
};
const visitCreated = new Set([
  "encounter",
  "lab",
  "imaging",
  "prescription",
  "treatment",
  "invoice",
  "surgery",
  "prevention",
  "message",
  "share",
]);
type Entry = {
  sourceName?: string;
  visitId?: string | null;
  id: string;
  kind: string;
  label: string;
  state: string;
  version: number;
  branch: string;
  patient: string;
  patientName: string;
  provider: string;
  providerName: string;
  currency: string;
  ref: string;
  quantity: number | null;
  amount: string | null;
  created: string;
  starts: string;
  ends: string;
  detail: Record<string, unknown>;
};
type Slot = {
  branch: string;
  provider: string;
  starts: string;
  resource: string;
  minutes: string;
};
type Posting = {
  id: number;
  sourceId: string;
  created: string;
  branch: string;
  currency: string;
  debit: string;
  credit: string;
  amount: string;
};
type Store = {
  states?: string[];
  branches?: {id:string; name:string; currency:string}[];
  forms: Record<string, Form>;
  rows: Entry[];
  masters: { kind: string; name: string; id: string; amount: number | null }[];
  more: boolean;
  revision: string;
  slots: Slot[];
  stock: { branch: string; lot: string; available: number }[];
  journal: Posting[];
};
type Lot = { id: string; label: string; expiry: string; available: number };
type Supply = {
  items: Lot[];
  more: boolean;
  revision: string;
  order: {
    product: string;
    patient: string;
    instructions: string;
    remaining: number;
    alerts: string[];
    through?: string;
    route?: string;
    frequency?: string;
  };
};
const notes = {
  body: "Subjective · history",
  objective: "Objective · examination",
  assessment: "Assessment",
  plan: "Plan",
};
const reasons: Record<string, string> = {
  revise: "Reason for revision",
  addendum: "Signed addendum",
  recollect: "Reason for recollection",
  communicated: "Who was contacted, how and what follow-up was agreed?",
  stopped: "Reason for stopping",
};
type Item = { id: string; name: string };
const related: Record<string, string[]> = {
  shift: ["block", "slots", "queue"],
  slots: ["shift", "block", "offer"],
  block: ["shift", "slots"],
  queue: ["slots", "encounter"],
  offer: ["slots", "queue"],
  branch: ["policy", "rate"],
  policy: ["branch", "rate"],
  rate: ["invoice", "rule", "policy"],
  invoice: ["rate", "payment", "claim", "deposit"],
  payment: ["invoice", "deposit", "refund", "journal"],
  refund: ["payment", "journal"],
  deposit: ["payment", "invoice"],
  claim: ["invoice", "payment"],
  rule: ["earning", "rate"],
  earning: ["rule", "journal"],
  journal: ["report", "expense"],
  report: ["journal", "invoice", "payment"],
  expense: ["journal"],
  timecard: ["payroll", "shift"],
  payroll: ["timecard", "journal"],
  purchase: ["lot", "balance"],
  lot: ["purchase", "balance", "movement"],
  balance: ["lot", "movement", "dispense"],
  movement: ["balance", "lot"],
  dispense: ["prescription", "balance", "return"],
  return: ["dispense", "balance"],
  encounter: ["template", "prescription", "lab", "treatment"],
  prescription: ["encounter", "dispense"],
  template: ["encounter"],
  treatment: ["invoice", "encounter"],
  surgery: ["anaesthesia", "treatment"],
  anaesthesia: ["surgery"],
  lab: ["result", "imaging"],
  result: ["lab", "imaging"],
  imaging: ["result"],
  prevention: ["message", "planCare"],
  blood: ["transfusion"],
  transfusion: ["blood"],
  herd: ["campaign", "field"],
  campaign: ["herd"],
  equine: ["invoice"],
  plan: ["redeem"],
  redeem: ["plan"],
  share: ["message"],
  video: ["message", "slots"],
  message: ["share", "video"],
};
@Component({
  selector: "vet-work",
  standalone: true,
  imports: [TranslatePipe,
    PagerComponent,
    ApiIssuesDirective,
    NgTemplateOutlet,
    FormsModule,
    RouterLink,
    LookupComponent,
    ModalComponent,
    ImagePreviewComponent,
    IconComponent,
  ],
  templateUrl: "./work.component.html",
  styleUrl: "./work.component.css",
})
export class WorkComponent {
  private readonly language = inject(PreferencesService);
  readonly barcode = computed(() => {
    const row = this.selected();
    return row?.kind === "lot" ? lotSymbol(row.label) : null;
  });
  readonly api = inject(ApiService);
  readonly ws = inject(Practice);
  private route = inject(ActivatedRoute);
  readonly tenant = this.api.session()!.tenant;
  readonly zone = this.tenant.timeZone;
  readonly navigation = inject(ClinicNavigation);
  readonly role = this.api.session()!.user.role;
  readonly viewOnly = computed(
    () => !!this.navigation.selected().page?.readOnly,
  );
  readonly description = computed(() => {
    const f = this.form();
    if (!f) return "";
    if (!this.viewOnly() || !f.write.length) return f.hint;
    if (this.kind() === "shift")
      return "Review published hours and open slots. Reception or an administrator can publish or withdraw a shift.";
    if (this.kind() === "block")
      return "Review leave and closures. Reception or an administrator can update availability.";
    if (this.language.rtl()) {
      const roles = f.write.map(role => this.language.text(role)).join(" أو ");
      return "يمكنك مراجعة هذه السجلات. لإضافة سجل تواصل مع " + roles + ".";
    }
    return (
      "You can review these records. To add an entry, contact " +
      f.write
        .map((r) =>
          r === "admin"
            ? "an administrator"
            : r === "vet"
              ? "a veterinarian"
              : r + " staff",
        )
        .join(" or ") +
      "."
    );
  });
  readonly actionTitle = computed(
    () =>
      (
        ({
          invoice: "New quote",
          shift: "Publish shift",
          payment: "Record payment",
          queue: "Issue token",
          block: "Block time",
          offer: "Offer a slot",
          branch: "Add branch",
          policy: "Add policy",
          rate: "Add price rule",
          rule: "Add commission rule",
          deposit: "Record deposit",
          refund: "Record refund",
          plan: "Add plan",
          claim: "New claim",
          timecard: "Add attendance",
          payroll: "Calculate pay",
          purchase: "New order",
          lot: "Receive stock",
          movement: "Move stock",
          dispense: "Dispense item",
          return: "Record return",
          prescription: "New prescription",
          encounter: "New encounter",
          treatment: "Add charge",
          lab: "Order test",
          imaging: "Request study",
          surgery: "Plan surgery",
          message: "Prepare message",
          share: "Share summary",
          video: "Schedule visit",
          template: "New template",
          result: "Add result",
        }) as Record<string, string>
      )[this.kind()] ?? "Add record",
  );
  readonly today = localInput(new Date().toISOString(), this.zone).slice(0, 10);
  readonly kind = signal("");
  readonly store = signal<Store | null>(null);
  readonly form = computed(() => this.store()?.forms[this.kind()]);
  readonly hasLists = computed(() =>
    this.form()?.fields.some(
      (f) =>
        f.type.startsWith("#") ||
        f.type.startsWith("@") ||
        f.type === "lines" ||
        f.type === "branch",
    ),
  );
  readonly sites = computed(() => [
    {
      id: this.tenant.id,
      name: this.tenant.name,
      currency: this.tenant.currency,
    },
    ...(this.store()?.branches ?? this.all()
      .filter((x) => x.kind === "branch")
      .map((x) => ({ id: x.id, name: x.label, currency: x.currency }))),
  ]);
  readonly links = computed(() => {
    const tabs = new Set(
      this.navigation.selected().section?.pages.map((p) => p.id),
    );
    return (related[this.kind()] ?? []).filter(
      (k) => this.store()?.forms[k] && !tabs.has("op_" + k),
    );
  });
  readonly references = signal<Store | null>(null);
  readonly indexed = computed(() => !!this.store()?.states);
  readonly all = computed(() => this.references()?.rows ?? this.store()?.rows ?? []);
  readonly entries = computed(() => new Map(this.all().map((r) => [r.id, r])));
  readonly names = computed(
    () =>
      new Map(
        [
          ...this.all().map((r) => ({ id: r.id, name: r.label })),
          ...this.sites(),
          ...this.all().filter(r=>r.ref && r.sourceName).map(r=>({id:r.ref,name:r.sourceName!})),
          ...(this.references()?.masters ?? this.store()?.masters ?? []),
          ...this.ws.team(),
        ].map((x) => [x.id, x.name]),
      ),
  );
  readonly day = signal(this.today);
  readonly branch = signal("");
  readonly query = signal("");
  readonly status = signal("");
  readonly busy = signal(false);
  readonly saving = signal(false);
  readonly error = signal("");
  readonly success = signal("");
  readonly fieldError = signal<ApiError | null>(null);
  readonly editorError = signal("");
  readonly selected = signal<Entry | null>(null);
  readonly action = signal<Move | null>(null);
  readonly editing = signal(false);
  readonly code = signal("");
  readonly visit = signal<VisitContext | null>(null);
  readonly source = signal<ModuleRecord | null>(null);
  readonly sourceRequested = signal(false);
  readonly linked = signal(false);
  readonly sourceFields = computed(() => {
    const rec = this.source();
    if (!rec) return [];
    return this.ws.catalog().find(m => m.id === rec.moduleId)?.fields
      .filter(f => rec.data[f.key] != null)
      .map(f => ({key:f.key, label:f.label, value:String(rec.data[f.key])})) ?? [];
  });
  readonly visitSteps = computed(() => {
    if (!this.visit()) return [];
    const available = this.store()?.forms;
    const counts = new Map<string, number>();
    for (const row of this.all()) {
      if (this.inVisit(row))
        counts.set(row.kind, (counts.get(row.kind) ?? 0) + 1);
    }
    return Object.entries(visitSteps)
      .filter(([key]) => available?.[key])
      .map(([key, label]) => ({ key, label, count: counts.get(key) ?? 0 }));
  });
  visitId(row: Entry) {
    return (
      row.visitId ||
      (row.kind === "queue" ? String(row.detail["visit"] ?? "") : "")
    );
  }
  inVisit(row: Entry) {
    const visit = this.visit();
    return !visit || this.visitId(row) === visit.id;
  }
  readonly encounter = computed(() =>
    this.rows().find((r) => r.kind === "encounter" && r.state !== "cancelled"),
  );
  readonly canAdd = computed(() => {
    if (this.sourceRequested() && (!this.source() || this.linked())) return false;
    if (!this.form()?.write.includes(this.role)) return false;
    if (!this.visit()) return true;
    if (this.kind() === "queue") return false;
    if (this.kind() === "encounter")
      return !this.encounter() && this.visit()?.status === "arrived";
    return true;
  });
  private async loadVisit(id: string): Promise<VisitContext> {
    if (!isId(id)) throw Error("Invalid visit reference.");
    const record = await this.api.get<ModuleRecord>(
      "/modules/appointments/records/" + id,
    );
    const d = record?.data;
    if (
      record?.id !== id ||
      !isId(d?.["patient_id"]) ||
      !isId(d["branch_id"]) ||
      !["arrived", "completed"].includes(record.status)
    )
      throw Error("Choose an arrived or completed visit from Today.");
    const animal = await this.ws.search<Pet>(
      "",
      0,
      false,
      undefined,
      d["patient_id"],
    );
    const patient = animal.items.find((p) => p.id === d["patient_id"]);
    if (!patient)
      throw Error(
        "Patient unavailable. Return to Today and check the booking.",
      );
    return {
      id,
      version: record.version,
      patient,
      branch: d["branch_id"],
      clinician: String(d["clinician_id"] || ""),
      service: String(d["service"] || record.title),
      starts: String(d["starts_at"]),
      status: record.status,
    };
  }
  readonly rows = computed(() =>
    (this.store()?.rows ?? []).filter(
      (x) => x.kind === this.kind() && this.atSite(x) && this.inVisit(x),
    ),
  );
  readonly states = computed(() => this.store()?.states ?? [
    ...new Set(this.rows().map((r) => r.state)),
  ]);
  readonly list = computed(() => this.indexed() ? this.rows() :
    this.rows()
      .filter(
        (x) =>
          (!this.status() || x.state === this.status()) &&
          this.matches([
            x.label,
            x.patientName,
            x.providerName,
            x.state,
            this.name(x.branch),
            this.name(x.ref),
            JSON.stringify(x.detail),
          ]),
      )
      .sort((a, b) =>
        this.kind() === "queue"
          ? this.rank(a) - this.rank(b) || a.created.localeCompare(b.created)
          : this.kind() === "shift"
            ? a.starts.localeCompare(b.starts)
            : this.kind() === "result"
              ? this.resultRank(a) - this.resultRank(b)
              : 0,
      ),
  );
  readonly noteFields = Object.entries(notes);
  readonly reasons = reasons;
  readonly supply = signal<Supply | null>(null);
  readonly findingLots = signal(false);
  private lotRequest?: AbortController;
  reason = "";
  checked = false;
  amendment: Record<string, string> = {};
  readonly historyList = new PagedList<{
    version: number;
    event: string;
    reason?: string;
    note?: Record<string, string>;
    id: string;
    actor: string;
    at: string;
    state: string;
  }>();
  readonly history = this.historyList.rows;
  readonly page = signal(0);
  readonly size = 50;
  readonly resultCount = computed(() => {
    switch (this.kind()) {
      case "journal":
        return this.journal().length;
      case "balance":
        return this.stock().length;
      case "slots":
        return this.openings().length;
      case "report":
        return 0;
      default:
        return this.list().length;
    }
  });
  visible<T>(rows: T[]) {
    if (this.indexed()) return rows;
    return rows.slice(this.page() * this.size, (this.page() + 1) * this.size);
  }
  readonly openings = computed(() =>
    (this.store()?.slots ?? []).filter(
      (x) =>
        this.atSite(x) && this.matches([this.name(x.provider), x.resource]),
    ),
  );
  readonly stock = computed(() =>
    (this.store()?.stock ?? [])
      .filter((x) => this.atSite(x))
      .map((x) => ({ ...x, row: this.entries().get(x.lot)! }))
      .filter(
        (x) =>
          x.row &&
          this.matches([x.row.label, this.name(x.row.detail["product"])]),
      ),
  );
  readonly invoices = computed(() =>
    this.all().filter(
      (r) =>
        this.atSite(r) &&
        r.kind === "invoice" &&
        ["issued", "partial"].includes(r.state),
    ),
  );
  readonly journal = computed(() =>
    (this.store()?.journal ?? []).filter(
      (j) =>
        this.atSite(j) &&
        (!this.day() ||
          localInput(j.created, this.zone).slice(0, 10) === this.day()) &&
        this.matches([j.debit, j.credit, this.name(j.sourceId)]),
    ),
  );
  readonly report = computed(() => {
    const groups = new Map<
      string,
      {
        currency: string;
        billed: number;
        received: number;
        due: number;
        refund: number;
      }
    >();
    const group = (c: string) => {
      if (!groups.has(c))
        groups.set(c, {
          currency: c,
          billed: 0,
          received: 0,
          due: 0,
          refund: 0,
        });
      return groups.get(c)!;
    };
    for (const x of this.journal()) {
      const g = group(x.currency);
      if (x.debit === "Receivables") g.billed += Number(x.amount);
      if (x.credit === "Receivables") g.received += Number(x.amount);
      if (
        x.credit === "Cash" &&
        ["Service revenue", "Tax payable"].includes(x.debit)
      )
        g.refund += Number(x.amount);
    }
    for (const r of this.invoices()) group(r.currency).due += this.remaining(r);
    return Array.from(groups.values());
  });
  draft: Record<string, string> = {};
  readonly fileBusy = signal(false);
  readonly draftStatus = signal("");
  readonly draftReview = signal<Awaited<ReturnType<typeof readDraft>> | null>(null);
  readonly connected = signal(navigator.onLine !== false);
  readonly deviceCopy = signal<DeviceDraft | null>(null);
  readonly devicePreview = signal<Awaited<ReturnType<typeof inspectDeviceDraft>> | null>(null);
  readonly deviceStatus = signal("");
  readonly deviceAvailable = signal(false);
  private readonly author = this.api.session()!.user.id;
  private deviceRead = 0;
  private destroyed = false;

  localText(english: string, arabic: string) {
    return this.language.rtl() ? arabic : english;
  }

  private deviceOwner(visit: VisitContext): DraftOwner {
    const session = this.api.session();
    if (this.destroyed || session?.tenant.id !== this.tenant.id || session.user.id !== this.author ||
        this.visit() !== visit || this.kind() !== "encounter" || !this.form()?.write.includes(this.role)) {
      throw Error("Reopen the consultation under the original account.");
    }
    return {
      tenant: this.tenant.id, user: this.author, branch: visit.branch, visit: visit.id,
      patient: visit.patient.id, visitVersion: visit.version, patientVersion: visit.patient.version,
    };
  }

  private async readDeviceCopy(visit: VisitContext | null) {
    const request = ++this.deviceRead;
    this.deviceCopy.set(null);
    this.devicePreview.set(null);
    this.deviceStatus.set("");
    this.deviceAvailable.set(false);
    if (!visit || this.kind() !== "encounter" || !this.form()?.write.includes(this.role)) return;
    try {
      const copy = await deviceDraft(this.deviceOwner(visit));
      if (request !== this.deviceRead || visit !== this.visit()) return;
      this.deviceCopy.set(copy);
      this.deviceAvailable.set(true);
    } catch {
      if (request === this.deviceRead) this.deviceStatus.set(this.localText(
        "Device storage unavailable. Use an encrypted file.", "تعذر الوصول إلى التخزين المحلي. استخدم ملفًا مشفرًا."));
    }
  }

  async deviceAction(action: "save" | "read" | "delete", password: HTMLInputElement) {
    const visit = this.visit();
    if (!visit || this.fileBusy() || this.saving() || !this.deviceAvailable()) return;
    this.fileBusy.set(true);
    this.deviceStatus.set("");
    this.devicePreview.set(null);
    this.draftReview.set(null);
    const editor = this.draft;
    const copy = this.deviceCopy();
    const active = this.editing();
    const pass = password.value;
    password.value = "";
    try {
      const owner = this.deviceOwner(visit);
      const preview = copy && await inspectDeviceDraft(owner, copy, pass);
      if (action === "read") {
        this.deviceOwner(visit);
        if (this.editing() === active && this.draft === editor) this.devicePreview.set(preview);
        return;
      }
      let next: DeviceDraft | null = null;
      if (action === "save") {
        if (!active || preview?.stale) throw Error("Review the saved draft and resolve version changes first.");
        this.draftContext();
        next = await lockDeviceDraft(owner, editor, pass);
      } else if (!preview) return;
      this.deviceOwner(visit);
      if (this.editing() !== active || this.draft !== editor) return;
      await deviceDraft(owner, { expected: copy?.token ?? null, next });
      if (this.visit() === visit) {
        this.deviceCopy.set(next);
        this.deviceStatus.set(next
          ? this.localText("Encrypted on this device. Server save pending.", "تم التشفير على الجهاز. بانتظار الحفظ على الخادم.")
          : this.localText("Device copy removed.", "حُذفت النسخة المحلية."));
      }
    } catch (error) {
      if (this.visit() === visit) this.deviceStatus.set(message(error));
    } finally { this.fileBusy.set(false); }
  }

  useDeviceDraft() {
    const preview = this.devicePreview();
    if (!preview || preview.stale || !this.editing() || this.draftText().trim()) return;
    this.draftReview.set(preview.review);
    this.devicePreview.set(null);
    this.acceptDraft();
  }

  private readonly updateConnectivity = () => this.connected.set(navigator.onLine !== false);
  readonly matchesInNotes = relatedNotes;
  noteSearch = "";
  private extractAbort?: AbortController;
  readonly extracting = signal(false);
  readonly extracts = signal<{source:string, hits:Awaited<ReturnType<typeof reviewPassages>>} | null>(null);
  async extractNotes() {
    this.extractAbort?.abort();
    const controller = this.extractAbort = new AbortController();
    const source = this.draftText();
    this.extracting.set(true);
    this.draftStatus.set("");
    this.extracts.set(null);
    const timer = setTimeout(()=>controller.abort(),20000);
    try {
      const hits = await reviewPassages(source, controller.signal);
      if (controller === this.extractAbort && source === this.draftText())
        this.extracts.set({source,hits});
    } catch {
      if (controller === this.extractAbort)
        this.draftStatus.set("Local review unavailable or input too long. Use passage search on this device.");
    } finally {
      clearTimeout(timer);
      if (controller === this.extractAbort) this.extracting.set(false);
    }
  }
  draftText() {
    return this.noteFields.map(([key]) => this.draft[key] || "").join("\n");
  }
  private draftContext() {
    const visit = this.visit();
    if(!visit || this.kind()!=="encounter" || this.draft["patient"]!==visit.patient.id)
      throw Error("Open the consultation for this visit.");
    return [this.tenant.id,this.api.session()!.user.id,visit.patient.id,visit.id].join("/");
  }
  async draftFile(password:HTMLInputElement,file?:File) {
    if(this.fileBusy()) return;
    this.fileBusy.set(true);
    this.draftStatus.set("");
    this.draftReview.set(null);
    this.devicePreview.set(null);
    const editor = this.draft;
    try {
      const context=this.draftContext();
      if(file) {
        const review=await readDraft(context,file,password.value);
        if(this.editing() && this.draft===editor && this.draftContext()===context)
          this.draftReview.set(review);
      } else {
        const blob=await sealDraft(context,this.draft,password.value);
        if(!this.editing() || this.draft!==editor) return;
        const a=document.createElement("a");
        a.href=URL.createObjectURL(blob);
        a.download="consultation.vetdraft";
        a.click();
        setTimeout(()=>URL.revokeObjectURL(a.href),10000);
        this.draftStatus.set("Encrypted draft exported. This does not save the consultation.");
      }
    } catch(e) {
      if(this.draft===editor) this.draftStatus.set(message(e));
    } finally { this.fileBusy.set(false); password.value=""; }
  }
  acceptDraft() {
    const review=this.draftReview();
    if(!review || this.draftText().trim()) return;
    this.draft={...this.draft,...review.notes};
    this.draftReview.set(null);
    this.draftStatus.set("Review each field before saving. The server checks for an existing consultation.");
  }
  lines: Line[] = [];
  private request = 0;
  private filterTimer?: ReturnType<typeof setTimeout>;
  filter() {
    clearTimeout(this.filterTimer);
    if (!this.indexed()) { this.page.set(0); return; }
    this.controller?.abort();
    ++this.request;
    this.busy.set(true);
    this.filterTimer = setTimeout(() => void this.load(), 240);
  }
  private indexPage(page: number, signal: AbortSignal) {
    const params = new URLSearchParams({index:"true",section:this.kind(),page:String(page),q:this.query().trim(),status:this.status()});
    if(this.branch()) params.set("site", this.branch());
    return this.api.get<Store>("/work?"+params,signal);
  }
  async refreshOptions() {
    this.references.set(null);
    if (this.indexed()) await this.loadOptions();
    else await this.load();
  }
  private async loadOptions() {
    if (!this.indexed() || this.references() || !this.hasLists()) return true;
    if (this.busy() || !this.controller) return false;
    const req=this.controller;
    this.busy.set(true);
    try {
      const refs = await this.workspace(req.signal);
      if(req.signal.aborted) return false;
      this.references.set(refs);
      return true;
    } catch(e) {
      if(!req.signal.aborted) this.error.set(message(e));
      return false;
    } finally { if(!req.signal.aborted) this.busy.set(false); }
  }
  private controller?: AbortController;
  constructor() {
    window.addEventListener("online", this.updateConnectivity);
    window.addEventListener("offline", this.updateConnectivity);
    inject(DestroyRef).onDestroy(() => {
      this.destroyed = true;
      window.removeEventListener("online", this.updateConnectivity);
      window.removeEventListener("offline", this.updateConnectivity);
      clearTimeout(this.filterTimer);
      this.lotRequest?.abort();
      this.extractAbort?.abort();
      this.request++;
      this.controller?.abort();
    });
    combineLatest([this.route.paramMap, this.route.queryParamMap])
      .pipe(takeUntilDestroyed())
      .subscribe(([p, params]) => {
        this.visit.set(null);
        void this.readDeviceCopy(null);
          this.source.set(null);
          this.sourceRequested.set(params.has("source") || params.has("fromModule"));
          this.linked.set(false);
        this.kind.set(p.get("kind") ?? "");
        this.branch.set("");
        this.store.set(null);
        this.day.set(
          this.kind() === "slots"
            ? this.route.snapshot.queryParamMap.get("day") || this.today
            : "",
        );
        this.query.set("");
        this.status.set("");
        this.success.set("");
        this.code.set("");
        this.close();
          if (this.sourceRequested()) void this.openSource();
          else void this.load(params.get("record"));
      });
  }
  async openSource() {
    const params = this.route.snapshot.queryParamMap;
    const id = params.get("source"), module = params.get("fromModule");
    const kind = this.kind();
    if (!isId(id) || !module || !/^[a-z_]+$/.test(module) || params.has("visit")) {
      this.error.set("Refresh the register before continuing.");
      return;
    }
    const loading = this.load();
    const req = this.controller;
    await loading;
    if (!req || req.signal.aborted || this.error()) return;
    try {
      const record = await this.api.get<ModuleRecord>(`/modules/${module}/records/${id}`, req.signal);
      const tx = await this.api.get<Transactions>(transactionPath(record), req.signal);
      if (req.signal.aborted) return;
      if (tx.work) {
        this.linked.set(true);
        this.source.set(record);
        if (tx.work.kind === kind) await this.load(tx.work.id);
        return;
      }
      if (tx.version !== record.version || tx.version !== Number(params.get("sourceVersion")) ||
          tx.step !== 0 || !tx.actions.some(a => a.work && a.action === kind))
        throw new Error("Refresh the register before continuing.");
      this.source.set(record);
      if (this.canAdd()) await this.open();
    } catch (e) {
      if (!req.signal.aborted) this.error.set(message(e));
    }
  }
  private async workspace(signal: AbortSignal) {
    const query = new URLSearchParams({ section: this.kind() });
    if (this.kind() === "slots") query.set("day", this.day());
    // Lookups and financial totals need a single consistent revision.
    const { first, items } = await completePages(
      (page) => this.api.get<Store>("/work?" + query + "&page=" + page, signal),
      (part) => [part],
      signal,
    );
    for (const next of items.slice(1)) {
      first.rows.push(...next.rows);
      first.stock.push(...next.stock);
      first.journal.push(...next.journal);
      first.masters.push(...next.masters);
    }
    return first;
  }
  async load(recordId: string | null = null, index = 0) {
    clearTimeout(this.filterTimer);
    this.references.set(null);
    this.controller?.abort();
    const controller = (this.controller = new AbortController());
    const id = ++this.request;
    this.busy.set(true);
    this.error.set("");
    try {
      const visitId = this.route.snapshot.queryParamMap.get("visit");
      const [store, visit] = await Promise.all([
        !recordId && !visitId && !["report","balance","slots","journal"].includes(this.kind())
          ? this.indexPage(index, controller.signal) : this.workspace(controller.signal),
        visitId ? this.loadVisit(visitId) : Promise.resolve(null),
      ]);
      if (id === this.request) {
        this.page.set(index);
        this.visit.set(visit);
        this.store.set(store);
        void this.readDeviceCopy(visit);
        if (recordId) {
          const row = this.rows().find((r) => r.id === recordId);
          if (row) this.review(row);
          else
            this.error.set(
              "This record is not available for this visit or role.",
            );
        }
        if (!this.states().includes(this.status())) this.status.set("");
        if (!store.forms[this.kind()])
          this.error.set("This page is unavailable for your role.");
      }
    } catch (err) {
      if (id === this.request) this.error.set(message(err));
    } finally {
      if (id === this.request) this.busy.set(false);
    }
  }
  atSite(x: { branch: string }) {
    return !this.branch() || this.branch() === x.branch;
  }
  resultRank(x: Entry) {
    if (!["review", "signed"].includes(x.state)) return 3;
    return x.detail["flag"] === "Critical"
      ? 0
      : x.detail["flag"] === "Urgent"
        ? 1
        : 2;
  }
  rank(x: Entry) {
    return x.state === "waiting"
      ? x.detail["priority"] === "Priority"
        ? 0
        : 1
      : x.state === "called"
        ? 2
        : 3;
  }
  matches(items: unknown[]) {
    return items
      .join(" ")
      .toLowerCase()
      .includes(this.query().trim().toLowerCase());
  }
  remaining(r: Entry) {
    return Number(r.amount) - Number(r.detail["paid"] ?? 0);
  }
  money(n: unknown, c: string) {
    return c + " " + Number(n ?? 0).toFixed(decimals(c));
  }
  name(id: unknown) {
    return id == null ? "" : (this.names().get(String(id)) ?? String(id));
  }
  stamp(v: string) {
    return dateText(v, this.zone, true);
  }
  moves(r: Entry): Move[] {
    const staff = ["nurse", "vet"];
    const extra: Record<string, Move[]> = {
      encounter: [
        { to: "revise", from: ["draft"], roles: staff, label: "Revise draft" },
        {
          to: "addendum",
          from: ["signed"],
          roles: ["vet"],
          label: "Add signed addendum",
        },
      ],
      lab: [
        {
          to: "recollect",
          from: ["collected", "processing"],
          roles: staff,
          label: "Request recollection",
        },
      ],
      result: [
        {
          to: "communicated",
          from: ["signed"],
          roles: staff,
          label: "Record communication",
        },
      ],
      prescription: [
        {
          to: "stopped",
          from: ["authorised", "partial"],
          roles: ["vet"],
          label: "Stop prescription",
        },
      ],
    };
    return [
      ...(this.store()?.forms[r.kind]?.moves ?? []),
      ...(extra[r.kind] ?? []),
    ].filter((m) => m.from.includes(r.state) && m.roles.includes(this.role));
  }
  alerts(r: Entry) {
    return (r.detail["patientAlerts"] ?? []) as string[];
  }
  private async loadSupply(id: string) {
    this.lotRequest?.abort();
    const req = (this.lotRequest = new AbortController());
    this.supply.set(null);
    this.editorError.set("");
    this.checked = false;
    delete this.draft["lot"];
    this.findingLots.set(!!id);
    if (!id) return;
    try {
      const { first, items } = await completePages(
        (page) =>
          this.api.get<Supply>(
            "/work/" + id + "/supply?page=" + page,
            req.signal,
          ),
        (part) => part.items,
        req.signal,
      );
      if (!req.signal.aborted) this.supply.set({ ...first, items });
    } catch (err) {
      if (!req.signal.aborted) this.editorError.set(message(err));
    } finally {
      if (!req.signal.aborted) this.findingLots.set(false);
    }
  }
  booking(x: Slot) {
    const v = localInput(x.starts, this.zone);
    return {
      module: "appointments",
      create: 1,
      clinician: x.provider,
      branch: x.branch,
      day: v.slice(0, 10),
      time: v.slice(11),
      minutes: x.minutes,
      resource: x.resource || "",
    };
  }
  detail(r: Entry) {
    const fields = this.store()?.forms[r.kind]?.fields ?? [];
    return Object.entries(r.detail)
      .filter(
        ([key, v]) =>
          v !== null &&
          !["lines", "branch", "provider", "patient", "start", "end"].includes(
            key,
          ),
      )
      .map(([key, v]) => {
        const field = fields.find((f) => f.key === key);
        return {
          key: field?.label ?? key.replace(/([A-Z])/g, " $1"),
          value: field?.type === "time"
            ? this.stamp(String(v))
            : field?.type.includes("/") && !/^[#@]/.test(field.type)
              ? this.language.text(String(v))
              : this.name(v),
        };
      });
  }
  billLines(r: Entry) {
    return (r.detail["lines"] ?? []) as Line[];
  }
  options(type: string): Item[] {
    if (this.kind() === "dispense" && type.startsWith("@lot:"))
      return (this.supply()?.items ?? []).map((l) => ({
        id: l.id,
        name:
          l.label +
          this.language.text(" · expires ") +
          l.expiry +
          " · " +
          l.available +
          this.language.text(" available"),
      }));
    if (type === "branch") return this.sites();
    if (type.startsWith("#"))
      return (
        (this.references() ?? this.store())?.masters.filter((m) => m.kind === type.slice(1)) ?? []
      );
    if (type.startsWith("@")) {
      const [kinds, states] = type.slice(1).split(":");
      return this.all()
        .filter(
          (r) =>
            (type.startsWith("@lot:") ||
              type.startsWith("@template:") ||
              type.startsWith("@deposit:") ||
              this.inVisit(r)) &&
            kinds.split(",").includes(r.kind) &&
            states.split(",").includes(r.state),
        )
        .map((r) => ({
          id: r.id,
          name: [
            r.label,
            r.patientName,
            this.name(r.branch),
            r.kind === "invoice"
              ? this.money(this.remaining(r), r.currency)
              : "",
          ]
            .filter(Boolean)
            .join(" · "),
        }));
    }
    return type.split("/").map((v) => ({ name: this.language.text(v), id: v }));
  }
  sources(f: Field) {
    if (!f.type.startsWith("@")) return [];
    return f.type
      .slice(1)
      .split(":")[0]
      .split(",")
      .filter((key) => this.store()?.forms[key]);
  }
  choices(f: Field) {
    return (
      f.type === "branch" ||
      f.type.startsWith("@") ||
      f.type.startsWith("#") ||
      f.type.includes("/")
    );
  }
  inputType(t: string) {
    return t === "time"
      ? "datetime-local"
      : t === "date" || t === "url"
        ? t
        : t === "int"
          ? "number"
          : "text";
  }
  set(key: string, value: string) {
    this.draft[key] = value;
    if (key === "lot" && this.kind() === "dispense") this.checked = false;
    if (key === "ref" && this.kind() === "dispense")
      void this.loadSupply(value);
    if (key === "country") {
      const currencies: Record<string, string> = {
        IN: "INR",
        AE: "AED",
        SA: "SAR",
        GB: "GBP",
        KW: "KWD",
        BH: "BHD",
        OM: "OMR",
        QA: "QAR",
        US: "USD",
        CA: "CAD",
        AU: "AUD",
        NZ: "NZD",
        JP: "JPY",
        SG: "SGD",
        FR: "EUR",
        DE: "EUR",
        BR: "BRL",
        ZA: "ZAR",
      };
      this.draft["currency"] = currencies[value] ?? "";
    }
    if (key === "template" && value && !this.draft["body"])
      this.draft["body"] = String(
        this.entries().get(value)?.detail["body"] ?? "",
      );
    if (key === "method" && value !== "Deposit") delete this.draft["deposit"];
    if (key === "method" && value !== "Transfer")
      delete this.draft["destination"];
  }
  isRequired(field: Field) {
    return (
      field.required ||
      (field.key === "deposit" && this.draft["method"] === "Deposit") ||
      (field.key === "destination" && this.draft["method"] === "Transfer")
    );
  }
  showField(f: Field) {
    return f.key === "deposit"
      ? this.draft["method"] === "Deposit"
      : f.key === "destination"
        ? this.draft["method"] === "Transfer"
        : true;
  }
  addLine() {
    this.lines.push({ tariff: "", qty: 1 });
  }
  async open() {
    if (!this.canAdd()) return;
    if (!(await this.loadOptions())) return;
    this.fieldError.set(null);
    this.editorError.set("");
    this.draft = {};
    this.lines = [];
    this.addLine();
    for (const f of this.form()?.fields ?? []) {
      const k = f.key;
      if (k === "branch") this.draft[k] = this.branch() || this.tenant.id;
      if (k === "minutes") this.draft[k] = "30";
      if (k === "weeks") this.draft[k] = "1";
      if (k === "effective" || k === "period") this.draft[k] = this.today;
      if (k === "patient" && this.ws.selected())
        this.draft[k] = this.ws.selected()!.id;
      if (k === "provider" && this.role === "vet")
        this.draft[k] = this.api.session()!.user.id;
    }
    const visit = this.visit();
    if (visit && visitCreated.has(this.kind())) {
      this.draft["patient"] = visit.patient.id;
      this.draft["branch"] = visit.branch;
      if (visit.clinician) this.draft["provider"] = visit.clinician;
      if (this.kind() === "encounter") this.draft["name"] = visit.service;
    }
    const source = this.source();
    if (source) {
      delete this.draft["patient"];
      const defaults = registerDefaults(source, this.kind(), this.zone);
      for (const field of this.form()?.fields ?? []) {
        const value = defaults[field.key];
        if (value) this.set(field.key, value);
      }
    }
    this.editing.set(true);
    this.devicePreview.set(null);
  }
  close() {
    this.lotRequest?.abort();
    this.supply.set(null);
    this.findingLots.set(false);
    this.checked = false;
    if (this.saving()) return;
    this.editing.set(false);
    this.devicePreview.set(null);
    this.draftReview.set(null);
    this.noteSearch="";
    this.extractAbort?.abort();
    this.extractAbort = undefined;
    this.extracts.set(null);
    this.extracting.set(false);
    this.draftStatus.set("");
    this.references.set(null);
    this.selected.set(null);
    this.historyList.reset("");
    this.action.set(null);
    this.fieldError.set(null);
    this.editorError.set("");
  }
  review(r: Entry, move: Move | null = null) {
    this.reason = "";
    this.checked = false;
    this.amendment = Object.fromEntries(
      this.noteFields.map(([k]) => [k, String(r.detail[k] ?? "")]),
    );
    this.selected.set(r);
    this.historyList.reset("/work/" + r.id + "/history");
    void this.historyList.load();
    this.action.set(move);
    this.fieldError.set(null);
    this.editorError.set("");
  }
  async save() {
    if (this.saving() || this.busy() || this.fileBusy()) return;
    this.fieldError.set(null);
    this.editorError.set("");
    this.saving.set(true);
    const row = this.selected(),
      move = this.action(),
      k = row?.kind ?? this.kind();
    try {
      let payload: unknown;
      if (row && move) {
        if (reasons[move.to] && !this.reason.trim())
          throw new Error("Enter the required information for this change.");
        if (move.to === "revise" && !this.amendment["body"].trim())
          throw new Error("Enter the subjective history.");
        if (
          move.to === "authorised" &&
          this.alerts(row).length &&
          !this.checked
        )
          throw new Error("Review the patient alerts first.");
        payload = {
          id: row.id,
          version: row.version,
          move: move.to,
          ...(reasons[move.to] ? { reason: this.reason.trim() } : {}),
          ...(move.to === "revise" ? { note: this.amendment } : {}),
          ...(move.to === "authorised" && k === "prescription"
            ? { checked: this.checked }
            : {}),
        };
      } else {
        if (k === "dispense") {
          const s = this.supply(),
            lot = s?.items.find((l) => l.id === this.draft["lot"]);
          if (!s || !lot || !this.checked)
            throw new Error(
              "Select an in-stock lot and verify the prescription.",
            );
          if (
            Number(this.draft["quantity"]) >
            Math.min(s.order.remaining, lot.available)
          )
            throw new Error(
              "Units exceed the remaining prescription or available stock.",
            );
        }
        const fields: Record<string, unknown> = {};
        for (const f of this.form()!.fields) {
          if (!this.showField(f)) continue;
          const value = String(this.draft[f.key] ?? "").trim();
          if (f.type === "lines") {
            if (this.lines.some((l) => !l.tariff || !l.qty))
              throw Error("Choose a tariff and quantity for each line.");
            fields[f.key] = this.lines;
            continue;
          }
          if (!value) {
            if (this.isRequired(f))
              throw Error(this.language.rtl()
                ? "أدخل " + this.language.text(f.label) + "."
                : "Enter " + f.label.toLowerCase() + ".");
            continue;
          }
          fields[f.key] =
            f.type === "time" ? zonedIso(value, this.zone) : value;
        }
        const visit = this.visit();
        if (visit && k === "encounter") {
          if (!this.connected()) throw Error("Reconnect and review before saving the consultation.");
          const owner = this.deviceOwner(visit);
          draftRevision(owner);
          this.draftContext();
          payload = { fields, visitId: visit.id, visitVersion: owner.visitVersion, patientVersion: owner.patientVersion };
        } else {
          payload = visit && visitCreated.has(k) ? { fields, visitId: visit.id } : { fields };
        }
      }
      const source = !row && this.source();
      if (!row && this.sourceRequested() && (!source || this.linked()))
        throw new Error("Refresh the register before continuing.");
      const saved = await this.api.post<{
        id: string;
        label: string;
        state: string;
        code?: string;
      }>(source ? transactionPath(source) : "/work/" + k,
        source ? { version: source.version, step: 0, action: k, command: payload } : payload);
      if (source) this.linked.set(true);
      this.saving.set(false);
      this.close();
      this.success.set(saved.label + " · " + this.language.text(saved.state));
      this.code.set(saved.code ?? "");
      await this.load();
    } catch (err) {
      this.fieldError.set(err instanceof ApiError ? err : null);
      this.editorError.set(message(err));
    } finally {
      this.saving.set(false);
    }
  }
  print() {
    window.print();
  }
}
