import {
  Injectable,
  computed,
  inject,
  signal,
  DestroyRef,
} from "@angular/core";
import { ApiService } from "./api.service";
import { Animal, Owner, ModuleRecord, ModuleDefinition, Role } from "./models";

export interface Pet extends Animal {
  phone: string;
  admissionId: string | null;
  bed: string | null;
  ward: string | null;
  portrait?: string;
}
export interface Client extends Owner {
  petCount: number;
}
export interface Entry {
  workId?: string | null;
  visitId?: string | null;
  at: string;
  kind: string;
  title: string;
  detail: string;
  stay: string | null;
  record: ModuleRecord | null;
}
export interface Chart {
  revision?: string;
  patient: Pet;
  events: Entry[];
  more: boolean;
}
export interface Visit extends ModuleRecord {
  patientName: string | null;
  ownerName: string | null;
  species: string | null;
}
export interface Page<T> {
  revision?: string;
  items: T[];
  more: boolean;
}
export interface Staff {
  id: string;
  name: string;
  role: Role;
  email: string;
}
export function message(e: unknown) {
  return e instanceof Error ? e.message : "Unable to load. Try again.";
}
export function writable(group: string, role: Role) {
  if (role === "admin") return true;
  switch (group) {
    case "Finance":
      return role === "billing";
    case "Stock and procurement":
      return role === "inventory";
    case "Platform and governance":
      return false;
    case "Access and identity":
    case "Client services":
    case "Practice operations":
      return true;
    default:
      return ["vet", "nurse"].includes(role);
  }
}
export type PickKind = "patient" | "owner" | "staff";
export function lookup(key: string): PickKind | null {
  if (["patient_id", "dam_patient_id", "sire_patient_id"].includes(key))
    return "patient";
  if (key === "owner_id" || key === "client_id" || key.endsWith("_client_id"))
    return "owner";
  if (
    /(^|_)(staff|clinician)_id$/.test(key) ||
    ["anesthetic_lead_id", "authorized_issuer_id"].includes(key)
  )
    return "staff";
  return null;
}
export function prettyField(label: string) {
  return label.replace(/\s+ID$/i, "").replace(/\s+identifier$/i, "");
}
export function dayOffset(ymd: string, n: number) {
  const d = new Date(ymd + "T12:00:00Z");
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
export function timeSlot(day: string, time: string) {
  return day + "T" + time;
}
export function nextSlot(local: string) {
  const minutes =
    Number(local.slice(11, 13)) * 60 + Number(local.slice(14, 16));
  const slot = (Math.floor(minutes / 15) + 1) * 15;
  return timeSlot(
    slot >= 1440 ? dayOffset(local.slice(0, 10), 1) : local.slice(0, 10),
    String(Math.floor(slot / 60) % 24).padStart(2, "0") +
      ":" +
      String(slot % 60).padStart(2, "0"),
  );
}
@Injectable({ providedIn: "root" })
export class Practice {
  readonly api = inject(ApiService);
  readonly role = computed(() => this.api.session()?.user.role);
  readonly canRegister = computed(() =>
    ["admin", "reception", "vet", "nurse"].includes(this.role() ?? ""),
  );
  readonly visitPage = computed(() => {
    switch (this.role()) {
      case "vet":
      case "nurse":
      case "admin":
        return "encounter";
      case "reception":
        return "queue";
      case "billing":
        return "invoice";
      case "inventory":
        return "dispense";
      default:
        return null;
    }
  });
  readonly clinical = computed(() =>
    ["vet", "nurse", "admin"].includes(this.role() ?? ""),
  );
  readonly catalog = signal<ModuleDefinition[]>([]);
  readonly team = signal<Staff[]>([]);
  readonly selected = signal<Pet | null>(null);
  readonly error = signal("");
  readonly notice = signal("");
  readonly day = signal("");
  readonly drafts = signal<
    {
      id: string;
      key: string;
      value: {
        title: string;
        status: string;
        data: Record<string, string | number | boolean | null>;
      };
      pet: Pet | null;
    }[]
  >([]);
  discard(id: string) {
    this.drafts.update((rows) => rows.filter((r) => r.id !== id));
  }
  private generation = 0;
  private catalogRequest?: Promise<ModuleDefinition[]>;
  readonly menuError = signal("");
  loadCatalog(): Promise<ModuleDefinition[]> {
    if (this.catalog().length) return Promise.resolve(this.catalog());
    if (this.catalogRequest) return this.catalogRequest;
    const gen = this.generation;
    this.menuError.set("");
    this.catalogRequest = this.api
      .get<ModuleDefinition[]>("/modules")
      .then((rows) => {
        if (gen === this.generation) this.catalog.set(rows);
        return rows;
      })
      .catch((err) => {
        if (gen === this.generation) this.menuError.set(message(err));
        throw err;
      })
      .finally(() => {
        if (gen === this.generation) this.catalogRequest = undefined;
      });
    return this.catalogRequest;
  }
  reset() {
    const gen = ++this.generation;
    this.selected.set(null);
    this.day.set("");
    this.notice.set("");
    this.drafts.set([]);
    this.team.set([]);
    this.catalog.set([]);
    this.catalogRequest = undefined;
    this.menuError.set("");
    this.error.set("");
    if (!this.api.session() || this.api.session()?.user.deskBranch) return;
    void this.loadCatalog().catch(() => {
      /* The navigation displays the retry option. */
    });
    void this.api
      .get<Staff[]>("/staff")
      .then((team) => {
        if (gen === this.generation) this.team.set(team);
      })
      .catch((err) => {
        if (gen === this.generation) this.error.set(message(err));
      });
  }
  search<T extends Client | Pet>(
    q: string,
    page = 0,
    owners = false,
    ownerId?: string,
    animalId?: string,
    signal?: AbortSignal,
  ) {
    return this.api.post<Page<T>>(
      "/directory/search",
      {
        q,
        page,
        owners,
        ownerId,
        animalId,
      },
      undefined,
      signal,
    );
  }
  async byId(id: string, kind: PickKind) {
    if (kind === "staff") return this.team().find((s) => s.id === id);
    if (!isId(id)) return undefined;
    const owners = kind === "owner";
    const r = await this.search<Client | Pet>(
      "",
      0,
      owners,
      owners ? id : undefined,
      owners ? undefined : id,
    );
    return r.items[0];
  }
}
export function isId(value: unknown): value is string {
  return (
    typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
      value,
    )
  );
}
// Each instance owns its request generation. Late results cannot replace a newer query.
export class Directory<T extends Pet | Client = Pet> {
  private practice = inject(Practice);
  private seq = 0;
  private timer?: ReturnType<typeof setTimeout>;
  private controller?: AbortController;
  readonly query = signal("");
  readonly rows = signal<T[]>([]);
  readonly page = signal(0);
  readonly more = signal(false);
  readonly busy = signal(false);
  readonly error = signal("");
  constructor() {
    inject(DestroyRef).onDestroy(() => {
      this.seq++;
      this.controller?.abort();
      clearTimeout(this.timer);
    });
  }
  load(q = "", page = 0, owners = false, ownerId?: string, delay = 0) {
    const seq = ++this.seq;
    this.controller?.abort();
    const controller = (this.controller = new AbortController());
    clearTimeout(this.timer);
    this.query.set(q);
    this.busy.set(true);
    this.error.set("");
    this.more.set(false);
    this.page.set(page);
    this.rows.set([]);
    this.timer = setTimeout(async () => {
      try {
        const data = await this.practice.search<T>(
          q.trim(),
          page,
          owners,
          ownerId,
          undefined,
          controller.signal,
        );
        if (seq === this.seq) {
          this.rows.set(data.items);
          this.more.set(data.more);
        }
      } catch (e) {
        if (seq === this.seq) this.error.set(message(e));
      } finally {
        if (seq === this.seq) this.busy.set(false);
      }
    }, delay);
  }
}
