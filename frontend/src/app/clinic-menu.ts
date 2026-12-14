import { PreferencesService } from "./preferences.service";
import { financeViews } from "./accounting";
import { workGroups, workAccess, workActions } from "./work-menu";
import { masterGroups, masterLists } from "./master-catalog";
import { computed, inject, Injectable } from "@angular/core";
import { NavigationEnd, Router, UrlTree } from "@angular/router";
import { toSignal } from "@angular/core/rxjs-interop";
import { filter, map } from "rxjs";
import { ModuleDefinition, Role } from "./models";
import { Practice, writable } from "./practice";

// The navigation hierarchy describes tasks. Permissions still come from the register's original API group.
export interface ModuleLayout {
  id: string;
  title: string;
  icon: string;
  aliases: string;
  sections: { title: string; pages: [string, string][] }[];
}

export const CLINIC_MENU: ModuleLayout[] = [
  {
    id: "masters",
    title: "Masters",
    icon: "layers",
    aliases: "master data setup configuration reference lists",
    sections: masterGroups.map((g) => ({
      title: g.title,
      pages: g.lists.map(
        (m) => ["master_" + m.key, m.title] as [string, string],
      ),
    })),
  },
  {
    id: "reception",
    title: "Reception",
    icon: "paw",
    aliases: "front desk registration reception scheduling",
    sections: [
      {
        title: "Registration",
        pages: [
          ["directory", "Owners & animals"],
          ["owner_directory", "Owner list"],
          ["animal_groups", "Groups & premises"],
        ],
      },
      {
        title: "Appointments",
        pages: [
          ["schedule", "Today"],
          ["appointments", "Booking register"],
          ["waitlist", "Waitlist"],
          ["intake", "Previsit intake"],
        ],
      },
      {
        title: "Registration records",
        pages: [
          ["clients", "Client authority"],
          ["patients", "Animal records"],
        ],
      },
    ],
  },
  {
    id: "clinical",
    title: "Clinical EMR",
    icon: "note",
    aliases: "opd outpatient ehr doctor visit",
    sections: [
      {
        title: "Consultations",
        pages: [
          ["consultations", "Clinical notes"],
          ["triage", "Triage"],
          ["observations", "Vitals"],
          ["problems", "Diagnoses"],
        ],
      },
      {
        title: "Treatment planning",
        pages: [
          ["care_plans", "Care plans"],
          ["consents", "Consent"],
          ["referrals", "Referrals"],
        ],
      },
      {
        title: "Continuing care",
        pages: [
          ["followups", "Follow-ups"],
          ["preventive_care", "Vaccinations"],
          ["telehealth", "Telehealth"],
          ["end_of_life", "Palliative care"],
        ],
      },
    ],
  },
  {
    id: "inpatient",
    title: "Inpatient",
    icon: "bed",
    aliases: "ipd ward nursing hospital admissions",
    sections: [
      {
        title: "Ward",
        pages: [
          ["whiteboard", "Inpatient whiteboard"],
          ["kennels", "Kennels"],
          ["attention", "Attention queue"],
        ],
      },
      {
        title: "Care records",
        pages: [
          ["inpatient_admissions", "Admission records"],
          ["inpatient_care", "Treatment sheets"],
          ["infection_control", "Infection control"],
        ],
      },
      {
        title: "Handover & discharge",
        pages: [
          ["shift", "Shift summary"],
          ["handovers", "Rounds & handovers"],
          ["discharges", "Discharge records"],
        ],
      },
    ],
  },
  {
    id: "surgery",
    title: "Surgery",
    icon: "surgery",
    aliases: "operating theatre procedures",
    sections: [
      {
        title: "Operating theatre",
        pages: [
          ["surgery", "Surgical procedures"],
          ["anesthesia", "Anesthesia & recovery"],
        ],
      },
      { title: "Dental care", pages: [["dentistry", "Dental charting"]] },
    ],
  },
  {
    id: "diagnostics",
    title: "Diagnostics",
    icon: "lab",
    aliases: "lab pathology radiology tests",
    sections: [
      {
        title: "Investigations",
        pages: [
          ["laboratory", "Laboratory"],
          ["imaging", "Imaging"],
        ],
      },
      {
        title: "Results",
        pages: [["result_reviews", "Review & communication"]],
      },
    ],
  },
  {
    id: "pharmacy",
    title: "Pharmacy",
    icon: "pill",
    aliases: "medicines drugs prescriptions medication",
    sections: [
      {
        title: "Prescribing & supply",
        pages: [
          ["prescriptions", "Prescriptions"],
          ["dispensing", "Dispensing"],
        ],
      },
      {
        title: "Medication records",
        pages: [
          ["medication_administrations", "Administration"],
          ["controlled_drugs", "Controlled medicines"],
        ],
      },
    ],
  },
  {
    id: "inventory",
    title: "Inventory",
    icon: "box",
    aliases: "stock store procurement goods receipt",
    sections: [
      {
        title: "Products & purchasing",
        pages: [
          ["inventory", "Product catalog"],
          ["purchasing", "Purchasing & receipts"],
        ],
      },
      {
        title: "Stock control",
        pages: [
          ["stock_movements", "Stock movements"],
          ["stock_recalls", "Expiry & recalls"],
        ],
      },
    ],
  },
  {
    id: "billing",
    title: "Billing",
    icon: "receipt",
    aliases: "finance payment revenue cashier",
    sections: [
      {
        title: "Billing desk",
        pages: [
          ["estimates", "Estimates"],
          ["invoices", "Invoices & credits"],
          ["payments", "Payments & deposits"],
        ],
      },
      {
        title: "Coverage",
        pages: [
          ["insurance", "Insurance"],
          ["wellness_plans", "Wellness plans"],
        ],
      },
    ],
  },
  {
    id: "specialty",
    title: "Specialty care",
    icon: "follow",
    aliases: "speciality species",
    sections: [
      {
        title: "Long-term care",
        pages: [
          ["chronic_specialty_care", "Chronic care"],
          ["rehabilitation_behavior_nutrition", "Rehabilitation & nutrition"],
          ["reproduction", "Reproduction"],
        ],
      },
      {
        title: "Field services",
        pages: [
          ["farm_health", "Farm health"],
          ["food_chain_restrictions", "Food-chain tracking"],
          ["equine_field_care", "Equine care"],
        ],
      },
      {
        title: "Rescue & wildlife",
        pages: [
          ["shelters", "Shelters"],
          ["exotic_wildlife_aquatic", "Exotic & aquatic care"],
        ],
      },
    ],
  },
  {
    id: "clients",
    title: "Client services",
    icon: "people",
    aliases: "customer owner services",
    sections: [
      {
        title: "Communication",
        pages: [
          ["communications", "Messages & recalls"],
          ["owner_portal", "Owner portal"],
        ],
      },
      {
        title: "Additional services",
        pages: [
          ["boarding_grooming_retail", "Boarding & grooming"],
          ["travel_certificates", "Travel certificates"],
        ],
      },
    ],
  },
  {
    id: "operations",
    title: "Operations",
    icon: "shift",
    aliases: "reports mis staffing quality",
    sections: [
      {
        title: "Staff & facilities",
        pages: [["resources_staffing", "Staffing & resources"]],
      },
      {
        title: "Quality & reports",
        pages: [
          ["quality_incidents", "Incidents"],
          ["reports_quality", "Reports & outcomes"],
        ],
      },
    ],
  },
  {
    id: "admin",
    title: "Administration",
    icon: "tools",
    aliases: "configuration access permissions security settings",
    sections: [
      {
        title: "Workspace setup",
        pages: [
          ["settings", "Workspace"],
          ["configuration_jurisdictions", "Practice settings"],
          ["users_permissions", "Users & roles"],
        ],
      },
      {
        title: "Audit & privacy",
        pages: [
          ["audit", "Activity & audit"],
          ["records_privacy_documents", "Documents & privacy"],
        ],
      },
      {
        title: "Platform",
        pages: [
          ["integrations_sync", "Integrations"],
          ["platform_operations", "Platform operations"],
        ],
      },
    ],
  },
  ...workGroups,
];

