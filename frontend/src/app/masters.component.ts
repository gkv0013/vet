import { PreferencesService } from "./preferences.service";
import { TranslatePipe } from "./translate.pipe";
import { ApiError, ApiIssuesDirective } from "./api-contract";
import { decimals } from "./work-menu";
import { Component, OnDestroy, computed, inject, signal } from "@angular/core";
import { takeUntilDestroyed } from "@angular/core/rxjs-interop";
import { FormsModule } from "@angular/forms";
import { ActivatedRoute, RouterLink } from "@angular/router";
import { ApiService } from "./api.service";
import { IconComponent, PetComponent } from "./art.component";
import { masterByKey, MasterRow } from "./master-catalog";
import { ModuleDirectoryComponent } from "./module-directory.component";
import { message } from "./practice";
import { ModalComponent } from "./shared/modal.component";

type Draft = Pick<
  MasterRow,
  "code" | "name" | "parentId" | "amount" | "notes" | "active"
>;
@Component({
  selector: "v-masters",
  standalone: true,
  imports: [TranslatePipe,
    ApiIssuesDirective,
    FormsModule,
    RouterLink,
    IconComponent,
    PetComponent,
    ModuleDirectoryComponent,
    ModalComponent,
  ],
  templateUrl: "./masters.component.html",
  styleUrl: "./masters.component.css",
})
export class MastersComponent implements OnDestroy {
  private readonly language = inject(PreferencesService);
  readonly api = inject(ApiService);
  readonly admin = computed(() => this.api.session()?.user.role === "admin");
  readonly kind = signal("");
  readonly digits = computed(() =>
    this.list()?.amount === "price"
      ? decimals(this.api.session()?.tenant.currency || "")
      : 2,
  );
  readonly step = computed(() => 10 ** -this.digits());
  readonly list = computed(() => masterByKey.get(this.kind()));
  readonly parent = computed(() => masterByKey.get(this.list()?.parent ?? ""));
  readonly rows = signal<MasterRow[]>([]);
  readonly parents = signal<MasterRow[]>([]);
  readonly query = signal("");
  readonly status = signal("all");
  readonly page = signal(0);
  readonly size = 20;
  readonly activeCount = signal(0);
  readonly total = signal(0);
  readonly all = signal(0);
  readonly offset = computed(() => this.page() * this.size);
  readonly visible = this.rows;
  readonly loading = signal(false);
  private controller?: AbortController;
  private timer?: ReturnType<typeof setTimeout>;
  change(page = 0, delay = 0) {
    this.sequence++;
    clearTimeout(this.timer);
    this.controller?.abort();
    this.loading.set(true);
    this.timer = setTimeout(() => void this.load(page), delay);
  }
  readonly saving = signal(false);
  readonly error = signal("");
  readonly feedback = signal("");
  readonly fieldError = signal<ApiError | null>(null);
  readonly editError = signal("");
  readonly editing = signal<MasterRow | null>(null);
  readonly draft = signal<Draft | null>(null);
  private sequence = 0;

