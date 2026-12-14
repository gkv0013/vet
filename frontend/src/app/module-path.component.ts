import { TranslatePipe } from "./translate.pipe";
import {
  Component,
  inject,
  afterRenderEffect,
  ElementRef,
} from "@angular/core";
import { ActivatedRoute, RouterLink } from "@angular/router";
import { ClinicNavigation } from "./clinic-menu";
import { IconComponent } from "./art.component";

@Component({
  selector: "v-module-path",
  standalone: true,
  imports: [TranslatePipe, RouterLink, IconComponent],
  template: `
    @let here = nav.selected();
    @if (here.area; as area) {
      <nav class="clinic-path" [attr.aria-label]="'Breadcrumb' | tr">
        <a routerLink="/modules"><v-icon name="grid" />{{ 'All modules' | tr }}</a
        ><v-icon name="chevron" />
        @if (here.section; as section) {
          <a
            [routerLink]="nav.hub(area).path"
            [queryParams]="nav.hub(area).params"
            >{{ area.title }}</a
          ><v-icon name="chevron" />
          <span>{{ section.title }}</span>
          @if (here.chart) {
            <v-icon name="chevron" /><span>{{ 'Patient chart' | tr }}</span>
          }
        } @else {
          <span>{{ area.title }}</span>
        }
      </nav>
      @if (here.section && !inVisit() ? here.section : undefined; as section) {
        <nav class="page-switcher" [attr.aria-label]="section.title + (' pages' | tr)">
          @for (p of section.pages; track p.id) {
            <a
              [routerLink]="p.path"
              [queryParams]="p.params"
              [attr.aria-current]="
                here.page === p && !here.chart ? 'page' : null
              "
              >{{ p.title | tr }}
              @if (p.readOnly) {
                <v-icon name="lock" [attr.aria-label]="'View only' | tr" [title]="'View only' | tr" />
              }
            </a>
          }
        </nav>
      }
    }
  `,
})
export class ModulePathComponent {
  private readonly route = inject(ActivatedRoute);
  inVisit() {
    return (
      this.route.snapshot.queryParamMap.has("visit") &&
      this.nav.selected().page?.path.startsWith("/work/")
    );
  }
  readonly nav = inject(ClinicNavigation);
  private readonly host = inject<ElementRef<HTMLElement>>(ElementRef);
  constructor() {
    afterRenderEffect(() => {
      const here = this.nav.selected();
      if (!here.page) return;
      const tabs =
        this.host.nativeElement.querySelector<HTMLElement>(".page-switcher");
      const tab = tabs?.querySelector<HTMLElement>('[aria-current="page"]');
      if (!tab || !tabs || tabs.scrollWidth <= tabs.clientWidth) return;
      const item = tab.getBoundingClientRect(),
        box = tabs.getBoundingClientRect();
      if (item.left < box.left || item.right > box.right)
        tabs.scrollLeft += item.left - box.left - (box.width - item.width) / 2;
    });
  }
}