interface Destination {
  path: string;
  params: Record<string, string>;
}
const workflows: Record<string, Destination> = {
  ...Object.fromEntries(
    Object.keys(workAccess).map((id) => [
      id,
      { path: "/work/" + id.slice(3), params: {} },
    ]),
  ),
  ...Object.fromEntries(
    masterLists.map((m) => [
      "master_" + m.key,
      { path: "/masters/" + m.key, params: {} },
    ]),
  ),
  ...Object.fromEntries(
    Object.keys(financeViews).map((view) => [
      "desk_" + view,
      { path: "/desk", params: { view } },
    ]),
  ),
  schedule: { path: "/today", params: {} },
  directory: { path: "/registry", params: {} },
  owner_directory: { path: "/registry", params: { view: "owners" } },
  whiteboard: { path: "/whiteboard", params: {} },
  kennels: { path: "/whiteboard", params: { view: "kennels" } },
  attention: { path: "/attention", params: {} },
  shift: { path: "/shift", params: {} },
  followups: { path: "/follow-ups", params: {} },
  audit: { path: "/audit", params: {} },
  settings: { path: "/settings", params: {} },
};
export interface MenuPage extends Destination {
  id: string;
  title: string;
  definition?: ModuleDefinition;
  readOnly: boolean;
  keywords: string;
}
export interface Submodule {
  title: string;
  pages: MenuPage[];
}
export interface ClinicModule {
  id: string;
  title: string;
  icon: string;
  sections: Submodule[];
}
export interface Selection {
  area?: ClinicModule;
  section?: Submodule;
  page?: MenuPage;
  chart?: boolean;
}
// Group related tasks together without changing the existing links or permissions.
const departments = [
  ["Front desk", ["reception", "scheduling", "clients", "engagement"]],
  [
    "Patient care",
    [
      "clinical",
      "services",
      "inpatient",
      "surgery",
      "diagnostics",
      "specialty",
      "animals",
    ],
  ],
  ["Medicines & stock", ["pharmacy", "storesplus", "inventory", "stores"]],
  [
    "Business",
    [
      "billing",
      "pricing",
      "cash",
      "cashplus",
      "commission",
      "finance",
      "financeplus",
    ],
  ],
  [
    "Practice setup",
    ["masters", "sites", "operations", "admin", "engagementplus"],
  ],
] as const;

