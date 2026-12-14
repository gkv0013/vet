import { TranslatePipe } from "./translate.pipe";
import { MasterRow } from "./master-catalog";
import { MasterOptionsComponent } from "./master-options.component";
import {
  Component,
  inject,
  signal,
  input,
  output,
  OnInit,
} from "@angular/core";
import { FormBuilder, ReactiveFormsModule, Validators } from "@angular/forms";
import { Owner, Animal } from "./models";
import { Client, Pet, Practice, message } from "./practice";
import { LookupComponent } from "./lookup.component";
import { ModalComponent } from "./shared/modal.component";
import { localInput } from "./clinical";

@Component({
  selector: "v-register",
  standalone: true,
  imports: [TranslatePipe,
    MasterOptionsComponent,
    ReactiveFormsModule,
    LookupComponent,
    ModalComponent,
  ],
  templateUrl: "./register.component.html",
})
export class RegisterComponent implements OnInit {
  readonly practice = inject(Practice);
  readonly api = this.practice.api;
  readonly initialOwner = input<Client | null>(null);
  readonly ownerOnly = input(false);
  readonly finished = output<Pet>();
  readonly ownerSaved = output<Owner>();
  readonly closed = output<void>();
  readonly linked = signal<Owner | null>(null);
  readonly fresh = signal(false);
  readonly error = signal("");
  readonly created = signal<Pet[]>([]);
  readonly saving = signal(false);
  readonly today = localInput(
    new Date().toISOString(),
    this.api.session()!.tenant.timeZone,
  ).slice(0, 10);
  private fb = inject(FormBuilder);
  readonly owner = this.fb.nonNullable.group({
    name: ["", [Validators.required, Validators.pattern(/\S/)]],
    phone: [""],
    email: ["", Validators.email],
    notes: [""],
  });
  readonly animal = this.fb.nonNullable.group({
    name: ["", [Validators.required, Validators.pattern(/\S/)]],
    species: ["", Validators.required],
    breed: [""],
    sex: [""],
    birthDate: [""],
    weightKg: [
      null as number | null,
      [Validators.min(0.001), Validators.max(100000)],
    ],
    microchip: [""],
    alerts: [""],
  });
  ngOnInit() {
    this.linked.set(this.initialOwner());
    this.fresh.set(this.ownerOnly());
    if (!this.ownerOnly()) void this.loadSpecies();
  }
  readonly speciesNames = signal<string[]>([]);
  readonly speciesError = signal("");
  get defaultSpecies() {
    const names = this.speciesNames();
    return names.includes("Dog") ? "Dog" : (names[0] ?? "");
  }
  async loadSpecies() {
    const session = this.api.session();
    this.speciesError.set("");
    try {
      const rows = await this.api.get<MasterRow[]>("/masters/species");
      if (session !== this.api.session()) return;
      this.speciesNames.set(rows.filter((r) => r.active).map((r) => r.name));
      if (!this.speciesNames().length)
        this.speciesError.set(
          "No active species. Ask an administrator to check Masters.",
        );
      this.animal.controls.species.setValue(this.defaultSpecies);
    } catch (e) {
      this.speciesError.set(message(e));
    }
  }
  async save(another = false) {
    if (this.saving() || !this.practice.canRegister()) return;
    this.error.set("");
    const values = this.animal.getRawValue();
    if (
      !this.ownerOnly() &&
      (this.animal.invalid ||
        !this.speciesNames().includes(values.species) ||
        values.birthDate > this.today)
    ) {
      this.animal.markAllAsTouched();
      this.error.set("Check the animal name, weight and birth date.");
      return;
    }
    if (!this.linked() && (!this.fresh() || this.owner.invalid)) {
      this.owner.markAllAsTouched();
      this.error.set(
        this.fresh()
          ? "Check the owner’s name and email."
          : "Select an owner or choose New owner.",
      );
      return;
    }
    const session = this.api.session();
    this.saving.set(true);
    try {
      let client = this.linked();
      if (!client) {
        client = await this.api.post<Owner>(
          "/owners",
          this.owner.getRawValue(),
        );
        if (session !== this.api.session()) return;
        this.linked.set(client);
        this.fresh.set(false);
        if (this.ownerOnly()) {
          this.ownerSaved.emit(client);
          return;
        }
      }
      const saved = await this.api.post<Animal>("/animals", {
        ...values,
        ownerId: client.id,
        birthDate: values.birthDate || null,
        weightKg: values.weightKg ?? null,
        alerts: values.alerts
          .split("\n")
          .map((v) => v.trim())
          .filter(Boolean),
      });
      if (session !== this.api.session()) return;
      const pet: Pet = {
        ...saved,
        phone: client.phone,
        admissionId: null,
        bed: null,
        ward: null,
      };
      this.created.update((list) => [...list, pet]);
      if (another) {
        this.animal.reset({ species: this.defaultSpecies });
        return;
      }
      this.finished.emit(pet);
    } catch (e) {
      this.error.set(message(e));
    } finally {
      this.saving.set(false);
    }
  }
}
