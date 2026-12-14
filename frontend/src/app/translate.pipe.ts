import { inject, Pipe, PipeTransform } from "@angular/core";
import { PreferencesService } from "./preferences.service";

// Static keys need to update on language changes as well as input changes.
// Apply only to interface copy and known enums, never to clinical free text.
@Pipe({ name: "tr", standalone: true, pure: false })
export class TranslatePipe implements PipeTransform {
  private readonly language = inject(PreferencesService);
  private key = "";
  private translated = "";

  transform(value: unknown): string {
    const key = String(value ?? "");
    if (!this.language.rtl()) return key;
    if (key !== this.key) {
      this.translated = this.language.text(key);
      this.key = key;
    }
    return this.translated;
  }
}
