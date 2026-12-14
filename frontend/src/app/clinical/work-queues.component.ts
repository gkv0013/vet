import { PreferencesService } from "../preferences.service";
import { TranslatePipe } from "../translate.pipe";
import { PagedList, PagerComponent } from "../paging";
import { PetComponent } from "../art.component";
import { Component, computed, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { RouterLink } from "@angular/router";
import { ApiService } from "../api.service";
import { ClinicalStore } from "../clinical-store";
import { Admission } from "../models";
import {
  attentionReasons,
  dateText,
  label,
  overdueTasks,
  pendingResults,
  reviewResults,
} from "../clinical";
import { PatientDrawerComponent } from "./patient-drawer.component";

@Component({
  selector: "vet-attention",
  standalone: true,
  imports: [TranslatePipe, PetComponent, FormsModule, RouterLink, PatientDrawerComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">{{ 'NEXT ACTIONS' | tr }}</div>
        <h1>{{ 'Attention queue' | tr }}</h1>
        <p>
          {{ 'A shared view of explicit care, review and assignment gaps. Clinical priority comes from the recorded assessment.' | tr }}
        </p>
      </div>
      <button
        class="button"
        (click)="store.refresh()"
        [disabled]="store.busy()"
      >
        {{ 'Refresh' | tr }}
      </button>
    </div>
    @if (store.truncated()) {
      <div class="notice warning" role="alert" style="margin-bottom:18px">
        {{ 'Only' | tr }} {{ store.patients().length }} {{ 'of' | tr }} {{ store.total() }} {{ 'active patients were returned. This queue covers the loaded records only.' | tr }}
      </div>
    }
    <div class="notice quiet" style="margin-bottom:20px">
      {{ 'This queue follows visible rules. It does not infer deterioration, diagnose a patient or change a clinical condition.' | tr }}
    </div>
    @if (store.error()) {
      <div class="notice danger" role="alert" style="margin-bottom:18px">
        {{ store.error() | tr }} {{ 'Showing the last available census; it may be out of date.' | tr }}
      </div>
    }
    <div class="row space-between" style="margin-bottom:20px">
      <span class="muted"
        >{{ rows().length }} {{ 'patient(s) with an outstanding action' | tr }}</span
      ><label class="check-label"
        ><input
          type="checkbox"
          [ngModel]="mine()"
          (ngModelChange)="mine.set($event)"
        />
        {{ 'Assigned to me' | tr }}</label
      >
    </div>
    <div class="attention-list">
      @for (row of rows(); track row.patient.id) {
        <article class="attention-item">
          <div>
            <div class="row">
              <v-pet [species]="row.patient.species" />
              <button
                class="link-button"
                (click)="selected.set(row.patient.id)"
              >
                {{ row.patient.animalName }}</button
              ><span class="muted small"
                >{{ row.patient.ward }} ·
                {{ row.patient.bed || ("Unassigned bed" | tr) }}</span
              ><span
                [class]="
                  'pill ' +
                  (row.patient.condition === 'priority_review' ? 'red' : '')
                "
                >{{ label(row.patient.condition) | tr }}</span
              >
            </div>
            <div class="reason-list">
              @for (reason of row.reasons; track reason) {
                <span class="pill amber">{{ reason | tr }}</span>
              }
            </div>
            <p class="muted small" style="margin-top:10px">
              {{ row.patient.attending || ("Attending unassigned" | tr) }} ·
              {{ row.patient.nurse || ("Nurse unassigned" | tr) }}
            </p>
          </div>
          <button class="button small" (click)="selected.set(row.patient.id)">
            {{ 'Open record' | tr }}
          </button>
        </article>
      } @empty {
        <div class="panel empty-state">
          <h3>
            {{ (store.busy()
                ? "Loading the current census…"
                : "No actions match this view") | tr }}
          </h3>
          <p>
            {{ 'Use the complete whiteboard for every admitted patient and their recorded condition.' | tr }}
          </p>
          <a class="button" routerLink="/whiteboard">{{ 'Open whiteboard' | tr }}</a>
        </div>
      }
    </div>
    @if (selected(); as id) {
      <vet-patient-drawer [admissionId]="id" (closed)="selected.set(null)" />
    }
  `,
})
export class AttentionComponent {
  readonly api = inject(ApiService);
  readonly store = inject(ClinicalStore);
  readonly mine = signal(false);
  readonly selected = signal<string | null>(null);
  readonly label = label;
  readonly rows = computed(() => {
    const name = this.api.session()?.user.name;
    return this.store
      .patients()
      .filter(
        (p) =>
          !this.mine() ||
          p.attending === name ||
          p.nurse === name ||
          p.handover?.toStaffId === this.api.session()?.user.id,
      )
      .map((patient) => ({
        patient,
        reasons: attentionReasons(patient, this.store.clock()),
      }))
      .filter((r) => r.reasons.length)
      .sort(
        (a, b) =>
          Number(b.patient.condition === "priority_review") -
            Number(a.patient.condition === "priority_review") ||
          b.reasons.length - a.reasons.length ||
          a.patient.animalName.localeCompare(b.patient.animalName),
      );
  });
}

@Component({
  selector: "vet-follow-ups",
  standalone: true,
  imports: [TranslatePipe, RouterLink, PetComponent, PatientDrawerComponent, PagerComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">{{ 'AFTER DEPARTURE' | tr }}</div>
        <h1>{{ 'Continuing care' | tr }}</h1>
        <p>
          {{ 'Pending care and diagnostic work stay with the team after the patient has left the ward.' | tr }}
        </p>
      </div>
      <button class="button" (click)="load()" [disabled]="loading()">
        {{ 'Refresh' | tr }}
      </button>
    </div>
    @if (error()) {
      <div class="notice danger" role="alert" style="margin-bottom:18px">
        {{ error() | tr }}
      </div>
    }
    <vet-pager
      [page]="list.page()"
      [more]="list.more()"
      [count]="list.rows().length"
      [busy]="list.busy()"
      [changed]="list.changed()"
      (go)="list.load($event)"
    />
    <div class="notice quiet" style="margin-bottom:20px">
      {{ 'These patients are no longer occupying a bed. Open Care to reconcile outstanding tasks or Diagnostics to review or communicate a report. Handover shows the responsibility recorded before departure.' | tr }}
    </div>
    @if (loading()) {
      <div class="loading">{{ 'Loading continuing-care records…' | tr }}</div>
    } @else {
      <div class="attention-list">
        @for (p of patients(); track p.id) {
          <article class="attention-item">
            <div>
              <div class="row">
                <v-pet [species]="p.species" />
                <button class="link-button" (click)="selected.set(p.id)">
                  {{ p.animalName }}</button
                ><span class="pill">{{ 'Departed' | tr }} {{ fmt(p.dischargedAt) }}</span>
              </div>
              <p class="muted small" style="margin-top:8px">
                {{ p.ownerName }} · {{ p.attending || ("Attending unassigned" | tr) }}
              </p>
              <div class="reason-list">
                @if (p.pendingVisit) {
                  @if (clinical) {
                    <a
                      class="pill amber"
                      routerLink="/work/result"
                      [queryParams]="{ visit: p.pendingVisit }"
                      >{{ 'Review visit diagnostics →' | tr }}</a
                    >
                  } @else {
                    <span class="pill amber">{{ 'Visit diagnostics pending' | tr }}</span>
                  }
                }
                @for (t of p.tasks; track t.id) {
                  @if (t.status === "scheduled") {
                    <span class="pill amber"
                      >{{ t.name }} {{ '· outcome pending' | tr }}</span
                    >
                  }
                }
                @for (r of p.results; track r.id) {
                  @if (r.status !== "communicated") {
                    <span
                      [class]="
                        'pill ' + (r.status === 'resulted' ? 'amber' : '')
                      "
                      >{{ r.name }} · {{ label(r.status) | tr }}</span
                    >
                  }
                }
              </div>
              <p class="muted small" style="margin-top:10px">
                {{ p.handover
                    ? ("Handover to " | tr) +
                      p.handover.toStaff +
                      (p.handover.acceptedAt
                        ? (" · accepted" | tr)
                        : (" · awaiting acceptance" | tr))
                    : ("Handover not entered" | tr) }}
              </p>
            </div>
            <button class="button small" (click)="selected.set(p.id)">
              {{ 'Continue care' | tr }}
            </button>
          </article>
        } @empty {
          <div class="panel empty-state">
            <h3>
              {{ (error()
                  ? "Continuing care unavailable"
                  : "No continuing-care items on this page") | tr }}
            </h3>
            <p>
              {{ 'Unresolved care and diagnostic work after departure appear here.' | tr }}
            </p>
          </div>
        }
      </div>
    }
    @if (selected(); as id) {
      <vet-patient-drawer
        [admissionId]="id"
        (closed)="selected.set(null); load()"
        (changed)="load()"
      />
    }
  `,
})
export class FollowUpsComponent {
  readonly api = inject(ApiService);
  readonly clinical = ["vet", "nurse", "admin"].includes(
    this.api.session()!.user.role,
  );
  readonly list = new PagedList<Admission>();
  readonly patients = this.list.rows;
  readonly loading = this.list.busy;
  readonly error = this.list.error;
  readonly selected = signal<string | null>(null);
  readonly label = label;
  constructor() {
    this.list.reset("/follow-ups");
    void this.load();
  }
  load() {
    return this.list.load(this.list.page());
  }
  fmt(value: string | null) {
    return dateText(value, this.api.session()?.tenant.timeZone ?? "UTC", true);
  }
}

@Component({
  selector: "vet-shift-summary",
  standalone: true,
  imports: [TranslatePipe, PetComponent, PatientDrawerComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">{{ 'SHIFT CONTINUITY' | tr }}</div>
        <h1>{{ 'Shift summary' | tr }}</h1>
        <p>
          {{ 'An explainable summary assembled from the current inpatient record. Review it with the receiving team.' | tr }}
        </p>
      </div>
      <div class="heading-actions">
        <button
          class="button"
          (click)="store.refresh()"
          [disabled]="store.busy()"
        >
          {{ 'Refresh summary' | tr }}</button
        ><button class="button primary" (click)="print()">{{ 'Print summary' | tr }}</button>
      </div>
    </div>
    @if (store.error()) {
      <div class="notice danger" role="alert" style="margin-bottom:18px">
        {{ store.error() | tr }} {{ 'This summary may be out of date.' | tr }}
      </div>
    }
    @if (store.truncated()) {
      <div class="notice warning" role="alert" style="margin-bottom:18px">
        {{ 'Only' | tr }} {{ store.patients().length }} {{ 'of' | tr }} {{ store.total() }} {{ 'active patients were returned. This summary covers the loaded records only.' | tr }}
      </div>
    }
    <div class="stats">
      <div class="stat">
        <span class="stat-label">{{ 'Current inpatients' | tr }}</span
        ><span class="stat-number">{{ store.patients().length }}</span>
      </div>
      <div class="stat">
        <span class="stat-label">{{ 'No attending assigned' | tr }}</span
        ><span class="stat-number">{{ unassigned() }}</span>
      </div>
      <div class="stat">
        <span class="stat-label">{{ 'Overdue care occurrences' | tr }}</span
        ><span class="stat-number">{{ overdue() }}</span>
      </div>
      <div class="stat">
        <span class="stat-label">{{ 'Handovers to accept' | tr }}</span
        ><span class="stat-number">{{ handovers() }}</span>
      </div>
    </div>
    <section class="panel summary-sheet">
      <div class="row space-between">
        <h2>{{ api.session()!.tenant.name }}</h2>
        <span class="muted small">{{ 'Snapshot' | tr }} {{ updated() }} · {{ zone }}</span>
      </div>
      <p class="muted small" style="margin-top:9px">
        {{ 'Prepared from recorded facts. No AI clinical interpretation or automatic risk score is applied.' | tr }}
      </p>
      @for (p of sorted(); track p.id) {
        <article class="summary-patient">
          <div class="row">
            <v-pet [species]="p.species" />
            <button class="link-button" (click)="selected.set(p.id)">
              {{ p.animalName }}</button
            ><span
              >{{ p.species }} · {{ p.ward }} /
              {{ p.bed || ("bed pending" | tr) }}</span
            ><span
              [class]="
                'pill ' + (p.condition === 'priority_review' ? 'red' : '')
              "
              >{{ label(p.condition) | tr }}</span
            >
          </div>
          <p><strong>{{ 'Reason:' | tr }}</strong> {{ p.reason || ("Not recorded" | tr) }}</p>
          <p>
            <strong>{{ 'Team:' | tr }}</strong> {{ p.attending || ("Attending unassigned" | tr) }} ·
            {{ p.nurse || ("Nurse unassigned" | tr) }}
          </p>
          <p>
            <strong>{{ 'Outstanding:' | tr }}</strong>
            {{ reasons(p).length
                ? translatedReasons(p)
                : ("No operational gaps identified by this view" | tr) }}
          </p>
          <p>
            <strong>{{ 'Diagnostics:' | tr }}</strong> {{ pending(p) }} {{ 'pending result(s),' | tr }}
            {{ review(p) }} {{ 'awaiting clinical review' | tr }}
          </p>
          <p>
            <strong>{{ 'Handover:' | tr }}</strong>
            {{ p.handover
                ? p.handover.fromStaff +
                  (language.rtl() ? " ← " : " → ") +
                  p.handover.toStaff +
                  " · " +
                  (p.handover.acceptedAt ? ("accepted" | tr) : ("awaiting acceptance" | tr))
                : ("Not entered" | tr) }}
          </p>
          @if (p.handover?.note) {
            <p>{{ p.handover!.note }}</p>
          }
        </article>
      } @empty {
        <div class="empty-state">
          <h3>
            {{ (store.busy() ? "Loading…" : "No current inpatient stays") | tr }}
          </h3>
        </div>
      }
    </section>
    @if (selected(); as id) {
      <vet-patient-drawer [admissionId]="id" (closed)="selected.set(null)" />
    }
  `,
})
export class ShiftSummaryComponent {
  readonly api = inject(ApiService);
  readonly store = inject(ClinicalStore);
  readonly selected = signal<string | null>(null);
  readonly label = label;
  readonly pending = pendingResults;
  readonly review = reviewResults;
  readonly sorted = computed(() =>
    [...this.store.patients()].sort(
      (a, b) =>
        Number(b.condition === "priority_review") -
          Number(a.condition === "priority_review") ||
        a.ward.localeCompare(b.ward) ||
        a.animalName.localeCompare(b.animalName),
    ),
  );
  readonly unassigned = computed(
    () => this.store.patients().filter((p) => !p.attending).length,
  );
  readonly overdue = computed(() =>
    this.store
      .patients()
      .reduce((n, p) => n + overdueTasks(p, this.store.clock()).length, 0),
  );
  readonly handovers = computed(
    () =>
      this.store.patients().filter((p) => p.handover && !p.handover.acceptedAt)
        .length,
  );
  get zone(): string {
    return this.api.session()?.tenant.timeZone ?? "UTC";
  }
  updated(): string {
    return this.store.lastSync()
      ? dateText(
          new Date(this.store.lastSync()!).toISOString(),
          this.zone,
          true,
        )
      : "Not synchronized";
  }
  readonly language = inject(PreferencesService);
  translatedReasons(p: Admission): string {
    return this.reasons(p).map(reason => this.language.text(reason))
      .join(this.language.rtl() ? "، " : "; ");
  }

  reasons(p: Admission): string[] {
    return attentionReasons(p, this.store.clock());
  }
  print(): void {
    window.print();
  }
}
