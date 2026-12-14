import { TranslatePipe } from "../translate.pipe";
import { WardObservationsComponent } from "./ward-observations.component";
import { RouterLink } from "@angular/router";
import { MasterOptionsComponent } from "../master-options.component";
import { PetComponent } from "../art.component";
import {
  AfterViewInit,
  Component,
  ElementRef,
  EventEmitter,
  Input,
  OnChanges,
  OnDestroy,
  Output,
  ViewChild,
  inject,
  signal,
} from "@angular/core";
import { FormBuilder, ReactiveFormsModule, Validators } from "@angular/forms";
import { ApiError, ApiService } from "../api.service";
import { ClinicalStore } from "../clinical-store";
import { Admission, CareTask, LabResult } from "../models";
import {
  dateText,
  dueText,
  isOverdue,
  label,
  localInput,
  preciseLocalInput,
  overdueTasks,
  zonedIso,
} from "../clinical";

@Component({
  selector: "vet-patient-drawer",
  standalone: true,
  imports: [TranslatePipe,
    WardObservationsComponent,
    RouterLink,
    MasterOptionsComponent,
    ReactiveFormsModule,
    PetComponent,
  ],
  templateUrl: "./patient-drawer.component.html",
})
export class PatientDrawerComponent
  implements OnChanges, AfterViewInit, OnDestroy
{
  private readonly opener =
    document.activeElement instanceof HTMLElement
      ? document.activeElement
      : null;
  @Input({ required: true }) admissionId = "";
  @Output() closed = new EventEmitter<void>();
  @Output() changed = new EventEmitter<void>();
  @ViewChild("dialog") dialog!: ElementRef<HTMLDialogElement>;
  readonly api = inject(ApiService);
  readonly store = inject(ClinicalStore);
  private readonly fb = inject(FormBuilder);
  readonly patient = signal<Admission | null>(null);
  readonly busy = signal(false);
  readonly loading = signal(true);
  readonly error = signal("");
  readonly success = signal("");
  readonly activeTab = signal("overview");
  readonly showTaskForm = signal(false);
  readonly editingTask = signal<CareTask | null>(null);
  readonly editingResult = signal<LabResult | null>(null);
  readonly staff = signal<
    { id: string; name: string; email: string; role: string }[]
  >([]);
  readonly clinicalAccess = ["vet", "nurse", "admin"].includes(this.role);
  readonly tabs = [
    "overview",
    "care",
    ...(this.clinicalAccess ? ["observations"] : []),
    "diagnostics",
    "handover",
    "discharge",
  ];
  async recorded() {
    await this.load();
    await this.store.refresh();
  }
  readonly label = label;
  readonly assignmentForm = this.fb.nonNullable.group({
    ward: ["", Validators.required],
    bed: [""],
    attending: [""],
    nurse: [""],
    stage: ["admitted"],
  });
  readonly conditionForm = this.fb.nonNullable.group({
    condition: ["not_assessed", Validators.required],
    note: ["", Validators.required],
  });
  readonly taskForm = this.fb.nonNullable.group({
    name: ["", Validators.required],
    kind: ["observation", Validators.required],
    dueAt: ["", Validators.required],
    repeatCount: [
      1,
      [Validators.required, Validators.min(1), Validators.max(48)],
    ],
    intervalMinutes: [60, [Validators.min(1)]],
  });
  readonly outcomeForm = this.fb.nonNullable.group({
    status: ["completed", Validators.required],
    actualAt: ["", Validators.required],
    note: [""],
  });
  readonly resultOrderForm = this.fb.nonNullable.group({
    name: ["", Validators.required],
  });
  readonly resultForm = this.fb.nonNullable.group({
    status: ["resulted"],
    summary: ["", Validators.required],
  });
  readonly handoverForm = this.fb.nonNullable.group({
    note: ["", Validators.required],
    toStaff: ["", Validators.required],
  });
  readonly dischargeForm = this.fb.nonNullable.group({
    medicalApproved: [false],
    instructionsReady: [false],
    medicinesReady: [false],
    followUpAssigned: [false],
    ownerInformed: [false],
  });
  readonly departureForm = this.fb.nonNullable.group({
    disposition: ["routine"],
    note: ["", Validators.required],
  });
  get zone(): string {
    return this.api.session()?.tenant.timeZone ?? "UTC";
  }
  get role(): string {
    return this.api.session()?.user.role ?? "";
  }
  get clinician(): boolean {
    return ["vet", "nurse"].includes(this.role);
  }
  get canAssign(): boolean {
    return ["admin", "vet", "nurse", "reception"].includes(this.role);
  }
  get canPrepare(): boolean {
    return ["vet", "nurse", "reception"].includes(this.role);
  }
  isDischarged(): boolean {
    return this.patient()?.stage === "discharged";
  }
  ngOnChanges(): void {
    void this.load();
    if (!this.staff().length)
      void this.api
        .get<{ id: string; name: string; email: string; role: string }[]>(
          "/staff",
        )
        .then((s) => this.staff.set(s))
        .catch(() => undefined);
  }
  ngAfterViewInit(): void {
    this.dialog.nativeElement.showModal();
  }
  ngOnDestroy(): void {
    this.dialog?.nativeElement.close();
    queueMicrotask(() => {
      if (this.opener?.isConnected) this.opener.focus({ preventScroll: true });
    });
  }
  requestClose(event?: Event): void {
    event?.preventDefault();
    if (!this.busy()) this.closed.emit();
  }
  setTab(tab: string): void {
    this.activeTab.set(tab);
    this.error.set("");
    this.success.set("");
    this.editingTask.set(null);
    this.editingResult.set(null);
  }
  fmt(iso: string | null | undefined, date = false): string {
    return dateText(iso, this.zone, date);
  }
  due(task: CareTask): string {
    return dueText(task, this.store.clock(), this.zone);
  }
  overdue(task: CareTask): boolean {
    return isOverdue(task, this.store.clock());
  }
  lateCount(): number {
    return this.patient()
      ? overdueTasks(this.patient()!, this.store.clock()).length
      : 0;
  }
  orderedTasks(): CareTask[] {
    return [...(this.patient()?.tasks ?? [])].sort(
      (a, b) =>
        (a.status === "scheduled" ? 0 : 1) -
          (b.status === "scheduled" ? 0 : 1) ||
        Date.parse(a.dueAt) - Date.parse(b.dueAt),
    );
  }
  tone(condition: string): string {
    return condition === "priority_review"
      ? "red"
      : condition === "monitoring"
        ? "blue"
        : condition === "stable"
          ? "green"
          : "";
  }
  checkCount(): number {
    return Object.values(this.dischargeForm.getRawValue()).filter(Boolean)
      .length;
  }
  acceptedByMe(): boolean {
    return (
      !!this.patient()?.handover?.toStaffId &&
      this.patient()!.handover!.toStaffId === this.api.session()?.user.id
    );
  }
  async load(): Promise<void> {
    this.loading.set(!this.patient());
    try {
      const p = await this.api.get<Admission>(
        `/admissions/${this.admissionId}`,
      );
      this.patient.set(p);
      this.assignmentForm.patchValue({
        ward: p.ward,
        bed: p.bed,
        attending: p.attending,
        nurse: p.nurse,
        stage: p.stage,
      });
      this.conditionForm.patchValue({ condition: p.condition });
      this.handoverForm.patchValue({
        note: p.handover?.note ?? "",
        toStaff: p.handover?.toStaffId ?? "",
      });
      this.dischargeForm.patchValue(p.discharge);
      if (this.role !== "vet")
        this.dischargeForm.controls.medicalApproved.disable();
      if (!this.canPrepare) this.dischargeForm.disable();
      if (p.stage === "discharged") this.dischargeForm.disable();
      if (!this.taskForm.controls.dueAt.value)
        this.taskForm.controls.dueAt.setValue(
          localInput(new Date(this.store.clock()).toISOString(), this.zone),
        );
    } catch (error) {
      this.error.set(this.message(error));
    } finally {
      this.loading.set(false);
    }
  }
  private message(error: unknown): string {
    return error instanceof Error
      ? error.message
      : "The request could not be completed.";
  }
  private async mutate(
    work: () => Promise<unknown>,
    message: string,
  ): Promise<boolean> {
    if (this.busy()) return false;
    this.busy.set(true);
    this.error.set("");
    this.success.set("");
    try {
      await work();
      await this.load();
      await this.store.refresh();
      this.changed.emit();
      this.success.set(message);
      return true;
    } catch (error) {
      this.error.set(this.message(error));
      if (
        error instanceof ApiError &&
        [
          "VERSION_CONFLICT",
          "CONCURRENT_CHANGE",
          "ALREADY_DISCHARGED",
        ].includes(error.code)
      )
        await this.load();
      return false;
    } finally {
      this.busy.set(false);
    }
  }
  async saveAssignment(): Promise<void> {
    if (this.assignmentForm.invalid || !this.patient()) return;
    await this.mutate(
      () =>
        this.api.patch(`/admissions/${this.admissionId}`, {
          version: this.patient()!.version,
          ...this.assignmentForm.getRawValue(),
        }),
      "Location and care responsibility updated.",
    );
  }
  async saveCondition(): Promise<void> {
    if (this.conditionForm.invalid || this.role !== "vet") return;
    const ok = await this.mutate(
      () =>
        this.api.post(`/admissions/${this.admissionId}/condition`, {
          version: this.patient()!.version,
          ...this.conditionForm.getRawValue(),
        }),
      "Clinical assessment recorded.",
    );
    if (ok) this.conditionForm.controls.note.reset("");
  }
  async scheduleTasks(): Promise<void> {
    if (this.taskForm.invalid) return;
    const v = this.taskForm.getRawValue();
    try {
      const dueAt = zonedIso(v.dueAt, this.zone);
      const ok = await this.mutate(
        () =>
          this.api.post(`/admissions/${this.admissionId}/tasks`, {
            ...v,
            dueAt,
          }),
        "Care scheduled. Each occurrence is tracked separately.",
      );
      if (ok) {
        this.showTaskForm.set(false);
        this.taskForm.controls.name.reset("");
      }
    } catch (error) {
      this.error.set(this.message(error));
    }
  }
  editOutcome(task: CareTask): void {
    this.editingTask.set(task);
    this.outcomeForm.reset({
      status: "completed",
      actualAt: preciseLocalInput(
        new Date(this.store.now()).toISOString(),
        this.zone,
      ),
      note: "",
    });
    this.error.set("");
  }
  async saveOutcome(): Promise<void> {
    const task = this.editingTask();
    if (!task || this.outcomeForm.invalid) return;
    const v = this.outcomeForm.getRawValue();
    if (v.status !== "completed" && !v.note.trim()) {
      this.error.set("Enter a reason for this exception.");
      return;
    }
    try {
      const actualAt = zonedIso(v.actualAt, this.zone);
      const ok = await this.mutate(
        () =>
          this.api.post(`/tasks/${task.id}/outcome`, {
            version: task.version,
            status: v.status,
            actualAt,
            note: v.note,
          }),
        "Outcome recorded. The clinical assessment remains unchanged.",
      );
      if (ok) this.editingTask.set(null);
    } catch (error) {
      this.error.set(this.message(error));
    }
  }
  async orderResult(): Promise<void> {
    if (this.resultOrderForm.invalid) return;
    const ok = await this.mutate(
      () =>
        this.api.post(
          `/admissions/${this.admissionId}/results`,
          this.resultOrderForm.getRawValue(),
        ),
      "Diagnostic order recorded.",
    );
    if (ok) this.resultOrderForm.reset({ name: "" });
  }
  editResult(result: LabResult, status: string): void {
    this.editingResult.set(result);
    this.resultForm.reset({ status, summary: result.summary ?? "" });
    this.error.set("");
  }
  async transitionResult(result: LabResult, status: string): Promise<void> {
    await this.mutate(
      () =>
        this.api.post(`/results/${result.id}/transition`, {
          version: result.version,
          status,
          summary: result.summary ?? "",
        }),
      "Diagnostic status updated.",
    );
  }
  async saveResult(): Promise<void> {
    const result = this.editingResult();
    if (!result || this.resultForm.invalid) return;
    const ok = await this.mutate(
      () =>
        this.api.post(`/results/${result.id}/transition`, {
          version: result.version,
          ...this.resultForm.getRawValue(),
        }),
      "Result action recorded with responsibility.",
    );
    if (ok) this.editingResult.set(null);
  }
  async saveHandover(): Promise<void> {
    if (this.handoverForm.invalid) return;
    await this.mutate(
      () =>
        this.api.put(`/admissions/${this.admissionId}/handover`, {
          version: this.patient()!.handover?.version ?? 0,
          ...this.handoverForm.getRawValue(),
        }),
      "Handover prepared. The receiving staff member must accept it.",
    );
  }
  async acceptHandover(): Promise<void> {
    await this.mutate(
      () =>
        this.api.post(`/admissions/${this.admissionId}/handover/accept`, {
          version: this.patient()!.handover!.version,
        }),
      "Handover responsibility accepted.",
    );
  }
  async saveDischarge(): Promise<void> {
    if (!this.canPrepare) return;
    await this.mutate(
      () =>
        this.api.put(`/admissions/${this.admissionId}/discharge-checklist`, {
          version: this.patient()!.version,
          ...this.dischargeForm.getRawValue(),
        }),
      "Discharge preparation saved. The patient is still admitted.",
    );
  }
  async discharge(): Promise<void> {
    if (this.departureForm.invalid) return;
    await this.mutate(
      () =>
        this.api.post(`/admissions/${this.admissionId}/discharge`, {
          version: this.patient()!.version,
          ...this.departureForm.getRawValue(),
        }),
      "Actual departure recorded. Any remaining result responsibility stays in continuing care.",
    );
  }
}
