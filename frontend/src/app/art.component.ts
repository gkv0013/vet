import { Component, Input } from "@angular/core";
const paths: Record<string, string> = {
  layers: "M12 3 2 8l10 5 10-5-10-5ZM2 12l10 5 10-5M2 16l10 5 10-5",
  clinic: "M4 21V5q0-2 2-2h12q2 0 2 2v16H4ZM9 9h6m-3-3v6m-3 9v-5h6v5",
  clock: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0M12 7v5l3 2",
  refresh: "M20 5v5h-5M4 19v-5h5M20 10a8 8 0 0 0-15-2M4 14a8 8 0 0 0 15 2",
  warning: "M10 4a2.25 2.25 0 0 1 4 0l8 14q1 3-2 3H4q-3 0-2-3ZM12 9v4m0 3.5v.3",
  user: "M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0ZM4 21a8 7 0 0 1 16 0Z",
  heart: "M12 21 3 12C-2 6 6-1 12 6c6-7 14 0 9 6ZM5 13h4l2-4 3 7 1-3h4",
  list: "M3 6h2m4 0h12M3 12h2m4 0h12M3 18h2m4 0h12",
  file: "M5 2h10l5 5v15H5zM14 2v6h6M9 12h7m-7 4h5",
  today: "M3 5h18v16H3z M3 10h18 M8 3v4 M16 3v4 M8 14h2m4 0h2m-8 3h2",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0z M15 15l6 6",
  paw: "M6 8a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M11 5a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M17 5a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M22 8a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M12 10c-3 0-4 3-6 5-3 4 0 7 3 6q3-2 6 0c3 1 6-2 3-6-2-2-3-5-6-5z",
  bed: "M3 4v16m18-8v8M3 16h18M4 12h7V7h6q4 0 4 5v1H3m5-4a2 2 0 1 1-4 0 2 2 0 1 1 4 0",
  bell: "M4 17h16l-2-3V9a6 6 0 1 0-12 0v5zM10 20q2 3 4 0M12 2v1",
  chevron: "M9 5l7 7-7 7",
  lock: "M5 11h14v10H5zM8 11V7a4 4 0 0 1 8 0v4M12 15v2",
  lab: "M8 3h8M10 3v7l-7 10q0 1 2 1h14q2 0 2-1L14 10V3M7 15h10",
  surgery: "M4 4l10 10m-4-4 4-4 7 7-4 4M6 13l-3 7 7-3 5-5M5 5l3-3",
  pill: "M4 12l8-8a5.7 5.7 0 0 1 8 8l-8 8a5.7 5.7 0 0 1-8-8zM8 8l8 8",
  box: "M3 7l9-5 9 5v10l-9 5-9-5z M3 7l9 5 9-5M12 22V12M8 4l9 5",
  receipt: "M5 3h14v18l-4-2-3 2-3-2-4 2zM9 8h6M9 12h6M9 16h3",
  people:
    "M13 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0M2 21a7 7 0 0 1 14 0M17 5a4 4 0 0 1 0 7M18 15q4 1 4 6",
  grid: "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z",
  follow: "M3 12h5l3-8 4 16 3-8h3",
  shift: "M4 6h16v15H4z M9 3h6v5H9z M8 12h8m-8 4h5",
  audit: "M4 6v5h5M4 11a8 8 0 1 1 2 7M12 8v5l3 2",
  tools: "M4 7h4m4 0h8M8 5h4v4H8zM4 17h8m4 0h4m-8-2h4v4h-4z",
  plus: "M12 5v14M5 12h14",
  menu: "M4 6h16M4 12h16M4 18h16",
  arrow: "M5 12h14m-6-6 6 6-6 6",
  note: "M20 12v8H4V4h8 M9 15l1-4L19 2l3 3-9 9z",
  close: "M6 6l12 12M6 18 18 6",
  exit: "M10 4H4v16h6m-1-8h12m-5-5 5 5-5 5",
};
@Component({
  selector: "v-icon",
  standalone: true,
  template: `<svg
    viewBox="0 0 24 24"
    fill="none"
    stroke="currentColor"
    stroke-width="1.8"
    stroke-linecap="round"
    stroke-linejoin="round"
    aria-hidden="true"
  >
    <path [attr.d]="paths[name]" />
  </svg>`,
})
export class IconComponent {
  @Input() name = "paw";
  readonly paths = paths;
}
@Component({
  selector: "v-pet",
  standalone: true,
  imports: [IconComponent],
  host: { "aria-hidden": "true", "[attr.data-species]": "kind" },
  template: `@if (kind === "other") {
    <v-icon name="paw" />
  }`,
})
export class PetComponent {
  @Input() species: string | null = "";
  @Input() breed?: string | null;
  get kind() {
    switch ((this.species || "").trim().toLowerCase()) {
      case "cat":
      case "feline":
        return "cat";
      case "dog":
      case "canine":
        return /retriever|labrador/i.test(this.breed ?? "")
          ? "retriever"
          : "dog";
      case "rabbit":
      case "bunny":
        return "rabbit";
      case "bird":
      case "avian":
      case "budgie":
      case "parrot":
      case "parakeet":
        return "bird";
      case "equine":
      case "horse":
      case "pony":
        return "horse";
      default:
        return "other";
    }
  }
}
