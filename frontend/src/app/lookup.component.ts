import { PreferencesService } from "./preferences.service";
import { TranslatePipe } from "./translate.pipe";
import {
  Component,
  input,
  output,
  signal,
  inject,
  effect,
  computed,
  untracked,
} from "@angular/core";
import {
  Client,
  Directory,
  Practice,
  Pet,
  PickKind,
  Staff,
  message,
} from "./practice";
export type Choice = Pet | Client | Staff;
@Component({
  imports: [TranslatePipe],
  selector: "v-lookup",
  standalone: true,
  templateUrl: "./lookup.component.html",
  host: {
    "(focusout)": "onBlur($event)",
    "(keydown.escape)": "escape($event)",
  },
})
export class LookupComponent {
  readonly kind = input.required<PickKind>();
  readonly caption = input.required<string>();
  readonly value = input("");
  readonly required = input(false);
  readonly excludeActive = input(false);
  readonly staffRole = input("");
  readonly chosen = output<Choice | null>();
  readonly selected = signal<Choice | null>(null);
  readonly search = new Directory<Pet | Client>();
  readonly practice = inject(Practice);
  private readonly language = inject(PreferencesService);
  readonly opened = signal(false);
  readonly resolving = signal(false);
  readonly error = signal("");
  readonly choices = computed<Choice[]>(() => {
    if (this.kind() === "staff") {
      const q = this.search.query().trim().toLowerCase();
      return this.practice
        .team()
        .filter(
          (s) =>
            (!this.staffRole() || s.role === this.staffRole()) &&
            (s.name + " " + s.role).toLowerCase().includes(q),
        );
    }
    return this.search
      .rows()
      .filter(
        (x) => !this.excludeActive() || !("admissionId" in x) || !x.admissionId,
      );
  });
  constructor() {
    effect((clean) => {
      const value = this.value(),
        kind = this.kind();
      if (kind === "staff") this.practice.team();
      let stale = false;
      clean(() => (stale = true));
      untracked(() => {
        this.error.set("");
        this.resolving.set(false);
        if (value && this.selected()?.id === value) return;
        this.selected.set(null);
        if (!value) return;
        this.resolving.set(true);
        void this.practice
          .byId(value, kind)
          .then((x) => {
            if (!stale) this.selected.set(x ?? null);
          })
          .catch((e) => {
            if (!stale) this.error.set(message(e));
          })
          .finally(() => {
            if (!stale) this.resolving.set(false);
          });
      });
    });
  }
  find(q: string, page = 0, delay = 0) {
    this.opened.set(true);
    if (this.kind() === "staff") {
      this.search.query.set(q);
      return;
    }
    this.search.load(q, page, this.kind() === "owner", undefined, delay);
  }
  choose(x: Choice | null) {
    this.opened.set(false);
    this.selected.set(x);
    this.search.query.set("");
    this.chosen.emit(x);
  }
  details(x: Choice) {
    if ("role" in x) return this.language.text(x.role);
    if ("species" in x)
      return [x.species, x.ownerName, x.phone, x.id.slice(0, 8)]
        .filter(Boolean)
        .join(" · ");
    return x.phone || x.email || x.id.slice(0, 8);
  }
  enter(e: Event) {
    e.preventDefault();
    if (this.choices().length === 1) this.choose(this.choices()[0]);
    else if (!this.opened()) this.find(this.search.query());
  }
  onBlur(e: FocusEvent) {
    if (
      !(e.currentTarget as HTMLElement).contains(e.relatedTarget as Node | null)
    )
      this.opened.set(false);
  }
  escape(e: Event) {
    if (this.opened()) {
      e.stopPropagation();
      e.preventDefault();
      this.opened.set(false);
    }
  }
}
