import { provideZonelessChangeDetection } from "@angular/core";
import { bootstrapApplication } from "@angular/platform-browser";
import { apiContract } from "./app/api-contract";
import { provideHttpClient, withInterceptors } from "@angular/common/http";
import { provideRouter, Routes, withInMemoryScrolling } from "@angular/router";
import { AppComponent } from "./app/app.component";
import { WhiteboardComponent } from "./app/clinical/whiteboard.component";
import { RegistryComponent } from "./app/registry.component";
import {
  AttentionComponent,
  FollowUpsComponent,
  ShiftSummaryComponent,
} from "./app/clinical/work-queues.component";
import { ModulesComponent } from "./app/modules.component";
import { AuditComponent, SettingsComponent } from "./app/workspace.component";

import { TodayComponent } from "./app/today.component";
import { ChartComponent } from "./app/chart.component";
const routes: Routes = [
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
  { path: "today", component: TodayComponent },
  { path: "patient/:id", component: ChartComponent },
  { path: "", redirectTo: "today", pathMatch: "full" },
  { path: "whiteboard", component: WhiteboardComponent },
  { path: "registry", component: RegistryComponent },
  { path: "attention", component: AttentionComponent },
  { path: "follow-ups", component: FollowUpsComponent },
  { path: "shift", component: ShiftSummaryComponent },
  { path: "modules", component: ModulesComponent },
  { path: "audit", component: AuditComponent },
  { path: "settings", component: SettingsComponent },
  { path: "**", redirectTo: "today" },
];
bootstrapApplication(AppComponent, {
  providers: [
    provideZonelessChangeDetection(),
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
