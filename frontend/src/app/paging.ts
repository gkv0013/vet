import { TranslatePipe } from "./translate.pipe";
import {
  Component,
  DestroyRef,
  inject,
  input,
  output,
  signal,
} from "@angular/core";
import { ApiService } from "./api.service";

export interface ResultPage<T> {
  items: T[];
  more: boolean;
  revision: string;
}

// Keep the prior page visible on failure. Stale searches must never replace new results.
export class PagedList<T> {
  private readonly api = inject(ApiService);
  private controller?: AbortController;
  private timer?: ReturnType<typeof setTimeout>;
  private revision = "";
  private path = "";
  readonly rows = signal<T[]>([]);
  readonly page = signal(0);
  readonly more = signal(false);
  readonly busy = signal(false);
  readonly error = signal("");
  readonly query = signal("");
  readonly changed = signal(false);

  constructor() {
    inject(DestroyRef).onDestroy(() => this.cancel());
  }
  private cancel() {
    clearTimeout(this.timer);
    this.controller?.abort();
  }
  reset(path: string, q = "") {
    this.cancel();
    this.path = path;
    this.rows.set([]);
    this.page.set(0);
    this.more.set(false);
    this.busy.set(false);
    this.error.set("");
    this.changed.set(false);
    this.query.set(q);
    this.revision = "";
  }
  search(q: string) {
    this.cancel();
    this.query.set(q);
    this.rows.set([]);
    this.more.set(false);
    this.page.set(0);
    this.busy.set(true);
    this.timer = setTimeout(() => void this.load(0), 250);
  }
  async load(page = 0) {
    if (!this.path) return;
    this.cancel();
    const ctl = (this.controller = new AbortController());
    this.busy.set(true);
    this.error.set("");
    try {
      const q = this.query().trim();
      const args = new URLSearchParams({ page: String(page), size: "50" });
      if (q) args.set("q", q);
      const data = await this.api.get<ResultPage<T>>(
        this.path + "?" + args,
        ctl.signal,
      );
      if (ctl.signal.aborted) return;
      if (page === 0) {
        this.changed.set(false);
        this.revision = data.revision;
      } else if (this.revision !== data.revision) this.changed.set(true);
      this.rows.set(data.items);
      this.more.set(data.more);
      this.page.set(page);
    } catch (e) {
      if (!ctl.signal.aborted)
        this.error.set(
          e instanceof Error
            ? e.message
            : "Could not retrieve records. Try again.",
        );
    } finally {
      if (!ctl.signal.aborted) this.busy.set(false);
    }
  }
}

@Component({
  imports: [TranslatePipe],
  selector: "vet-pager",
  standalone: true,
  styles: [
    `
      nav {
        display: flex;
        flex-wrap: wrap;
        align-items: center;
        justify-content: flex-end;
        gap: 10px;
        padding: 12px 16px;
      }
      span {
        margin-inline-end: auto;
        font-size: 0.875rem;
      }
      button {
        min-height: 40px;
      }
    `,
  ],
  template: `
    @if (changed()) {
      <div class="notice warning" role="alert">
        {{ 'Clinic data changed while you were paging.' | tr }}
        <button class="link-button" (click)="go.emit(0)">
          {{ 'Refresh from the first page' | tr }}
        </button>
      </div>
    }
    @if (page() || more()) {
      <nav [attr.aria-label]="'Record pages' | tr">
        <span aria-live="polite"
          >{{ 'Page' | tr }} {{ page() + 1 }} · {{ count() }} {{ 'shown' | tr }}{{ (more() ? " · More records available" : "") | tr }}</span
        >
        <button
          type="button"
          class="button small"
          [disabled]="!page() || busy()"
          (click)="go.emit(page() - 1)"
        >
          {{ 'Previous' | tr }}
        </button>
        <button
          type="button"
          class="button small"
          [disabled]="!more() || busy()"
          (click)="go.emit(page() + 1)"
        >
          {{ 'Next' | tr }}
        </button>
      </nav>
    }
  `,
})
export class PagerComponent {
  readonly page = input.required<number>();
  readonly count = input.required<number>();
  readonly more = input.required<boolean>();
  readonly busy = input(false);
  readonly changed = input(false);
  readonly go = output<number>();
}

// A complete census or schedule feeds several queues and counters. Publish only
// complete snapshots. Retry a changed revision once, then retain the previous view.
export async function completePages<
  P extends { more?: boolean; revision?: number | string },
  T,
>(
  read: (page: number) => Promise<P>,
  rows: (page: P) => T[],
  signal: AbortSignal,
): Promise<{ first: P; items: T[] }> {
  for (let attempt = 0; attempt < 2; attempt++) {
    signal.throwIfAborted();
    const first = await read(0);
    const items = rows(first).slice();
    let part = first,
      index = 0;
    while (part.more) {
      signal.throwIfAborted();
      part = await read(++index);
      if (part.revision !== first.revision) break;
      if (!rows(part).length)
        throw new Error(
          "The server returned an incomplete list. Refresh to try again.",
        );
      items.push(...rows(part));
    }
    if (part.revision === first.revision) return { first, items };
  }
  throw new Error("Records changed during refresh. Please refresh again.");
}
