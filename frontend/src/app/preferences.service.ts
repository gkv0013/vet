import { DOCUMENT, computed, inject, Injectable, signal } from "@angular/core";

// Shared with the standalone video room. Never store patient/session data here.
const languageKey = "vet.language";
type Translate = (key: string) => string;

@Injectable({ providedIn: "root" })
export class PreferencesService {
  private readonly document = inject(DOCUMENT);
  private readonly translator = signal<Translate | null>(null);
  readonly rtl = computed(() => this.translator() !== null);
  readonly loading = signal(false);
  readonly failed = signal(false);

  /** Run before the first render to avoid flashing English on an Arabic reload. */
  restore(): Promise<void> {
    let arabic = false;
    try {
      arabic = this.document.defaultView?.localStorage.getItem(languageKey) === "ar";
    } catch {
      // Storage may be disabled. The picker still works for the current page.
    }
    return this.apply(arabic);
  }

  async toggle(): Promise<void> {
    if (this.loading()) return;
    await this.apply(!this.rtl());
    if (this.failed()) return;
    try {
      this.document.defaultView?.localStorage.setItem(languageKey, this.rtl() ? "ar" : "en");
    } catch {
      // Do not prevent language changes when storage is blocked.
    }
  }

  private async apply(arabic: boolean): Promise<void> {
    this.failed.set(false);
    this.loading.set(true);
    try {
      // Keep the catalog out of the English entry bundle. Change direction only
      // once the translated labels are available.
      const translate = arabic ? (await import("./navigation-ar")).arabicTitle : null;
      this.translator.set(translate);
    } catch {
      this.failed.set(true);
    } finally {
      this.loading.set(false);
    }
    const html = this.document.documentElement;
    html.lang = this.rtl() ? "ar" : "en";
    html.dir = this.rtl() ? "rtl" : "ltr";
    this.document.title = this.text("Veterinary Workspace");
  }

  text(key: string): string {
    return this.translator()?.(key) ?? key;
  }
}
