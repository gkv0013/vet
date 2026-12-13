import {
  Component,
  computed,
  effect,
  inject,
  input,
  signal,
} from "@angular/core";
import { ApiService } from "./api.service";
import { MasterRow } from "./master-catalog";

// Each mounted field uses its own clinic session. Suggestions never block free-text entry.
@Component({
  selector: "datalist[vMaster]",
  standalone: true,
  template: `@for (entry of options(); track entry.id) {
    <option [value]="entry.name">{{ entry.code }}</option>
  }`,
})
export class MasterOptionsComponent {
  private readonly api = inject(ApiService);
  readonly kind = input.required<string>({ alias: "vMaster" });
  readonly parentName = input("");
  private readonly rows = signal<MasterRow[]>([]);
  readonly options = computed(() => {
    const parent = this.parentName().trim().toLowerCase();
    return this.rows().filter(
      (row) =>
        row.active &&
        (!row.parentId || row.parentName?.toLowerCase() === parent),
    );
  });
  constructor() {
    effect((onCleanup) => {
      const key = this.kind(),
        session = this.api.session();
      this.rows.set([]);
      if (!key || !session) return;
      let current = true;
      onCleanup(() => {
        current = false;
      });
      void this.api
        .get<MasterRow[]>("/masters/" + key)
        .then((rows) => {
          if (current && session === this.api.session()) this.rows.set(rows);
        })
        .catch(() => {
          /* The field remains editable when suggestions are unavailable. */
        });
    });
  }
}