  constructor() {
    inject(ActivatedRoute)
      .paramMap.pipe(takeUntilDestroyed())
      .subscribe((params) => {
        this.kind.set(params.get("kind") ?? "");
        this.resetFilters();
        this.draft.set(null);
        this.saving.set(false);
        this.rows.set([]);
        this.parents.set([]);
        void this.load();
      });
  }
  ngOnDestroy() {
    clearTimeout(this.timer);
    this.controller?.abort();
    this.sequence++;
  }
  resetFilters() {
    this.query.set("");
    this.status.set("all");
    this.page.set(0);
  }
  async load(page = 0) {
    clearTimeout(this.timer);
    this.controller?.abort();
    const controller = (this.controller = new AbortController());
    const token = ++this.sequence,
      session = this.api.session(),
      list = this.list();
    if (!list || !session) return;
    this.loading.set(true);
    this.error.set("");
    this.feedback.set("");
    const params = new URLSearchParams({
      page: String(page),
      size: String(this.size),
      q: this.query().trim(),
      status: this.status(),
    });
    try {
      const [data, parents] = await Promise.all([
        this.api.get<{
          items: MasterRow[];
          all: number;
          total: number;
          active: number;
        }>("/masters/" + list.key + "?" + params, controller.signal),
        list.parent && this.admin() && !this.parents().length
          ? this.api.get<MasterRow[]>(
              "/masters/" + list.parent,
              controller.signal,
            )
          : this.parents(),
      ]);
      if (token !== this.sequence || session !== this.api.session()) return;
      if (!data.items.length && page > 0) {
        await this.load(0);
        return;
      }
      this.rows.set(data.items);
      this.activeCount.set(data.active);
      this.total.set(data.total);
      this.all.set(data.all);
      this.parents.set(parents);
      this.page.set(page);
    } catch (e) {
      if (token === this.sequence) this.error.set(message(e));
    } finally {
      if (token === this.sequence) this.loading.set(false);
    }
  }
  open(row: MasterRow | null = null) {
    if (!this.admin() || this.saving() || this.loading()) return;
    this.editing.set(row);
    this.fieldError.set(null);
    this.editError.set("");
    this.feedback.set("");
    this.draft.set({
      code: row?.code ?? "",
      name: row?.name ?? "",
      parentId: row?.parentId ?? null,
      amount: row?.amount ?? null,
      notes: row?.notes ?? "",
      active: row?.active ?? true,
    });
  }
  close() {
    if (!this.saving()) this.draft.set(null);
  }
  async save() {
    const draft = this.draft(),
      list = this.list(),
      row = this.editing(),
      session = this.api.session(),
      token = this.sequence;
    if (!draft || !list || !this.admin() || this.saving()) return;
    const data = {
      ...draft,
      name: draft.name.trim(),
      code: draft.code.trim().toUpperCase(),
      notes: draft.notes.trim(),
    };
    if (!data.name || !/^[A-Z0-9][A-Z0-9_.-]{0,31}$/.test(data.code)) {
      this.editError.set(
        "Enter a name and a code starting with a letter or digit. Use letters, numbers, dots, dashes or underscores.",
      );
      return;
    }
    if (
      list.parent &&
      !this.parents().some(
        (p) => p.id === data.parentId && (p.active || !data.active),
      )
    ) {
      const kind = this.parent()!.singular;
      this.editError.set(this.language.rtl() ? "اختر من السجلات النشطة: " + this.language.text(kind) : "Choose an active " + kind + ".");
      return;
    }
    if (
      list.amount &&
      (data.amount === null ||
        data.amount < 0 ||
        data.amount > (list.amount === "percent" ? 100 : 9999999999.999) ||
        Number(data.amount.toFixed(this.digits())) !== data.amount)
    ) {
      this.editError.set(
        list.amount === "percent"
          ? "Enter 0 to 100 with up to two decimals."
          : "Enter a non-negative price with up to " +
              this.digits() +
              " decimal places.",
      );
      return;
    }
    this.saving.set(true);
    this.fieldError.set(null);
    this.editError.set("");
    const path = "/masters/" + list.key;
    try {
      const saved = row
        ? await this.api.put<MasterRow>(path + "/" + row.id, {
            ...data,
            version: row.version,
          })
        : await this.api.post<MasterRow>(path, data);
      if (token !== this.sequence || session !== this.api.session()) return;
      this.draft.set(null);
      this.saving.set(false);
      this.resetFilters();
      this.query.set(saved.code);
      await this.load();
      if (session === this.api.session() && list === this.list())
        this.feedback.set(this.language.rtl()
          ? (row ? "تم تحديث " : "تمت إضافة ") + saved.name
          : saved.name + (row ? " updated." : " added."));
    } catch (e) {
      if (token === this.sequence) {
        this.fieldError.set(e instanceof ApiError ? e : null);
        this.editError.set(message(e));
      }
    } finally {
      if (token === this.sequence) this.saving.set(false);
    }
  }
}
