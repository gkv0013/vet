import { PreferencesService } from "./preferences.service";
import { RegisterTransactionsComponent } from "./register-transactions.component";
import { TranslatePipe } from "./translate.pipe";
import { PagedList, PagerComponent } from "./paging";
import { ApiError, ApiIssuesDirective } from "./api-contract";
import { masterFields } from "./master-catalog";
import { MasterOptionsComponent } from "./master-options.component";
import { IconComponent } from "./art.component";
import { ClinicNavigation } from "./clinic-menu";
import { ModuleDirectoryComponent } from "./module-directory.component";
import { Choice, LookupComponent } from "./lookup.component";
import { RegisterComponent } from "./register.component";
import {
  Practice,
  Pet,
  isId,
  lookup,
  writable,
  prettyField,
  nextSlot,
  timeSlot,
} from "./practice";
import { Component, computed, inject, OnDestroy, signal } from "@angular/core";
import {
  FormControl,
  FormGroup,
  FormRecord,
  FormsModule,
  ReactiveFormsModule,
  Validators,
} from "@angular/forms";
import { ActivatedRoute, Router, RouterLink } from "@angular/router";
import { Subscription } from "rxjs";
import { ApiService } from "./api.service";
import { ModuleDefinition, ModuleField, ModuleRecord } from "./models";
import { dateText, label, localInput, zonedIso } from "./clinical";
import { ModalComponent } from "./shared/modal.component";