export function menuSections(modules: ClinicModule[]) {
  const left = new Map(modules.map((area) => [area.id, area]));
  const groups: { title: string; areas: ClinicModule[] }[] = [];
  for (const [title, ids] of departments) {
    const areas = ids.flatMap((id) => {
      const area = left.get(id);
      left.delete(id);
      return area ? [area] : [];
    });
    if (areas.length) groups.push({ title, areas });
  }
  if (left.size) groups.push({ title: "More", areas: [...left.values()] });
  return groups;
}

const synonyms: Record<string, string> = {
  op_shift: "doctor schedule roster rota hours veterinarian",
  op_block: "holidays break absence",
  op_slots: "availability appointment booking calendar",
  op_queue: "check in walk in token",
  op_invoice: "quote estimate billing invoice",
  op_payment: "cashier receipt pay collection",
  op_rule: "commission rate doctor percentage",
  op_earning: "commission payout settlement",
  op_prescription: "prescribe medicine order",
  op_dispense: "dispensing pharmacy",
  op_balance: "inventory quantity available batch",
  op_lot: "goods receipt grn batch",
  op_rate: "price tariff pricing payer insurance",
  op_branch: "location site country currency",
  op_encounter: "medical notes soap consultation",
  op_result: "diagnostics report sign off",
  op_claim: "preauth insurer",
};
export function createMenu(
  catalog: ModuleDefinition[],
  role: Role,
): ClinicModule[] {
  const byId = new Map(catalog.map((d) => [d.id, d]));
  const modules: ClinicModule[] = [];
  for (const area of CLINIC_MENU) {
    const sections: Submodule[] = [];
    for (const section of area.sections) {
      const pages: MenuPage[] = [];
      for (const [id, title] of section.pages) {
        const definition = byId.get(id);
        if (id.startsWith("desk_") && !["admin", "billing"].includes(role))
          continue;
        if (id === "audit" && !["admin", "vet"].includes(role)) continue;
        if (workAccess[id] && !workAccess[id].includes(role)) continue;
        const route = workflows[id];
        if (!route && !definition) continue;
        const keywords = [
          area.title,
          id.startsWith("op_") ? synonyms[id] : area.aliases,
          section.title,
          title,
          id.replaceAll("_", " "),
          definition?.name,
          definition?.group,
          definition?.description,
        ]
          .join(" ")
          .toLowerCase();
        pages.push({
          id,
          title,
          definition,
          keywords,
          readOnly: workActions[id]
            ? !workActions[id].includes(role)
            : area.id === "masters"
              ? role !== "admin"
              : !!definition && !writable(definition.group, role),
          ...(route ?? { path: "/modules", params: { module: id } }),
        });
        byId.delete(id);
      }
      if (pages.length) sections.push({ title: section.title, pages });
    }
    if (sections.length)
      modules.push({
        id: area.id,
        title: area.title,
        icon: area.icon,
        sections,
      });
  }
  // A newer server may supply registers that this client has never seen.
  if (byId.size)
    modules.push({
      id: "other",
      title: "Other modules",
      icon: "grid",
      sections: [
        {
          title: "Registers",
          pages: [...byId.values()].map((definition) => ({
            id: definition.id,
            title: definition.name,
            definition,
            keywords: [
              definition.name,
              definition.group,
              definition.id,
              definition.description,
            ]
              .join(" ")
              .toLowerCase(),
            readOnly: !writable(definition.group, role),
            path: "/modules",
            params: { module: definition.id },
          })),
        },
      ],
    });
  return menuSections(modules).flatMap((group) => group.areas);
}

