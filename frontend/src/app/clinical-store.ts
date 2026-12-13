import { Injectable, inject, signal } from "@angular/core";
import { completePages } from "./paging";
import { ApiService } from "./api.service";
import { Admission, Whiteboard } from "./models";

@Injectable({ providedIn: "root" })
export class ClinicalStore {
  private readonly api = inject(ApiService);
  readonly patients = signal<Admission[]>([]);
  readonly busy = signal(false);
  readonly error = signal("");
  readonly lastSync = signal<number | null>(null);
  readonly clock = signal(Date.now());
  readonly live = signal(false);
  readonly total = signal(0);
  readonly truncated = signal(false);
  private source: EventSource | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private clockTimer: ReturnType<typeof setInterval> | null = null;
  private debounce: ReturnType<typeof setTimeout> | null = null;
  private offset = 0;
  private generation = 0;
  private controller?: AbortController;
  now(): number {
    return Date.now() + this.offset;
  }
  start(): void {
    this.stop();
    void this.refresh();
    this.timer = setInterval(() => void this.refresh(), 30000);
    this.clockTimer = setInterval(
      () => this.clock.set(Date.now() + this.offset),
      10000,
    );
    this.source = new EventSource("/api/events", { withCredentials: true });
    this.source.onopen = () => {
      this.live.set(true);
      void this.refresh();
    };
    this.source.onerror = () => this.live.set(false);
    this.source.addEventListener("changed", () => {
      if (this.debounce) clearTimeout(this.debounce);
      this.debounce = setTimeout(() => void this.refresh(), 200);
    });
  }
  stop(): void {
    this.generation++;
    this.controller?.abort();
    this.source?.close();
    this.source = null;
    if (this.timer) clearInterval(this.timer);
    if (this.clockTimer) clearInterval(this.clockTimer);
    if (this.debounce) clearTimeout(this.debounce);
    this.timer = null;
    this.clockTimer = null;
    this.live.set(false);
    this.patients.set([]);
    this.total.set(0);
    this.truncated.set(false);
    this.lastSync.set(null);
    this.error.set("");
    this.busy.set(false);
  }
  async refresh(): Promise<void> {
    if (!this.api.session() || this.busy()) return;
    this.busy.set(true);
    const generation = this.generation;
    try {
      const controller = (this.controller = new AbortController());
      const { first: data, items } = await completePages(
        (i) =>
          this.api.get<Whiteboard>(
            i ? "/whiteboard?page=" + i + "&size=500" : "/whiteboard",
            controller.signal,
          ),
        (x) => x.patients,
        controller.signal,
      );
      if (
        data.total != null &&
        (data.total !== items.length ||
          new Set(items.map((r) => r.id)).size !== data.total)
      )
        throw new Error(
          "The inpatient census is incomplete. Refresh before relying on this view.",
        );
      if (generation !== this.generation) return;
      this.patients.set(items);
      this.total.set(data.total ?? data.patients.length);
      this.truncated.set(false);
      this.offset = Date.parse(data.serverTime) - Date.now();
      this.clock.set(Date.now() + this.offset);
      this.lastSync.set(Date.parse(data.serverTime));
      this.error.set("");
    } catch (error) {
      if (generation === this.generation)
        this.error.set(
          error instanceof Error
            ? error.message
            : "The whiteboard could not be refreshed.",
        );
    } finally {
      if (generation === this.generation) this.busy.set(false);
    }
  }
}
