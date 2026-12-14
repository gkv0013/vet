import { TranslatePipe } from "../translate.pipe";
import {
  Component,
  EventEmitter,
  Input,
  Output,
  OnChanges,
  inject,
  signal,
} from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "../api.service";
import { PagedList, PagerComponent } from "../paging";
import { Admission } from "../models";
import { message } from "../practice";
import { dateText } from "../clinical";

type Reading = {
  id: string;
  at: string;
  actor: string;
  values: Record<string, string | number>;
};
@Component({
  selector: "vet-ward-observations",
  standalone: true,
  imports: [TranslatePipe, FormsModule, PagerComponent],
  template: `
    <h3>{{ 'Ward observations' | tr }}</h3>
    @if (canWrite && !patient.dischargedAt) {
      <form (ngSubmit)="record()">
        <div class="fields">
          @for (f of fields; track f.key) {
            <label
              >{{ f.label | tr }}<input
                type="number"
                [name]="f.key"
                [step]="f.step"
                [min]="f.min"
                [(ngModel)]="draft[f.key]"
            /></label>
          }
          <label class="full"
            >{{ 'Observation note' | tr }}<textarea
              name="note"
              [(ngModel)]="note"
              maxlength="1000"
            ></textarea>
          </label>
        </div>
        <p class="muted">
          {{ 'Enter at least one measurement. Each entry is timestamped and retained. Record corrections as new entries.' | tr }}
        </p>
        <button type="submit" class="button primary" [disabled]="saving()">
          {{ (saving() ? "Recording…" : "Record observations") | tr }}
        </button>
      </form>
    }
    @if (error() || list.error()) {
      <p class="notice danger" role="alert">{{ (error() || list.error()) | tr }}</p>
    }
    <h3>{{ 'Measurement history' | tr }}</h3>
    <vet-pager
      [page]="list.page()"
      [more]="list.more()"
      [count]="list.rows().length"
      [busy]="list.busy()"
      [changed]="list.changed()"
      (go)="list.load($event)"
    />
    @for (row of list.rows(); track row.id) {
      <article class="notice quiet">
        <strong>{{ fmt(row.at, zone, true) }} · {{ row.actor }}</strong>
        <div class="fields">
          @for (f of fields; track f.key) {
            @if (row.values[f.key] != null) {
              <span
                >{{ f.label | tr }} <b>{{ row.values[f.key] }}</b></span
              >
            }
          }
        </div>
        @if (row.values["note"]) {
          <p>{{ row.values["note"] }}</p>
        }
      </article>
    } @empty {
      @if (!list.busy() && !list.error()) {
        <p>{{ 'No measurements yet.' | tr }}</p>
      }
    }
  `,
})
export class WardObservationsComponent implements OnChanges {
  @Input({ required: true }) patient!: Admission;
  @Output() recorded = new EventEmitter<void>();
  readonly api = inject(ApiService);
  readonly canWrite = ["vet", "nurse"].includes(this.api.session()!.user.role);
  readonly zone = this.api.session()!.tenant.timeZone;
  readonly fmt = dateText;
  readonly fields = [
    { key: "weightKg", label: "Weight (kg)", step: "any", min: 0 },
    { key: "temperatureC", label: "Temperature (°C)", step: "any", min: null },
    { key: "pulse", label: "Pulse (beats/min)", step: "1", min: 1 },
    {
      key: "respirations",
      label: "Respirations (breaths/min)",
      step: "1",
      min: 1,
    },
  ];
  readonly list = new PagedList<Reading>();
  readonly saving = signal(false);
  readonly error = signal("");
  draft: Record<string, number | null> = {};
  note = "";
  private path = "";
  ngOnChanges() {
    const path = "/admissions/" + this.patient.id + "/observations";
    if (this.path !== path) {
      this.draft = {};
      this.note = "";
      this.error.set("");
    }
    this.path = path;
    this.list.reset(path);
    void this.list.load();
  }
  async record() {
    if (this.saving()) return;
    this.saving.set(true);
    this.error.set("");
    try {
      const values = Object.fromEntries(
        Object.entries(this.draft).filter(([, v]) => v != null),
      );
      if (!Object.keys(values).length)
        throw new Error("Enter at least one measurement.");
      await this.api.post(this.path, {
        version: this.patient.version,
        ...values,
        note: this.note.trim(),
      });
      this.draft = {};
      this.note = "";
      this.recorded.emit();
    } catch (err) {
      this.error.set(message(err));
    } finally {
      this.saving.set(false);
    }
  }
}
