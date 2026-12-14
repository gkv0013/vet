import { TranslatePipe } from "./translate.pipe";
import { takeUntilDestroyed } from "@angular/core/rxjs-interop";
import { Component, inject, signal } from "@angular/core";
import { Router, RouterLink, ActivatedRoute } from "@angular/router";
import { Client, Directory, Pet, Practice } from "./practice";
import { RegisterComponent } from "./register.component";
import { IconComponent, PetComponent } from "./art.component";
import { Owner } from "./models";

@Component({
  selector: "vet-registry",
  standalone: true,
  imports: [TranslatePipe, RouterLink, RegisterComponent, PetComponent, IconComponent],
  templateUrl: "./registry.component.html",
})
export class RegistryComponent {
  readonly practice = inject(Practice);
  private router = inject(Router);
  readonly directory = new Directory<Pet | Client>();
  private ownerId?: string;
  readonly cards = signal(false);
  readonly owners = signal(false);
  readonly household = signal<Client | null>(null);
  readonly registration = signal<"owner" | "patient" | null>(null);
  readonly initialOwner = signal<Client | null>(null);
  constructor() {
    let seq = 0;
    inject(ActivatedRoute)
      .queryParamMap.pipe(takeUntilDestroyed())
      .subscribe((params) => {
        const n = ++seq,
          owner = params.get("owner");
        this.ownerId = owner || undefined;
        this.registration.set(null);
        if (this.household()?.id !== owner) this.household.set(null);
        this.owners.set(!owner && params.get("view") === "owners");
        this.load();
        if (owner && !this.household())
          void this.practice
            .byId(owner, "owner")
            .then((c) => {
              if (n !== seq) return;
              if (c && "petCount" in c) this.household.set(c);
              else this.directory.error.set("This owner is unavailable.");
            })
            .catch(() => {
              if (n === seq) this.directory.error.set("Unable to open owner.");
            });
      });
  }
  load(q = "", page = 0, delay = 0) {
    this.directory.load(q, page, this.owners(), this.ownerId, delay);
  }
  showDirectory() {
    void this.router.navigate(["/registry"]);
  }
  showFamily(client: Client) {
    this.household.set(client);
    void this.router.navigate(["/registry"], {
      queryParams: { owner: client.id },
    });
  }
  add(c: Client | null = null) {
    this.initialOwner.set(c ?? this.household());
    this.registration.set("patient");
  }
  added(owner: Owner) {
    this.registration.set(null);
    this.showFamily({ ...owner, petCount: 0 });
  }
  open(p: Pet) {
    this.practice.selected.set(p);
    void this.router.navigate(["/patient", p.id]);
  }
}
