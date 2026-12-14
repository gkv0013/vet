import { TranslatePipe } from "./translate.pipe";
import { Component, computed, inject, signal } from "@angular/core";
import { RouterLink } from "@angular/router";
import { ClinicNavigation, searchMenu } from "./clinic-menu";
import { IconComponent } from "./art.component";

@Component({
  selector: "v-module-directory",
  standalone: true,
  imports: [TranslatePipe, RouterLink, IconComponent],
  templateUrl: "./module-directory.component.html",
})
export class ModuleDirectoryComponent {
  readonly nav = inject(ClinicNavigation);
  readonly viewOnly = computed(
    () => this.area()?.sections[0]?.pages[0]?.readOnly,
  );
  readonly area = computed(() => this.nav.selected().area);
  private readonly filter = signal({ scope: "", query: "" });
  readonly search = computed(() =>
    this.filter().scope === (this.area()?.id ?? "") ? this.filter().query : "",
  );
  readonly visible = computed(() => {
    const area = this.area();
    return searchMenu(area ? [area] : this.nav.modules(), this.search());
  });
  readonly sections = computed(() => this.visible().flatMap((a) => a.sections));
  readonly count = computed(() =>
    this.sections().reduce((sum, s) => sum + s.pages.length, 0),
  );
  find(query: string) {
    this.filter.set({ scope: this.area()?.id ?? "", query });
  }
}
