import { TranslatePipe } from "./translate.pipe";
import { BookingAccessComponent } from "./booking.component";
import { Component, inject, signal, computed, DestroyRef } from "@angular/core";
import { ActivatedRoute, RouterLink } from "@angular/router";
import { takeUntilDestroyed } from "@angular/core/rxjs-interop";
import { Chart, Practice, message, isId } from "./practice";
import { dateText, label, localInput } from "./clinical";
import { IconComponent, PetComponent } from "./art.component";
import { PatientDrawerComponent } from "./clinical/patient-drawer.component";
@Component({
  selector: "v-chart",
  standalone: true,
  imports: [TranslatePipe,
    BookingAccessComponent,
    RouterLink,
    PetComponent,
    IconComponent,
    PatientDrawerComponent,
  ],
  templateUrl: "./chart.component.html",
})
export class ChartComponent {
  readonly ws = inject(Practice);
  readonly api = this.ws.api;
  readonly chart = signal<Chart | null>(null);
  readonly error = signal("");
  readonly section = signal("All");
  readonly busy = signal(false);
  readonly stay = signal("");
  readonly label = label;
  readonly zone = this.api.session()!.tenant.timeZone;
  readonly age = computed(() => {
    const date = this.chart()?.patient.birthDate;
    if (!date) return "Age unknown";
    const today = localInput(new Date().toISOString(), this.zone).slice(0, 10);
    let months =
      (+today.slice(0, 4) - +date.slice(0, 4)) * 12 +
      +today.slice(5, 7) -
      +date.slice(5, 7);
    if (+today.slice(8) < +date.slice(8)) months--;
    return months < 1
      ? "Under 1 month"
      : months < 12
        ? months + " mo"
        : Math.floor(months / 12) + " yr " + (months % 12) + " mo";
  });
  readonly entries = computed(
    () =>
      this.chart()?.events.filter(
        (i) =>
          this.section() === "All" ||
          (this.section() === "Hospital"
            ? !!i.stay
            : this.section() === "Visits"
              ? !!i.workId || ["consultations", "appointments"].includes(i.kind)
              : ["preventive_care", "prevention"].includes(i.kind)),
      ) ?? [],
  );
  readonly vaccine = computed(
    () =>
      this.chart()?.events.find(
        (e) =>
          e.kind === "preventive_care" &&
          e.record?.data["prevention_type"] === "Vaccination",
      )?.record,
  );
  private seq = 0;
  private controller?: AbortController;
  private page = 0;
  readonly loadingMore = signal(false);
  async older() {
    const chart = this.chart();
    if (!chart?.more || this.loadingMore()) return;
    const seq = this.seq;
    this.loadingMore.set(true);
    this.error.set("");
    try {
      const next = await this.api.get<Chart>(
        "/animals/" +
          chart.patient.id +
          "/chart?size=200&page=" +
          (this.page + 1),
        this.controller?.signal,
      );
      if (seq !== this.seq) return;
      if (next.revision !== chart.revision) {
        await this.load(chart.patient.id);
        this.error.set(
          "The timeline changed. The latest records have been refreshed.",
        );
        return;
      }
      this.page++;
      this.chart.set({ ...next, events: [...chart.events, ...next.events] });
    } catch (e) {
      if (seq === this.seq) this.error.set(message(e));
    } finally {
      if (seq === this.seq) this.loadingMore.set(false);
    }
  }
  constructor() {
    inject(DestroyRef).onDestroy(() => {
      this.seq++;
      this.controller?.abort();
    });
    inject(ActivatedRoute)
      .paramMap.pipe(takeUntilDestroyed())
      .subscribe((p) => {
        this.chart.set(null);
        this.section.set("All");
        this.stay.set("");
        void this.load(p.get("id") ?? "");
      });
  }
  async load(id: string) {
    const seq = ++this.seq;
    this.controller?.abort();
    this.controller = new AbortController();
    this.loadingMore.set(false);
    this.page = 0;
    this.error.set("");
    if (!isId(id)) {
      this.error.set("This patient link is invalid.");
      return;
    }
    try {
      const c = await this.api.get<Chart>(
        "/animals/" + id + "/chart",
        this.controller.signal,
      );
      if (seq === this.seq) {
        this.chart.set(c);
        this.ws.selected.set(c.patient);
      }
    } catch (e) {
      if (seq === this.seq) this.error.set(message(e));
    }
  }
  format(iso: string) {
    return (
      dateText(iso, this.zone, true) +
      " · " +
      new Intl.DateTimeFormat(typeof document !== "undefined" && document.documentElement.lang === "ar" ? "ar-EG-u-ca-gregory-nu-latn" : "en", {
        year: "numeric",
        timeZone: this.zone,
      }).format(new Date(iso))
    );
  }
  async changePhoto(file?: File) {
    const p = this.chart()?.patient;
    if (!p || this.busy() || !file) return;
    this.busy.set(true);
    this.error.set("");
    try {
      if (
        !["image/jpeg", "image/png", "image/webp"].includes(file.type) ||
        file.size > 8000000
      )
        throw new Error("Choose a JPEG, PNG or WebP file up to 8 MB.");
      const bitmap = await createImageBitmap(file);
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = 200;
      const w = Math.min(bitmap.width, bitmap.height);
      const ctx = canvas.getContext("2d")!;
      ctx.drawImage(
        bitmap,
        (bitmap.width - w) / 2,
        (bitmap.height - w) / 2,
        w,
        w,
        0,
        0,
        200,
        200,
      );
      bitmap.close();
      const image = canvas.toDataURL("image/jpeg", 0.74);
      if (this.chart()?.patient.id !== p.id) return;
      await this.api.put("/animals/" + p.id + "/portrait", {
        image,
        version: p.version,
      });
      if (this.chart()?.patient.id === p.id) await this.load(p.id);
    } catch (e) {
      this.error.set(message(e));
    } finally {
      this.busy.set(false);
    }
  }
}
