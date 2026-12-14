import { Component, effect, inject, input, output, signal } from "@angular/core";
import { RouterLink } from "@angular/router";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { TranslatePipe } from "./translate.pipe";
import { ModuleRecord } from "./models";
import { dateText, label } from "./clinical";
import { message } from "./practice";

interface Action { action: string; label: string; work: boolean }
interface Decision {
  by: string;
  at: string;
  id: string;
  version: number;
  state: string;
  note: string;
  result: { records?: number; transactions?: number; batches?: string[] };
}
export interface Transactions {
  step: number;
  version: number;
  actions: Action[];
  work: { id: string; label: string; state: string; kind: string } | null;
  history: Decision[];
}
export function transactionPath(record: ModuleRecord) {
  return `/modules/${record.moduleId}/records/${record.id}/transactions`;
}

@Component({
  selector: "vet-register-transactions",
  standalone: true,
  imports: [RouterLink, TranslatePipe, FormsModule],
  styles: [`
    :host { display:block; margin-block:1rem; overflow-wrap:anywhere }
    section { background:var(--surface,#f6faf9); border:1px solid #c8ddd8; border-radius:12px; padding:1rem }
    h3, p { margin-block:0 .6rem }
    .actions { display:flex; gap:.5rem; flex-wrap:wrap; align-items:center }
    .actions .button { white-space:normal; height:auto; min-height:36px }
    textarea, select { display:block; width:100%; margin-block:.35rem .6rem }
    article { border-block-start:1px solid #c8ddd8; padding-block:.6rem }
    code { user-select:all; overflow-wrap:anywhere; white-space:normal }
  `],
  template: `
    <section>
      <h3>{{ "Transactions" | tr }}</h3>
      @if (loading()) { <p role="status">{{ "Loading…" | tr }}</p> }
      @if (error()) {
        <p role="alert" class="notice danger">{{ error() | tr }}</p>
        <button class="button small" (click)="reload()" [disabled]="busy()">{{ "Refresh" | tr }}</button>
      }
      @if (code()) {
        <p role="status">{{ "Copy this private code now. It is shown only once." | tr }}
          <code dir="ltr">{{ code() }}</code></p>
      }
      @if (view(); as v) {
        @if (v.work; as work) {
          <p><a [routerLink]="['/work', work.kind]" [queryParams]="{ record: work.id }">
            {{ "Open linked work" | tr }} · <bdi>{{ work.label }}</bdi>
          </a> · {{ label(work.state) | tr }}</p>
        }
        @for (entry of v.history; track entry.at) {
          <article>
            <strong>{{ label(entry.state) | tr }}</strong> · {{ "Version" | tr }} {{ entry.version }}
            <p class="muted"><bdi>{{ entry.by }}</bdi> · {{ date(entry.at) }}</p>
            @if (entry.note) { <p><bdi>{{ entry.note }}</bdi></p> }
            @if (entry.result.records !== undefined) {
              <p>{{ "Records" | tr }} {{ entry.result.records }} · {{ "Transactions" | tr }} {{ entry.result.transactions }}</p>
            }
            @if (entry.result.batches; as batches) {
              <p>{{ "Batches" | tr }} · {{ batches.length }}</p>
            }
            <code dir="ltr">{{ entry.id }}</code>
          </article>
        }
        @if (v.version !== record().version) {
          <p role="alert">{{ "Refresh the register before continuing." | tr }}</p>
        } @else if (selected(); as choice) {
          <form (ngSubmit)="submit(choice, v)">
            <h4>{{ choice.label | tr }}</h4>
            <p>{{ "Confirm the source details before continuing. This action is recorded separately." | tr }}</p>
            @if (choice.action === "cashClose") {
              <label>{{ "Branch" | tr }}
                <select name="branch" [(ngModel)]="branch" required [disabled]="busy()">
                  <option [value]="tenant.id">{{ tenant.name }}</option>
                  @for (site of branches(); track site.id) { <option [value]="site.id">{{ site.name }}</option> }
                </select>
              </label>
              <label>{{ "Date" | tr }} <input type="date" name="day" [(ngModel)]="day" required [disabled]="busy()" /></label>
              <label>{{ "Opening cash" | tr }} <input inputmode="decimal" name="opening" [(ngModel)]="opening" required [disabled]="busy()" /></label>
            }
            @if (choice.action === "schedule") {
              <label>{{ "Task type" | tr }}
                <select name="type" [(ngModel)]="taskKind" required [disabled]="busy()">
                  <option value="">—</option>
                  @for (k of taskKinds; track k) { <option [value]="k">{{ label(k) | tr }}</option> }
                </select>
              </label>
            }
            <label>{{ "Decision or reference" | tr }}
              <textarea name="decision" [(ngModel)]="note" required maxlength="600" rows="2" [disabled]="busy()"></textarea>
            </label>
            <div class="actions">
              <button class="button primary" type="submit"
                [disabled]="busy() || note.trim().length < 2 || (choice.action === 'schedule' && !taskKind)
                  || (choice.action === 'cashClose' && (!day || !opening))">
                {{ choice.label | tr }}
              </button>
              <button class="button" type="button" [disabled]="busy()" (click)="selected.set(null)">{{ "Cancel" | tr }}</button>
            </div>
          </form>
        } @else {
          @if (v.actions.length) {
            <p class="muted">{{ "Review the saved details, then choose an action." | tr }}</p>
          } @else if (!v.history.length) {
            <p class="muted">{{ "No actions available for this record and role." | tr }}</p>
          }
          <div class="actions">
            @for (choice of v.actions; track choice.action) {
              @if (choice.work) {
                <a class="button primary small" [routerLink]="['/work',choice.action]"
                  [queryParams]="{ fromModule: record().moduleId, source: record().id, sourceVersion: v.version }">
                  {{ "Review transaction" | tr }} · {{ choice.label | tr }}
                </a>
              } @else {
                <button class="button small" (click)="choose(choice)">{{ choice.label | tr }}</button>
              }
            }
          </div>
        }
      }
    </section>
  `,
})
export class RegisterTransactionsComponent {
  readonly api = inject(ApiService);
  readonly record = input.required<ModuleRecord>();
  readonly branches = input<{id:string; name:string}[]>([]);
  readonly tenant = this.api.session()!.tenant;
  branch = this.tenant.id;
  day = "";
  opening = "";
  readonly changed = output<void>();
  readonly view = signal<Transactions | null>(null);
  readonly selected = signal<Action | null>(null);
  readonly error = signal("");
  readonly code = signal("");
  readonly busy = signal(false);
  readonly loading = signal(false);
  readonly label = label;
  readonly taskKinds = ["medication","procedure","observation","feeding","communication","other"];
  private generation = 0;
  note = "";
  taskKind = "";
  constructor() {
    effect((cleanup) => {
      const record = this.record();
      this.code.set("");
      this.busy.set(false);
      void this.reload(record);
      cleanup(() => { this.generation++; });
    });
  }
  date(at: string) { return dateText(at, this.api.session()!.tenant.timeZone, true); }
  choose(choice: Action) {
    this.note = "";
    this.day = "";
    this.opening = "";
    this.taskKind = "";
    this.error.set("");
    this.selected.set(choice);
  }
  async reload(record = this.record()) {
    const seq = ++this.generation;
    this.selected.set(null);
    this.view.set(null);
    this.error.set("");
    this.loading.set(true);
    try {
      const v = await this.api.get<Transactions>(transactionPath(record));
      if (seq === this.generation) this.view.set(v);
    } catch (e) {
      if (seq === this.generation) this.error.set(message(e));
    } finally {
      if (seq === this.generation) this.loading.set(false);
    }
  }
  async submit(choice: Action, view: Transactions) {
    if (this.busy() || this.note.trim().length < 2 || choice !== this.selected()) return;
    const seq = this.generation;
    this.busy.set(true);
    this.error.set("");
    try {
      const result = await this.api.post<{code?: string}>(transactionPath(this.record()), {
        version: view.version, step: view.step, action: choice.action, note: this.note.trim(),
        ...(choice.action === "schedule" ? {taskKind: this.taskKind} : {}),
        ...(choice.action === "cashClose" ? {branch: this.branch, day: this.day, opening: this.opening} : {}),
      });
      if (seq !== this.generation) return;
      this.code.set(result.code ?? "");
      this.changed.emit();
      this.busy.set(false);
      await this.reload();
    } catch (e) {
      if (seq === this.generation) {
        this.error.set(message(e));
        this.busy.set(false);
      }
    }
  }
}