// Apply only to menu search. User names, record contents and API keys stay exact.
function menuWords(value: string): string {
  return value.toLowerCase().replace(/[\u0640\u064b-\u065f\u0670]/g, "").replace(/[آأإٱ]/g, "ا");
}

export function searchMenu(modules: ClinicModule[], query: string) {
  const words = menuWords(query).trim().split(/\s+/).filter(Boolean);
  if (!words.length) return modules;
  return modules
    .map((area) => ({
      ...area,
      sections: area.sections
        .map((section) => ({
          ...section,
          pages: section.pages.filter((page) =>
            words.every((word) => page.keywords.includes(word)),
          ),
        }))
        .filter((s) => s.pages.length),
    }))
    .filter((a) => a.sections.length);
}
export function resolveMenu(modules: ClinicModule[], url: UrlTree): Selection {
  const path = "/" + (url.root.children["primary"]?.segments[0]?.path ?? "");
  const params = url.queryParamMap;
  if (path === "/masters") {
    const area = modules.find((a) => a.id === "masters");
    const kind = url.root.children["primary"]?.segments[1]?.path;
    if (!kind) return { area };
    for (const section of area?.sections ?? []) {
      const page = section.pages.find((p) => p.id === "master_" + kind);
      if (page) return { area, section, page };
    }
    return { area };
  }
  if (path === "/modules" && !params.has("module"))
    return { area: modules.find((a) => a.id === params.get("area")) };
  const chart = path === "/patient";
  const id =
    path === "/work"
      ? "op_" + url.root.children["primary"]?.segments[1]?.path
      : path === "/modules"
        ? params.get("module")
        : chart
          ? "directory"
          : Object.entries(workflows).find(
              ([, route]) =>
                route.path === path &&
                (route.params["view"] ?? "") === (params.get("view") ?? ""),
            )?.[0];
  for (const area of modules) {
    for (const section of area.sections) {
      const page = section.pages.find((p) => p.id === id);
      if (page) return { area, section, page, chart };
    }
  }
  return {};
}

@Injectable({ providedIn: "root" })
export class ClinicNavigation {
  private readonly ws = inject(Practice);
  private readonly router = inject(Router);
  private readonly url = toSignal(
    this.router.events.pipe(
      filter((event): event is NavigationEnd => event instanceof NavigationEnd),
      map((event) => this.router.parseUrl(event.urlAfterRedirects)),
    ),
    { initialValue: this.router.parseUrl(this.router.url) },
  );
  private readonly preferences = inject(PreferencesService);
  readonly rtl = this.preferences.rtl;
  label(text: string) { return this.preferences.text(text); }
  readonly modules = computed(() => {
    const modules = createMenu(this.ws.catalog(), this.ws.role() ?? "reception");
    if (!this.rtl()) return modules;
    return modules.map(area => ({
      ...area, title: this.label(area.title),
      sections: area.sections.map(section=>({
        ...section, title: this.label(section.title),
        pages: section.pages.map(page=>({
          ...page, title: this.label(page.title),
          keywords: menuWords([
            page.keywords,
            this.label(area.title),
            this.label(section.title),
            this.label(page.title),
            page.definition ? this.label(page.definition.name) : "",
          ].join(" ")),
        })),
      })),
    }));
  });
  hub(area: ClinicModule): Destination {
    return area.id === "masters"
      ? { path: "/masters", params: {} }
      : { path: "/modules", params: { area: area.id } };
  }
  readonly selected = computed(() => resolveMenu(this.modules(), this.url()));
  readonly directory = computed(
    () =>
      !this.selected().area &&
      this.url().root.children["primary"]?.segments[0]?.path === "modules",
  );
  readonly unknownArea = computed(
    () =>
      this.directory() &&
      this.url().queryParamMap.has("area") &&
      !this.url().queryParamMap.has("module"),
  );
}
