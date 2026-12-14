import { TranslatePipe } from "./translate.pipe";
import { ClinicNavigation, searchMenu } from "./clinic-menu";
import { Component, inject, computed, output } from "@angular/core";
import { RouterLink } from "@angular/router";
import { Practice, Directory, Client, Pet } from "./practice";
import { PetComponent, IconComponent } from "./art.component";
import { ModalComponent } from "./shared/modal.component";
@Component({
  selector: "v-finder",
  standalone: true,
  imports: [TranslatePipe, RouterLink, PetComponent, IconComponent, ModalComponent],
  templateUrl: "./finder.component.html",
})
export class FinderComponent {
  readonly practice = inject(Practice);
  readonly patients = new Directory();
  readonly owners = new Directory<Client>();
  readonly closed = output<void>();
  readonly add = output<void>();
  readonly pick = output<Pet>();
  readonly actions = computed(() =>
    [
      ["All modules", "/modules", ""],
      ["Book appointment", "/modules", "appointments"],
      ["Find an owner or animal", "/registry", ""],
      ["Inpatient whiteboard", "/whiteboard", ""],
      ["Attention queue", "/attention", ""],
      ["Clinic schedule", "/today", ""],
      ...(this.practice.clinical()
        ? [["Start consultation", "/modules", "consultations"]]
        : []),
    ].filter((a) =>
      a[0].toLowerCase().includes(this.patients.query().trim().toLowerCase()),
    ),
  );
  readonly nav = inject(ClinicNavigation);
  readonly matches = computed(() => {
    const q = this.patients.query().trim();
    return q ? searchMenu(this.nav.modules(), q) : [];
  });
  constructor() {
    this.find("");
  }
  find(s: string) {
    this.patients.load(s, 0, false, undefined, 150);
    this.owners.load(s, 0, true, undefined, 150);
  }
  move(e: Event, step: number) {
    e.preventDefault();
    const root = e.currentTarget as HTMLElement;
    const items = Array.from(
      root.querySelectorAll<HTMLElement>("input,.v-option"),
    );
    const n = items.indexOf(document.activeElement as HTMLElement);
    items[(n + step + items.length) % items.length]?.focus();
  }
  first(e: Event) {
    if (this.patients.busy() || this.owners.busy()) return;
    const root = (e.target as HTMLElement).closest(".finder");
    const first = root?.querySelector<HTMLElement>(".v-option");
    const pages = root?.querySelectorAll<HTMLElement>("[data-page]");
    const target =
      first?.classList.contains("finder-module") && pages?.length === 1
        ? pages[0]
        : first;
    target?.click();
  }
}
