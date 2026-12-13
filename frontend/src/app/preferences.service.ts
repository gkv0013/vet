import { Injectable, signal } from "@angular/core";
@Injectable({ providedIn: "root" })
export class PreferencesService {
  readonly rtl = signal(false);
}