// Destinations use the same role-filtered menu as the sidebar.
const linkedActions: Record<string, string[]> = {
  appointments: ["op_slots", "op_shift", "op_queue"],
  waitlist: ["op_offer"],
  patients: ["op_chip", "op_ownership"],
  animal_groups: ["op_herd"],
  consultations: ["op_encounter", "op_prescription"],
  care_plans: ["op_planCare"],
  inpatient_care: ["op_treatment"],
  surgery: ["op_surgery"],
  anesthesia: ["op_anaesthesia"],
  laboratory: ["op_lab", "op_result"],
  imaging: ["op_imaging", "op_result"],
  result_reviews: ["op_result"],
  prescriptions: ["op_prescription"],
  dispensing: ["op_dispense", "op_return"],
  preventive_care: ["op_prevention"],
  chronic_specialty_care: ["op_planCare"],
  telehealth: ["op_video"],
  travel_certificates: ["op_travel"],
  end_of_life: ["op_aftercare"],
  farm_health: ["op_herd", "op_campaign"],
  equine_field_care: ["op_field", "op_equine"],
  shelters: ["op_adoption"],
  reproduction: ["op_breeding"],
  rehabilitation_behavior_nutrition: ["op_planCare"],
  inventory: ["op_balance"],
  purchasing: ["op_purchase", "op_lot"],
  stock_movements: ["op_movement"],
  stock_recalls: ["op_lot"],
  estimates: ["op_invoice", "op_rate"],
  invoices: ["op_invoice", "op_payment"],
  payments: ["op_payment", "op_refund", "op_deposit"],
  insurance: ["op_claim"],
  wellness_plans: ["op_plan", "op_redeem"],
  communications: ["op_message"],
  owner_portal: ["op_share"],
  boarding_grooming_retail: ["op_stay"],
  resources_staffing: ["op_shift", "op_timecard"],
  reports_quality: ["op_report"],
  configuration_jurisdictions: ["op_branch", "op_policy"],
  integrations_sync: ["op_exchange"],
};
type FieldValue = string | number | boolean | null;
@Component({
  selector: "vet-modules",
  standalone: true,
  imports: [TranslatePipe,
    RegisterTransactionsComponent,
    PagerComponent,
    ApiIssuesDirective,
    MasterOptionsComponent,
    RegisterComponent,
    ModuleDirectoryComponent,
    IconComponent,
    LookupComponent,
    FormsModule,
    ReactiveFormsModule,
    RouterLink,
    ModalComponent,
  ],
  templateUrl: "./modules.component.html",
})
export class ModulesComponent implements OnDestroy {
  private readonly language = inject(PreferencesService);
  readonly api = inject(ApiService);
  private readonly route = inject(ActivatedRoute);
  private readonly router = inject(Router);
  readonly ws = inject(Practice);
  readonly navigation = inject(ClinicNavigation);
  readonly actions = computed(() => {
    const links = linkedActions[this.current()?.id ?? ""] ?? [];
    if (!links.length) return [];
    return this.navigation
      .modules()
      .flatMap((a) => a.sections.flatMap((s) => s.pages))
      .filter((p) => links.includes(p.id));
  });
  readonly lookup = lookup;
  readonly masterFields = masterFields;
  caption(label: string): string {
    // Use the complete catalog key in Arabic, including identifier suffixes.
    return this.language.rtl() ? this.language.text(label) : prettyField(label);
  }
  readonly branches = signal<{ id: string; name: string }[]>([]);
  readonly adding = signal(false);
  readonly patient = signal<Pet | null>(null);
  readonly draftId = signal("");
  readonly sessionDraft = computed(() =>
    this.ws.drafts().some((x) => x.id === this.draftId()),
  );
  readonly names = signal<Record<string, string>>({});
  private changes?: Subscription;
  private subscription?: Subscription;
  private destroyed = false;
  private opening = 0;
  get booking() {
    return this.current()?.id === "appointments";
  }
  get consultation() {
    return this.current()?.id === "consultations";
  }
  get walk() {
    return (
      this.booking &&
      !this.editing() &&
      this.route.snapshot.queryParamMap.get("walk") === "1"
    );
  }
  get quick() {
    return this.booking || this.consultation;
  }
  get heading() {
    return this.editing()
      ? "Edit record"
      : this.walk
        ? "Check in a walk-in"
        : this.booking
          ? "Book appointment"
          : this.consultation
            ? "New consultation"
            : this.current()?.primaryAction;
  }
  stringValue(key: string) {
    return String(this.form.controls.data.controls[key]?.value ?? "");
  }
  choose(key: string, item: Choice | null) {
    if (key === "patient_id") {
      const pet = item && "species" in item ? item : null;
      this.patient.set(pet);
      if (pet || this.ws.selected()?.id === this.stringValue("patient_id"))
        this.ws.selected.set(pet);
      this.form.controls.data.controls["owner_id"]?.setValue(
        pet?.ownerId ?? "",
      );
    }
    this.form.controls.data.controls[key].setValue(item?.id ?? "");
    this.adding.set(false);
  }
  closeEditor() {
    this.changes?.unsubscribe();
    this.opening++;
    this.editor.set(false);
    this.adding.set(false);
    if (this.route.snapshot.queryParamMap.has("create"))
      void this.router.navigate(["/modules"], {
        queryParams: { module: this.current()?.id },
        replaceUrl: true,
      });
  }
  showRecord(record: ModuleRecord) {
    this.detail.set(record);
    this.history.reset(
      "/modules/" + record.moduleId + "/records/" + record.id + "/revisions",
    );
    this.hasSignature.set(false);
    if (this.historyEnabled())
      void this.history.load().then(() => {
        if (this.detail()?.id === record.id)
          this.hasSignature.set(this.history.rows().length > 0);
      });
    this.names.set({});
    for (const [key, value] of Object.entries(record.data)) {
      const kind = lookup(key);
      if (kind && isId(value))
        void this.ws
          .byId(value, kind)
          .then((row) => {
            if (row && this.detail()?.id === record.id)
              this.names.update((n) => ({ ...n, [key]: row.name }));
          })
          .catch(() => {});
    }
  }
  async view(id: string) {
    const m = this.current();
    const seq = ++this.opening;
    if (!m || !isId(id)) return;
    try {
      const r = await this.api.get<ModuleRecord>(
        "/modules/" + m.id + "/records/" + id,
      );
      if (this.opening === seq) this.showRecord(r);
    } catch (e) {
      if (this.opening === seq) this.error.set(this.message(e));
    }
  }

