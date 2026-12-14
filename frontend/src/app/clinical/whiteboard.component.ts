import { TranslatePipe } from "../translate.pipe";
import { MasterOptionsComponent } from "../master-options.component";
import { ActivatedRoute, Router } from "@angular/router";
import { takeUntilDestroyed } from "@angular/core/rxjs-interop";
import { LookupComponent } from "../lookup.component";
import { RegisterComponent } from "../register.component";
import { PetComponent, IconComponent } from "../art.component";
import { isId } from "../practice";
import { Component, computed, inject, signal } from "@angular/core";
import {
  FormBuilder,
  FormsModule,
  ReactiveFormsModule,
  Validators,
} from "@angular/forms";
import { RouterLink } from "@angular/router";
import { ApiService } from "../api.service";
import { ClinicalStore } from "../clinical-store";
import { Admission, CareTask, ModuleRecord } from "../models";
import {
  attentionReasons,
  dateText,
  dueText,
  label,
  overdueTasks,
  reviewResults,
} from "../clinical";
import { PatientDrawerComponent } from "./patient-drawer.component";
import { ModalComponent } from "../shared/modal.component";

@Component({
  selector: "vet-whiteboard",
  standalone: true,
  imports: [TranslatePipe,
    MasterOptionsComponent,
    LookupComponent,
    RegisterComponent,
    PetComponent,
    IconComponent,
    FormsModule,
    ReactiveFormsModule,
    RouterLink,
    PatientDrawerComponent,
    ModalComponent,
  ],
  templateUrl: "./whiteboard.component.html",
})
export class WhiteboardComponent {
  readonly api = inject(ApiService);
  readonly store = inject(ClinicalStore);
  private readonly fb = inject(FormBuilder);
  readonly search = signal("");
  readonly ward = signal("");
  readonly condition = signal("");
  readonly careFilter = signal("");
  readonly selected = signal<string | null>(null);
  readonly linkedVisit = signal("");
  readonly linkedPatient = signal("");
  readonly admissionOpen = signal(false);
  readonly registering = signal(false);
  readonly kennels = signal(false);
  readonly router = inject(Router);
  readonly route = inject(ActivatedRoute);
  readonly byWard = computed(() =>
    this.wards()
      .map((name) => ({
        name,
        rows: this.filtered()
          .filter((p) => p.ward === name)
          .sort((a, b) =>
            a.bed.localeCompare(b.bed, undefined, { numeric: true }),
          ),
      }))
      .filter((w) => w.rows.length),
  );
  constructor() {
    this.route.queryParamMap.pipe(takeUntilDestroyed()).subscribe((params) => {
      this.kennels.set(params.get("view") === "kennels");
      const id = params.get("admit");
      const visit = params.get("visit");
      if (this.canAdmit && isId(id))
        void this.newAdmission(id, isId(visit) ? visit : "");
    });
  }
  closeAdmission() {
    this.admissionOpen.set(false);
    if (this.route.snapshot.queryParamMap.has("admit"))
      void this.router.navigate(["/whiteboard"], { replaceUrl: true });
  }
  readonly staff = signal<{ id: string; name: string; role: string }[]>([]);
  readonly formLoading = signal(false);
  readonly saving = signal(false);
  readonly error = signal("");
  readonly label = label;
  readonly admissionForm = this.fb.nonNullable.group({
    animalId: ["", Validators.required],
    ward: ["", Validators.required],
    bed: [""],
    reason: ["", Validators.required],
    attending: [""],
    nurse: [""],
  });
  readonly wards = computed(() =>
    [...new Set(this.store.patients().map((p) => p.ward))].sort(),
  );
  readonly filtered = computed(() => {
    const q = this.search().trim().toLowerCase();
    return this.store
      .patients()
      .filter(
        (p) =>
          (!q ||
            [
              p.animalName,
              p.ownerName,
              p.species,
              p.ward,
              p.bed,
              p.attending,
              p.nurse,
            ].some((v) => v?.toLowerCase().includes(q))) &&
          (!this.ward() || p.ward === this.ward()) &&
          (!this.condition() || p.condition === this.condition()) &&
          (!this.careFilter() ||
            (this.careFilter() === "attention" &&
              attentionReasons(p, this.store.clock()).length > 0) ||
            (this.careFilter() === "overdue" &&
              overdueTasks(p, this.store.clock()).length > 0) ||
            (this.careFilter() === "unassigned" &&
              (!p.attending || !p.nurse)) ||
            (this.careFilter() === "review" && reviewResults(p) > 0) ||
            (this.careFilter() === "no_plan" && !p.tasks.length)),
      );
  });
  readonly activeFilters = computed(
    () =>
      [this.search(), this.ward(), this.condition(), this.careFilter()].filter(
        Boolean,
      ).length,
  );
  readonly late = computed(() =>
    this.store
      .patients()
      .reduce((n, p) => n + overdueTasks(p, this.store.clock()).length, 0),
  );
  readonly awaitingReview = computed(() =>
    this.store.patients().reduce((n, p) => n + reviewResults(p), 0),
  );
  readonly needingAttention = computed(
    () =>
      this.store
        .patients()
        .filter((p) => attentionReasons(p, this.store.clock()).length > 0)
        .length,
  );
  get canAdmit(): boolean {
    return ["admin", "vet", "nurse", "reception"].includes(
      this.api.session()?.user.role ?? "",
    );
  }
  get zone(): string {
    return this.api.session()?.tenant.timeZone ?? "UTC";
  }
  showWard(filter: string): void {
    const toggleOff =
      this.careFilter() === filter && this.activeFilters() === 1;
    this.clearFilters();
    if (!toggleOff) this.careFilter.set(filter);
  }
  clearFilters(): void {
    this.search.set("");
    this.ward.set("");
    this.condition.set("");
    this.careFilter.set("");
  }
  fmt(iso: string | null | undefined, date = false): string {
    return dateText(iso, this.zone, date);
  }
  lastUpdated(): string {
    return this.store.lastSync()
      ? this.fmt(new Date(this.store.lastSync()!).toISOString())
      : "Not synchronized";
  }
  lateFor(p: Admission): number {
    return overdueTasks(p, this.store.clock()).length;
  }
  resultsFor(p: Admission): number {
    return reviewResults(p);
  }
  nextCare(p: Admission): CareTask | undefined {
    return [...p.tasks]
      .filter((t) => t.status === "scheduled")
      .sort((a, b) => Date.parse(a.dueAt) - Date.parse(b.dueAt))[0];
  }
  due(t: CareTask): string {
    return dueText(t, this.store.clock(), this.zone);
  }
  conditionTone(value: string): string {
    return value === "priority_review"
      ? "red"
      : value === "stable"
        ? "green"
        : value === "monitoring"
          ? "blue"
          : "";
  }
  readiness(p: Admission): number {
    return Object.values(p.discharge).filter(Boolean).length;
  }
  async newAdmission(animalId = "", visit = ""): Promise<void> {
    this.linkedVisit.set(visit);
    this.linkedPatient.set(visit ? animalId : "");
    this.admissionOpen.set(true);
    this.error.set("");
    this.formLoading.set(true);
    this.admissionForm.reset({
      animalId,
      ward: "",
      bed: "",
      reason: "",
      attending: "",
      nurse: "",
    });
    try {
      this.staff.set(
        await this.api.get<{ id: string; name: string; role: string }[]>(
          "/staff",
        ),
      );
      if (visit) {
        const v = await this.api.get<ModuleRecord>(
          "/modules/appointments/records/" + visit,
        );
        if (v.data["patient_id"] !== animalId || v.status !== "arrived")
          throw new Error("Choose the patient's checked-in visit.");
        if (this.linkedVisit() === visit)
          this.admissionForm.patchValue({
            reason: String(v.data["service"] || v.title),
            attending:
              this.staff().find((s) => s.id === v.data["clinician_id"])?.name ??
              "",
          });
      }
    } catch (error) {
      this.error.set(
        error instanceof Error
          ? error.message
          : "Admission options unavailable.",
      );
    } finally {
      this.formLoading.set(false);
    }
  }
  async admit(): Promise<void> {
    if (this.admissionForm.invalid || this.saving()) return;
    this.saving.set(true);
    this.error.set("");
    try {
      const draft = this.admissionForm.getRawValue();
      if (this.linkedVisit() && draft.animalId !== this.linkedPatient())
        throw new Error(
          "Use the patient from this visit or start a separate admission.",
        );
      const p = await this.api.post<Admission>(
        "/admissions",
        this.linkedVisit() ? { ...draft, visitId: this.linkedVisit() } : draft,
      );
      await this.store.refresh();
      this.closeAdmission();
      this.selected.set(p.id);
    } catch (error) {
      this.error.set(
        error instanceof Error
          ? error.message
          : "Admission could not be saved.",
      );
    } finally {
      this.saving.set(false);
    }
  }
}
