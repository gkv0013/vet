import { TranslatePipe } from "./translate.pipe";
import { Practice } from "./practice";
import {
  Component,
  computed,
  inject,
  output,
  signal,
  ElementRef,
  afterRenderEffect,
} from "@angular/core";
import { RouterLink } from "@angular/router";
import { ClinicNavigation, menuSections, searchMenu } from "./clinic-menu";
import { IconComponent } from "./art.component";

@Component({
  selector: "v-clinic-sidebar",
  standalone: true,
  imports: [TranslatePipe, RouterLink, IconComponent],
  templateUrl: "./clinic-sidebar.component.html",
})
export class ClinicSidebarComponent {
  readonly nav = inject(ClinicNavigation);
  readonly ws = inject(Practice);
  private readonly host = inject<ElementRef<HTMLElement>>(ElementRef);
  readonly query = signal("");
  readonly groups = computed(() => menuSections(this.nav.modules()));
  readonly results = computed(() => {
    const query = this.query().trim().toLowerCase();
    if (!query) return [];
    return searchMenu(this.nav.modules(), query)
      .flatMap((area) =>
        area.sections.flatMap((section) =>
          section.pages.map((page) => ({ area, page, section })),
        ),
      )
      .sort(
        (a, b) =>
          Number(b.page.title.toLowerCase().startsWith(query)) -
          Number(a.page.title.toLowerCase().startsWith(query)),
      );
  });
  constructor() {
    afterRenderEffect(() => {
      const selected = this.nav.selected();
      const expanded = this.expanded();
      const filtered = !!this.query().trim();
      const list =
        this.host.nativeElement.querySelector<HTMLElement>(".module-scroll");
      if (!list) return;
      if (filtered || (!selected.area && !expanded)) {
        list.scrollTop = 0;
        return;
      }
      const target =
        list.querySelector<HTMLElement>(".is-open") ??
        list.querySelector<HTMLElement>(".is-current");
      if (!target) return;
      const { top, bottom } = target.getBoundingClientRect();
      const box = list.getBoundingClientRect();
      if (top < box.top + 5 || bottom > box.bottom - 5)
        list.scrollTop += top - box.top - 10;
    });
  }
  firstMatch(event: Event) {
    event.preventDefault();
    this.host.nativeElement
      .querySelector<HTMLAnchorElement>(".menu-hit")
      ?.click();
  }
  clearSearch(input: HTMLInputElement, event?: Event) {
    if (!this.query()) return;
    event?.stopPropagation();
    this.query.set("");
    input.focus();
  }
  retry() {
    void this.ws.loadCatalog().catch(() => {});
  }
  readonly closed = output<void>();
  // An explicit disclosure can be explored without losing the current screen.
  private readonly disclosure = signal<{
    at: ReturnType<ClinicNavigation["selected"]>;
    id: string;
  } | null>(null);
  readonly expanded = computed(() => {
    const pin = this.disclosure();
    return pin?.at === this.nav.selected()
      ? pin.id
      : this.nav.selected().area?.id;
  });
  toggle(id: string) {
    this.disclosure.set({
      at: this.nav.selected(),
      id: this.expanded() === id ? "" : id,
    });
  }
  follow() {
    this.query.set("");
    this.disclosure.set(null);
    this.closed.emit();
  }
}