  readonly list = new PagedList<ModuleRecord>();
  readonly tasks = new PagedList<{
    id: string; moduleId: string; state: string; title: string;
    assigned: string | null; due: string | null; at: string;
  }>();
  readonly queueOpen = signal(false);
  toggleQueue() {
    this.queueOpen.update(v => !v);
    if (this.queueOpen()) void this.tasks.load();
  }
  readonly history = new PagedList<
    ModuleRecord & { actor: string | null; at: string; reason: string }
  >();
  readonly reason = signal("");
  readonly hasSignature = signal(false);
  readonly historyEnabled = computed(() =>
    ["consultations", "prescriptions", "travel_certificates"].includes(
      this.current()?.id ?? "",
    ),
  );
  readonly allowedAfterSignature: Record<string, string[]> = {
    consultations: ["amended", "closed"],
    prescriptions: [
      "authorized",
      "partially_fulfilled",
      "fulfilled",
      "expired",
      "cancelled",
    ],
    travel_certificates: [
      "signed",
      "endorsement_pending",
      "issued",
      "revalidation_required",
      "cancelled",
    ],
  };
  readonly current = signal<ModuleDefinition | null>(null);
  readonly filteredRecords = this.list.rows;
  readonly recordSearch = this.list.query;
  readonly loading = signal(true);
  readonly recordsLoading = this.list.busy;
  readonly error = signal("");
  readonly fieldError = signal<ApiError | null>(null);
  readonly formError = signal("");
  readonly saving = signal(false);
  readonly success = signal("");
  readonly editor = signal(false);
  readonly editing = signal<ModuleRecord | null>(null);
  readonly detail = signal<ModuleRecord | null>(null);
  readonly label = label;
  form = new FormGroup({
    title: new FormControl("", {
      nonNullable: true,
      validators: [Validators.maxLength(200)],
    }),
    status: new FormControl("", {
      nonNullable: true,
      validators: Validators.required,
    }),
    data: new FormRecord<FormControl<FieldValue>>({}),
  });

  get zone(): string {
    return this.api.session()?.tenant.timeZone ?? "UTC";
  }
  canSetState(state: string): boolean {
    if (this.api.session()?.user.role === "vet") return true;
    switch (this.current()?.id) {
      case "consultations":
        return state !== "signed" && state !== "amended";
      case "prescriptions":
        return state !== "authorized";
      case "travel_certificates":
        return state !== "signed" && state !== "issued";
      default:
        return true;
    }
  }

