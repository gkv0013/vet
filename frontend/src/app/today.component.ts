import { PreferencesService } from "./preferences.service";
import { TranslatePipe } from "./translate.pipe";
import { BookingAccessComponent } from "./booking.component";
import { completePages } from "./paging";
import {
  Component,
  computed,
  inject,
  signal,
  effect,
  untracked,
} from "@angular/core";
import { RouterLink } from "@angular/router";
import { Practice, Page, Visit, message, dayOffset, isId } from "./practice";
import { attentionReasons, dateText, label, localInput } from "./clinical";
import { ClinicalStore } from "./clinical-store";
import { IconComponent, PetComponent } from "./art.component";
import { PatientDrawerComponent } from "./clinical/patient-drawer.component";
@Component({
  selector: "v-today",
  standalone: true,
  imports: [TranslatePipe,
    BookingAccessComponent,
    RouterLink,
    PetComponent,
    IconComponent,
    PatientDrawerComponent,
  ],
  templateUrl: "./today.component.html",
})
export class TodayComponent {
  readonly ws = inject(Practice);
  readonly store = inject(ClinicalStore);
  readonly zone = this.ws.api.session()!.tenant.timeZone;
  readonly today = computed(() =>
    localInput(new Date(this.store.clock()).toISOString(), this.zone).slice(
      0,
      10,
    ),
  );
  readonly day = computed(() => this.ws.day() || this.today());
  readonly week = computed(() =>
    Array.from({ length: 7 }, (_, i) => dayOffset(this.day(), i - 3)),
  );
  readonly visits = signal<Visit[]>([]);
  readonly loading = signal(true);
  readonly error = signal("");
  readonly more = signal(false);
  readonly stay = signal("");
  readonly saving = signal("");
  readonly filter = signal("");
  readonly increment = (n: number) => n + 1;
  readonly revision = signal(0);
  readonly clinician = computed(() =>
    this.ws.team().filter((s) => s.role === "vet"),
  );
  readonly filtered = computed(() =>
    this.visits().filter(
      (x) => !this.filter() || x.data["clinician_id"] === this.filter(),
    ),
  );
  readonly inClinic = computed(
    () => this.visits().filter((x) => x.status === "arrived").length,
  );
  readonly attention = computed(() =>
    this.store
      .patients()
      .map((p) => ({ p, reasons: attentionReasons(p, this.store.clock()) }))
      .filter((x) => x.reasons.length),
  );
  readonly label = label;
  readonly linked = isId;
  readonly shortcuts = computed(() => {
    const role = this.ws.role();
    if (role === "inventory")
      return [
        ["inventory", "Product catalog"],
        ["purchasing", "Purchasing"],
        ["stock_movements", "Stock movements"],
      ];
    if (role === "billing")
      return [
        ["estimates", "Estimates"],
        ["invoices", "Invoices"],
        ["payments", "Payments"],
      ];
    if (role === "reception")
      return [
        ["waitlist", "Waiting list"],
        ["intake", "Visit intake"],
        ["communications", "Call backs"],
      ];
    return [
      ["consultations", "Clinical notes"],
      ["laboratory", "Laboratory"],
      ["preventive_care", "Preventive care"],
    ];
  });
  constructor() {
    effect((clean) => {
      const day = this.day();
      this.revision();
      this.store.lastSync();
      let stale = false;
      const controller = new AbortController();
      clean(() => {
        stale = true;
        controller.abort();
      });
      if (untracked(this.loaded) !== day) {
        this.loading.set(true);
        this.visits.set([]);
        this.more.set(false);
      }
      void completePages(
        (i) =>
          this.ws.api.get<Page<Visit>>(
            "/schedule/" + day + "?size=500&page=" + i,
            controller.signal,
          ),
        (x) => x.items,
        controller.signal,
      )
        .then((x) => {
          if (stale) return;
          this.visits.set(x.items);
          this.more.set(false);
          this.loaded.set(day);
          this.error.set("");
        })
        .catch((e) => {
          if (!stale) this.error.set(message(e));
        })
        .finally(() => {
          if (!stale) this.loading.set(false);
        });
    });
  }
  private loaded = signal("");
  move(n: number) {
    this.ws.day.set(dayOffset(this.day(), n));
  }
  private readonly language = inject(PreferencesService);
  caption(date: string, short = false) {
    return new Intl.DateTimeFormat(
      this.language.rtl() ? "ar-EG-u-ca-gregory-nu-latn" : "en-GB",
      short
        ? { weekday: "short", timeZone: "UTC" }
        : { month: "long", year: "numeric", timeZone: "UTC" },
    ).format(new Date(date + "T12:00:00Z"));
  }
  time(v: Visit) {
    return dateText(String(v.data["starts_at"]), this.zone);
  }
  clinicianName(v: Visit) {
    return (
      this.ws.team().find((s) => s.id === v.data["clinician_id"])?.name ??
      this.language.text("Unassigned")
    );
  }
  async checkIn(v: Visit) {
    if (this.saving() || !["requested", "confirmed"].includes(v.status)) return;
    this.saving.set(v.id);
    try {
      await this.ws.api.put("/modules/appointments/records/" + v.id, {
        title: v.title,
        version: v.version,
        status: "arrived",
        data: v.data,
      });
      this.revision.update((n) => n + 1);
    } catch (e) {
      this.error.set(message(e));
    } finally {
      this.saving.set("");
    }
  }
}
