import { PreferencesService } from "./app/preferences.service";
import { inject, provideAppInitializer, provideZonelessChangeDetection } from "@angular/core";
import { bootstrapApplication } from "@angular/platform-browser";
import { apiContract } from "./app/api-contract";
import { provideHttpClient, withInterceptors } from "@angular/common/http";
import { provideRouter, Routes, withInMemoryScrolling } from "@angular/router";
import { AppComponent } from "./app/app.component";
import { TodayComponent } from "./app/today.component";
const routes: Routes = [
  {
    path: "clinic",
    loadComponent: () =>
      import("./app/clinic.component").then((m) => m.ClinicComponent),
  },
  {
    path: "masters",
    loadComponent: () =>
      import("./app/masters.component").then((m) => m.MastersComponent),
  },
  {
    path: "masters/:kind",
    loadComponent: () =>
      import("./app/masters.component").then((m) => m.MastersComponent),
  },
  {
    path: "work/:kind",
    loadComponent: () =>
      import("./app/work.component").then((m) => m.WorkComponent),
  },
  {
    path: "desk",
    loadComponent: () =>
      import("./app/desk.component").then((m) => m.DeskComponent),
  },
  { path: "today", component: TodayComponent },
  {
    path: "patient/:id",
    loadComponent: () =>
      import("./app/chart.component").then((m) => m.ChartComponent),
  },
  { path: "", redirectTo: "today", pathMatch: "full" },
  {
    path: "whiteboard",
    loadComponent: () =>
      import("./app/clinical/whiteboard.component").then(
        (m) => m.WhiteboardComponent,
      ),
  },
  {
    path: "registry",
    loadComponent: () =>
      import("./app/registry.component").then((m) => m.RegistryComponent),
  },
  {
    path: "attention",
    loadComponent: () =>
      import("./app/clinical/work-queues.component").then(
        (m) => m.AttentionComponent,
      ),
  },
  {
    path: "follow-ups",
    loadComponent: () =>
      import("./app/clinical/work-queues.component").then(
        (m) => m.FollowUpsComponent,
      ),
  },
  {
    path: "shift",
    loadComponent: () =>
      import("./app/clinical/work-queues.component").then(
        (m) => m.ShiftSummaryComponent,
      ),
  },
  {
    path: "modules",
    loadComponent: () =>
      import("./app/modules.component").then((m) => m.ModulesComponent),
  },
  {
    path: "audit",
    loadComponent: () =>
      import("./app/workspace.component").then((m) => m.AuditComponent),
  },
  {
    path: "settings",
    loadComponent: () =>
      import("./app/workspace.component").then((m) => m.SettingsComponent),
  },
  { path: "**", redirectTo: "today" },
];
bootstrapApplication(AppComponent, {
  providers: [
    provideZonelessChangeDetection(),
    provideAppInitializer(() => inject(PreferencesService).restore()),
    provideHttpClient(withInterceptors([apiContract])),
    provideRouter(
      routes,
      withInMemoryScrolling({ scrollPositionRestoration: "enabled" }),
    ),
  ],
}).catch((error) => {
  console.error("Application initialization failed", error);
  document.querySelector("vet-app")!.textContent =
    "The workspace could not start. Reload the page or contact your administrator.";
});