  get canWrite(): boolean {
    const m = this.current();
    const role = this.api.session()?.user.role;
    return !!m && !!role && writable(m.group, role);
  }
  constructor() {
    void this.api
      .get<{ id: string; name: string }[]>("/branches")
      .then((list) => this.branches.set(list))
      .catch(() => this.branches.set([]));
    void this.load();
  }
  ngOnDestroy(): void {
    this.destroyed = true;
    this.opening++;
    this.changes?.unsubscribe();
    this.subscription?.unsubscribe();
  }
  async load(): Promise<void> {
    this.loading.set(true);
    this.error.set("");
    try {
      const catalog = await this.ws.loadCatalog();
      if (this.destroyed) return;
      this.subscription?.unsubscribe();
      this.subscription = this.route.queryParamMap.subscribe((params) => {
        const id = params.get("module");
        const module = catalog.find((m) => m.id === id) ?? null;
        this.opening++;

        this.changes?.unsubscribe();
        this.adding.set(false);
        this.current.set(module);
        this.tasks.reset("/register-tasks");
        this.queueOpen.set(false);
        this.success.set("");
        this.list.reset(module ? "/modules/" + module.id + "/records" : "");
        this.hasSignature.set(false);
        this.history.reset("");
        this.detail.set(null);
        this.editor.set(false);
        this.recordSearch.set("");
        this.error.set(
          id && !module
            ? "This module is not part of the installed catalog."
            : "",
        );
        if (module) {
          void this.loadRecords();
          if (params.has("create") && this.canWrite) void this.startRecord();
          else if (params.get("view")) void this.view(params.get("view")!);
        }
      });
    } catch (error) {
      this.error.set(this.message(error));
    } finally {
      this.loading.set(false);
    }
  }
  loadRecords() {
    return this.list.load();
  }
  coreRoute(m: ModuleDefinition): string | null {
    return ["clients", "patients"].includes(m.id)
      ? "/registry"
      : [
            "inpatient_admissions",
            "inpatient_care",
            "observations",
            "result_reviews",
            "handovers",
            "discharges",
          ].includes(m.id)
        ? "/whiteboard"
        : null;
  }
  coreLabel(m: ModuleDefinition): string {
    return ["clients", "patients"].includes(m.id)
      ? "Open owners & animals"
      : "Open patient clinical workflow";
  }
  coverage(m: ModuleDefinition): string {
    return this.coreRoute(m)
      ? "Core workflow + supplementary records"
      : "Structured record workspace";
  }
  fmt(iso: string): string {
    return dateText(iso, this.zone, true);
  }
  display(value: unknown, field: ModuleField): string {
    if (value === null || value === undefined || value === "")
      return this.language.text("Not recorded");
    if (this.names()[field.key]) return this.names()[field.key];
    if (field.key === "branch_id")
      return value === this.api.session()?.tenant.id
        ? this.api.session()!.tenant.name
        : (this.branches().find((b) => b.id === value)?.name ?? this.language.text("Other branch"));
    if (field.type === "checkbox") return this.language.text(value ? "Yes" : "No");
    if (field.type === "select") return this.language.text(String(value));
    if (field.type === "datetime") return this.fmt(String(value));
    return String(value);
  }
  async startRecord(record: ModuleRecord | null = null): Promise<void> {
    const module = this.current();
    if (!module) return;
    if (!this.canWrite || (record && !this.canSetState(record.status))) return;
    const seq = ++this.opening;
    this.changes?.unsubscribe();
    this.detail.set(null);
    this.error.set("");
    this.editing.set(record);
    this.reason.set("");
    if (!record) this.hasSignature.set(false);
    const params = this.route.snapshot.queryParamMap;
    const draft =
      !record && params.has("create")
        ? this.ws
            .drafts()
            .find((x) => x.id === params.get("resume") && x.key === module.id)
        : undefined;
    if (!record && params.has("resume") && !draft) {
      this.error.set("This draft is no longer in this session.");
      this.closeEditor();
      return;
    }
    const session = this.api.session()!;
    const isLinked = module.fields.some((f) => f.key === "patient_id");
    const patientId =
      record?.data["patient_id"] ??
      draft?.value.data["patient_id"] ??
      params.get("patient");
    let pet: Pet | null = null;
    if (isLinked && isId(patientId)) {
      try {
        const candidate = await this.ws.byId(patientId, "patient");
        if (seq !== this.opening) return;
        if (candidate && "species" in candidate) pet = candidate;
        if (!pet && !record)
          throw new Error(
            "This patient is unavailable. Choose another patient.",
          );
      } catch (e) {
        if (seq === this.opening) this.error.set(this.message(e));
        return;
      }
    } else if (
      isLinked &&
      !record &&
      !draft &&
      !this.walk &&
      !params.has("day")
    )
      pet = this.ws.selected();
    this.patient.set(pet);
    if (pet) this.ws.selected.set(pet);
    const now = localInput(new Date().toISOString(), this.zone);
    const next = nextSlot(now);
    const day = params.get("day") || next.slice(0, 10);
    const initial: Record<string, FieldValue> = {
      patient_id: pet?.id ?? "",
      owner_id: pet?.ownerId ?? "",
      branch_id: this.booking
        ? params.get("branch") || session.tenant.id
        : session.tenant.id,
      responsible_staff_id: ["vet", "nurse"].includes(session.user.role)
        ? session.user.id
        : "",
    };
    if (this.booking)
      Object.assign(initial, {
        starts_at: this.walk
          ? now
          : timeSlot(
              day,
              params.get("time") ||
                (next.startsWith(day) ? next.slice(11) : "09:00"),
            ),
        duration_minutes: Number(params.get("minutes")) || 30,
        resource_ids: params.get("resource") || "",
        booking_channel: "Reception",
        clinician_id:
          this.ws
            .team()
            .find((s) => s.role === "vet" && s.id === params.get("clinician"))
            ?.id ?? "",
      });
    if (this.consultation) initial["encounter_at"] = now;
    this.draftId.set(draft?.id ?? crypto.randomUUID());
    const controls: Record<string, FormControl<FieldValue>> = {};
    for (const field of module.fields) {
      let value = (record?.data[field.key] ??
        (field.type === "checkbox"
          ? false
          : field.type === "number"
            ? null
            : "")) as FieldValue;
      if (field.type === "datetime" && value) {
        try {
          value = localInput(String(value), this.zone);
        } catch {
          value = "";
        }
      }
      if (!record)
        value = draft
          ? draft.value.data[field.key]
          : (initial[field.key] ?? value);
      controls[field.key] = new FormControl<FieldValue>(value, {
        validators:
          field.required && field.type !== "checkbox"
            ? [Validators.required]
            : [],
      });
    }
    this.form = new FormGroup({
      title: new FormControl(record?.title ?? draft?.value.title ?? "", {
        nonNullable: true,
        validators: [Validators.maxLength(200)],
      }),
      status: new FormControl(
        (this.hasSignature() && module.id === "consultations"
          ? "amended"
          : record?.status) ??
          draft?.value.status ??
          (this.walk ? "arrived" : module.states[0]),
        {
          nonNullable: true,
          validators: Validators.required,
        },
      ),
      data: new FormRecord(controls),
    });
    this.fieldError.set(null);
    this.formError.set("");
    if (this.booking) {
      const duration = this.form.controls.data.controls["duration_minutes"];
      duration.addValidators(Validators.min(1));
      duration.updateValueAndValidity();
    }
    if (this.quick && !record) {
      this.changes = this.form.valueChanges.subscribe(() => {
        if (this.api.session() !== session) return;
        const item = {
          id: this.draftId(),
          key: module.id,
          pet: this.patient(),
          value: this.form.getRawValue(),
        };
        this.ws.drafts.update((rows) => [
          item,
          ...rows.filter((r) => r.id !== item.id),
        ]);
      });
    }
    this.editor.set(true);
  }
  private message(error: unknown): string {
    return error instanceof Error
      ? error.message
      : "The records could not be loaded.";
  }
  async save(): Promise<void> {
    const module = this.current();
    if (!module || !this.canWrite || this.saving()) return;
    if (this.form.invalid) {
      this.form.markAllAsTouched();
      const missing = module.fields
        .filter((f) => this.form.controls.data.controls[f.key].invalid)
        .map((f) => this.caption(f.label));
      this.formError.set(
        this.language.rtl()
          ? "تحقق من " + (missing.join("، ") || "الحقول المطلوبة") + "."
          : "Check " + (missing.join(", ") || "the required fields") + ".",
      );
      return;
    }
    const seq = this.opening;
    this.fieldError.set(null);
    this.formError.set("");
    this.saving.set(true);
    try {
      const v = this.form.getRawValue();
      v.title =
        v.title.trim() ||
        [
          this.patient()?.name,
          v.data["service"] ||
            v.data["chief_complaint"] ||
            v.data["care_item"] ||
            module.name,
        ]
          .filter(Boolean)
          .join(" · ")
          .slice(0, 200);
      const data: Record<string, FieldValue> = {};
      for (const field of module.fields) {
        const value = v.data[field.key];
        if (field.type === "datetime" && value)
          data[field.key] = zonedIso(String(value), this.zone);
        else if (value !== null && value !== "" && value !== undefined)
          data[field.key] = value;
      }
      const record = this.editing();
      if (record && this.hasSignature() && !this.reason().trim()) {
        this.formError.set("Explain why you are amending this signed record.");
        return;
      }
      const saved = record
        ? await this.api.put<ModuleRecord>(
            `/modules/${module.id}/records/${record.id}`,
            {
              version: record.version,
              title: v.title,
              status: v.status,
              data,
              ...(this.hasSignature()
                ? { amendmentReason: this.reason().trim() }
                : {}),
            },
          )
        : await this.api.post<ModuleRecord>(`/modules/${module.id}/records`, {
            title: v.title,
            status: v.status,
            data,
          });
      if (this.opening !== seq) return;
      this.changes?.unsubscribe();
      this.ws.discard(this.draftId());
      this.editor.set(false);
      if (!record && this.route.snapshot.queryParamMap.has("create")) {
        if (this.booking) {
          this.ws.day.set(String(v.data["starts_at"]).slice(0, 10));
          this.ws.notice.set(v.title + " · " + this.language.text(label(v.status)));
          await this.router.navigate(["/today"], { replaceUrl: true });
          return;
        }
        if (this.patient()) {
          await this.router.navigate(["/patient", this.patient()!.id], {
            replaceUrl: true,
          });
          return;
        }
      }
      this.showRecord(saved);
      await this.loadRecords();
      this.success.set(
        this.booking ? "Record saved." : "Record saved. Review transactions separately below.",
      );
    } catch (error) {
      this.fieldError.set(error instanceof ApiError ? error : null);
      this.formError.set(this.message(error));
    } finally {
      this.saving.set(false);
    }
  }
}
