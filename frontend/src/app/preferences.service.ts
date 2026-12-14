import { DOCUMENT, effect, inject, Injectable, signal } from "@angular/core";
import { arabicTitle } from "./navigation-ar";

// Shared with the standalone video room. Never store patient/session data here.
const languageKey = "vet.language";

function savedLanguage(doc: Document): boolean {
  try {
    return doc.defaultView?.localStorage.getItem(languageKey) === "ar";
  } catch {
    return false;
  }
}

@Injectable({ providedIn: "root" })
export class PreferencesService {
  private readonly document = inject(DOCUMENT);
  readonly rtl = signal(savedLanguage(this.document));

  constructor() {
    effect(() => {
      const rtl = this.rtl();
      const lang = rtl ? "ar" : "en";
      const html = this.document.documentElement;
      html.lang = lang;
      html.dir = rtl ? "rtl" : "ltr";
      this.document.title = this.text("Veterinary Workspace");
      try {
        this.document.defaultView?.localStorage.setItem(languageKey, lang);
      } catch {
        // In private contexts the selection still works for the current tab.
      }
    });
  }

  text(key: string): string {
    return this.rtl() ? arabicTitle(key) : key;
  }
}
