import { TranslatePipe } from "./translate.pipe";
import { DeskComponent } from "./desk.component";
import { ClinicComponent } from "./clinic.component";
import { ClinicPublicComponent } from "./clinic-public.component";
import { OwnerBookingComponent } from "./booking.component";
import { ClinicSidebarComponent } from "./clinic-sidebar.component";
import { ModulePathComponent } from "./module-path.component";
import { Practice, Pet } from "./practice";
import { FinderComponent } from "./finder.component";
import { RegisterComponent } from "./register.component";
import { IconComponent, PetComponent } from "./art.component";
import { Router } from "@angular/router";
import { Component, effect, inject, signal, untracked } from "@angular/core";
import { RouterLink, RouterOutlet } from "@angular/router";
import { FormBuilder, ReactiveFormsModule, Validators } from "@angular/forms";
import { ApiService } from "./api.service";
import { ClinicalStore } from "./clinical-store";
import { PreferencesService } from "./preferences.service";

@Component({
  selector: "vet-app",
  standalone: true,
  host: {
    "(document:keydown.control.k)": "quick($event)",
    "(document:keydown.meta.k)": "quick($event)",
    "(document:keydown.escape)": "closeNav()",
    "(window:resize)": "checkWidth()",
  },
  imports: [TranslatePipe,
    OwnerBookingComponent,
    FinderComponent,
    RegisterComponent,
    IconComponent,
    PetComponent,
    RouterOutlet,
    RouterLink,
    ClinicSidebarComponent,
    DeskComponent,
    ClinicComponent,
    ClinicPublicComponent,
    ModulePathComponent,
    ReactiveFormsModule,
  ],
  template: `
    @if (preferences.failed()) {
      <div class="notice danger" role="alert">
        <span lang="ar" dir="rtl">تعذر تحميل العربية. تحقق من الاتصال وحاول مجددًا.</span>
        <span lang="en" dir="ltr">Arabic could not load. Check the connection and try again.</span>
      </div>
    }
    @if (!api.ready()) {
      <div class="boot">
        <span class="brand-mark">v</span>
        <h1>{{ 'Veterinary Workspace' | tr }}</h1>
        <p>{{ 'Opening your clinical workspace…' | tr }}</p>
      </div>
    } @else if (publicCode) {
      @defer (on immediate) { <vet-clinic-public [code]="publicCode" /> }
    } @else if (!api.session()) {
      <div class="login-screen">
        <section class="login-story">
          <div class="wordmark">
            <span class="brand-mark"><v-icon name="paw" /></span>{{ 'Veterinary' | tr }}
          </div>
          <div class="story-intro">
            <h1>{{ 'Every visit,' | tr }}<br />{{ 'from hello to home.' | tr }}</h1>
            <p>
              {{ 'Appointments, patient histories and ward care in one place for your whole team.' | tr }}
            </p>
          </div>
          <div class="story-pets" aria-hidden="true">
            <div class="companions"></div>
          </div>
        </section>
        <section class="login-panel">
          <button type="button" class="button subtle language-action"
                [attr.lang]="rtl() ? 'en' : 'ar'" [disabled]="preferences.loading()" (click)="preferences.toggle()">
              {{ rtl() ? 'English' : 'العربية' }}
            </button>
          @if (bookingView()) {
            <vet-owner-booking (back)="bookingView.set(false)" />
          } @else if (activating()) {
            <form
              class="login-form"
              (submit)="
                $event.preventDefault(); activate(invite.value, pass.value)
              "
            >
              <h1>{{ 'Activate staff access' | tr }}</h1>
              <label
                >{{ 'One-time invitation code' | tr }}<input
                  #invite
                  required
                  type="password"
                  autocomplete="off"
                  maxlength="100"
              /></label>
              <label
                >{{ 'Choose password · 12–128 characters' | tr }}<input
                  #pass
                  type="password"
                  autocomplete="new-password"
                  required
                  minlength="12"
                  maxlength="128"
              /></label>
              @if (loginError()) {
                <p class="notice danger" role="alert">{{ loginError() | tr }}</p>
              }
              <button class="button primary" [disabled]="loginBusy()">
                {{ 'Activate account' | tr }}
              </button>
              <button
                type="button"
                class="button"
                (click)="activating.set(false); loginError.set('')"
              >
                {{ 'Back to sign in' | tr }}
              </button>
            </form>
          } @else if (ownerView()) {
            <form
              class="login-form"
              (submit)="$event.preventDefault(); readSummary(accessCode.value)"
            >
              <h2>{{ 'Shared visit summary' | tr }}</h2>
              @if (summary(); as doc) {
                <h3>{{ doc.pets ? (doc.title | tr) : doc.title }}</h3>
                <p style="white-space:pre-wrap;overflow-wrap:anywhere">
                  {{ doc.pets ? (doc.summary | tr) : doc.summary }}
                </p>
                @for (pet of doc.pets || []; track $index) {
                  <section style="overflow-wrap:anywhere">
                    <h3><bdi>{{ pet.name }}</bdi> · {{ pet.species }}</h3>
                    <p>{{ 'New balance ·' | tr }} {{ pet.balance }}</p>
                    @for (time of pet.appointments; track $index) {
                      <p>{{ time }}</p>
                    } @empty { <p>{{ 'No upcoming visits here.' | tr }}</p> }
                  </section>
                }
                <p class="muted">{{ 'Access expires' | tr }} <bdi dir="ltr">{{ doc.expires }}</bdi></p>
              } @else {
                <p class="muted">
                  {{ 'Use your household code to see pets and appointments, or enter a shared visit code.' | tr }}
                </p>
              }
              <label [hidden]="!!summary()"
                >{{ 'Access code' | tr }}<input
                  #accessCode
                  type="password"
                  autocomplete="off"
                  maxlength="101"
                  required
              /></label>
              @if (!summary()) {
                <button
                  type="submit"
                  class="button primary block"
                  [disabled]="loginBusy()"
                >
                  {{ 'View summary' | tr }}
                </button>
              }
              @if (loginError()) {
                <p class="notice danger" role="alert">{{ loginError() | tr }}</p>
              }
              <button
                type="button"
                class="button"
                (click)="
                  summary.set(null); ownerView.set(false); loginError.set('')
                "
              >
                {{ 'Close and return to sign in' | tr }}
              </button>
            </form>
          } @else {
            <form
              [formGroup]="loginForm"
              (ngSubmit)="login()"
              class="login-form"
            >
              <div class="login-emblem">
                <span class="brand-mark"><v-icon name="paw" /></span> {{ 'Veterinary' | tr }}
              </div>
              <h2>{{ 'Sign in to your clinic' | tr }}</h2>
              <p class="muted">
                {{ 'Enter your clinic code and account details to continue.' | tr }}
              </p>
              <label
                >{{ 'Clinic code' | tr }}<input
                  formControlName="tenantCode" dir="ltr"
                  autocomplete="organization"
                  [placeholder]="'Clinic code' | tr"
                  required /></label
              ><label
                >{{ 'Email' | tr }}<input
                  type="email"
                  formControlName="email"
                  autocomplete="username"
                  placeholder="you@clinic.com"
                  required /></label
              ><label
                >{{ 'Password' | tr }}<input
                  type="password"
                  formControlName="password"
                  autocomplete="current-password"
                  required
              /></label>
              <label
                >{{ 'Authenticator or recovery code (if enabled)' | tr }}<input
                  formControlName="otp" dir="ltr"
                  autocomplete="one-time-code"
                  maxlength="32"
              /></label>
              @if (activated()) {
                <p role="status">
                  {{ 'Account activated. Sign in with your clinic code and email.' | tr }}
                </p>
              }
              @if (loginError()) {
                <div class="notice danger" role="alert">{{ loginError() | tr }}</div>
              }
              <button
                class="button primary block"
                type="submit"
                [disabled]="loginBusy() || loginForm.invalid"
              >
                {{ (loginBusy() ? "Signing in…" : "Sign in") | tr }}
              </button>
              <button
                class="button block"
                type="button"
                (click)="loginError.set(''); ownerView.set(true)"
              >
                {{ 'Owner access · View a shared summary' | tr }}
              </button>
              <button
                type="button"
                class="button block"
                (click)="bookingView.set(true)"
              >
                {{ 'Manage an appointment' | tr }}
              </button>
              <a class="button block" href="/room.html" target="_blank" rel="noopener noreferrer">{{ 'Join a video visit' | tr }}</a>
              <button
                class="button block"
                type="button"
                (click)="activating.set(true); loginError.set('')"
              >
                {{ 'Activate staff invitation' | tr }}
              </button>
              @if (sso()) {
                <a class="button block" href="/connect/sso"
                  >{{ 'Sign in with clinic identity' | tr }}</a
                >
              }
              <div class="notice quiet">
                <strong>{{ 'Evaluating the local demo?' | tr }}</strong>
                <p>
                  {{ 'Use clinic' | tr }} <code>demo</code>{{ ', an account from your setup guide, and the password configured during installation. Demo data is fictional.' | tr }}
                </p>
              </div>
            </form>
          }
        </section>
      </div>
    } @else if (api.session()?.user?.deskBranch) {
      <button class="button" (click)="operations.set(!operations())">
        {{ operations() ? (rtl() ? "مكتب العمليات" : "Operations desk") : (rtl() ? "عمليات العيادة" : "Clinic operations") }}
      </button>
      @if (operations()) {
        @defer (on immediate) { <vet-clinic /> }
      } @else {
        @defer (on immediate) { <vet-desk /> }
      }
    } @else {
      <div
        class="app-shell"
        [class.rtl]="rtl()"
        [attr.dir]="rtl() ? 'rtl' : 'ltr'"
      >
        <a
          class="skip-content"
          href="#clinic-content"
          (click)="skipNavigation($event)"
          [attr.inert]="mobileMenu() ? '' : null"
          >{{ 'Skip to content' | tr }}</a
        >
        <aside
          class="sidebar"
          [class.expanded]="mobileMenu()"
          id="workspace-navigation"
          [attr.aria-label]="'Clinic navigation' | tr"
          (keydown)="cycleMenu($event)"
        >
          <button
            class="mobile-sidebar-close"
            type="button"
            (click)="closeNav()"
            [attr.aria-label]="'Close navigation' | tr"
          >
            ×
          </button>
          <a class="brand" routerLink="/today" (click)="closeNav()"
            ><span class="brand-mark"><v-icon name="paw" /></span
            ><strong>{{ 'Veterinary' | tr }}</strong></a
          >
          <div class="clinic-name">
            <v-icon name="clinic" />
            <div>
              {{ api.session()!.tenant.name
              }}<small
                >{{ api.session()!.tenant.country }} ·
                <bdi dir="ltr">{{ api.session()!.tenant.code }}</bdi></small
              >
            </div>
          </div>
          <v-clinic-sidebar (closed)="closeNav()" />
          <a class="button" routerLink="/clinic" (click)="closeNav()"
            >{{ rtl() ? "عمليات العيادة" : "Clinic operations" }}</a>
          <a class="button" routerLink="/desk" (click)="closeNav()"
            >{{ rtl() ? "مكتب العمليات" : "Operations desk" }}</a
          >
          <div class="sidebar-bottom" role="status">
            <span class="tiny-dot" [class.offline]="!store.live()"></span
            >{{ (store.live() ? "Live updates" : "Periodic refresh") | tr }}
          </div>
        </aside>
        @if (mobileMenu()) {
          <button
            type="button"
            class="nav-shade"
            [attr.aria-label]="'Dismiss navigation' | tr"
            tabindex="-1"
            (click)="closeNav()"
          ></button>
        }
        <main class="main-shell" [attr.inert]="mobileMenu() ? '' : null">
          <header class="topbar">
            <button
              class="button icon mobile-toggle"
              (click)="openNav()"
              [attr.aria-label]="'Toggle navigation' | tr"
              aria-controls="workspace-navigation"
              [attr.aria-expanded]="mobileMenu()"
            >
              <v-icon name="menu" />
            </button>
            <button
              class="global-search"
              [attr.aria-label]="'Find a pet, owner or page' | tr"
              (click)="finder.set(true)"
            >
              <v-icon name="search" /><span>{{ rtl() ? "ابحث عن حيوان أو مالك أو صفحة" : "Find a pet, owner or page" }}</span
              ><kbd>Ctrl K</kbd>
            </button>
            @if (ws.canRegister()) {
              <button
                class="button primary add-global"
                (click)="register.set(true)"
                [attr.aria-label]="'Register patient' | tr"
              >
                <v-icon name="plus" /><span>{{ rtl() ? "تسجيل مريض" : "Register patient" }}</span>
              </button>
            }
            @if (ws.selected(); as p) {
              <div class="pinned">
                <a [routerLink]="['/patient', p.id]"
                  ><v-pet [species]="p.species" /><bdi>{{ p.name }}</bdi></a
                ><button
                  [attr.aria-label]="'Clear selected patient' | tr"
                  (click)="ws.selected.set(null)"
                >
                  ×
                </button>
              </div>
            }
            <button type="button" class="button subtle language-action"
                [attr.lang]="rtl() ? 'en' : 'ar'" [disabled]="preferences.loading()" (click)="preferences.toggle()">
              {{ rtl() ? 'English' : 'العربية' }}
            </button>
            <a
              class="queue-link"
              routerLink="/attention"
              [attr.aria-label]="'Open attention queue' | tr"
              [title]="'Attention queue' | tr"
              ><v-icon name="bell"
            /></a>
            <div class="topbar-user">
              <span class="user-avatar">{{
                initials(api.session()!.user.name)
              }}</span>
              <div>
                <strong><bdi>{{ api.session()!.user.name }}</bdi></strong
                ><small>{{ api.session()!.user.role | tr }}</small>
              </div>
              <button
                type="button"
                class="button subtle logout"
                [attr.aria-label]="'Sign out' | tr"
                [title]="'Sign out' | tr"
                (click)="logout()"
                [disabled]="signingOut()"
              >
                <v-icon name="exit" /><span>{{ (signingOut() ? "Signing out…" : rtl() ? "تسجيل الخروج" : "Sign out") | tr }}</span>
              </button>
            </div>
          </header>
          @if (finder()) {
            <v-finder
              (closed)="finder.set(false)"
              (pick)="profile($event)"
              (add)="finder.set(false); register.set(true)"
            />
          }
          @if (register()) {
            <v-register
              (closed)="register.set(false)"
              (finished)="profile($event)"
            />
          }
          <div class="page-content" tabindex="-1" id="clinic-content">
            @if (ws.error()) {
              <div role="alert" class="notice danger">{{ ws.error() | tr }}</div>
            }
            @if (sessionError()) {
              <div
                class="notice danger"
                role="alert"
                style="margin-bottom:18px"
              >
                {{ sessionError() | tr }}
              </div>
            }
            <v-module-path />
            <router-outlet />
          </div>
          <footer class="app-footer">
            <span
              ><bdi>{{ api.session()!.tenant.name }}</bdi> ·
              {{ api.session()!.tenant.timeZone }}</span
            ><a routerLink="/settings">{{ 'Workspace information' | tr }}</a>
          </footer>
        </main>
      </div>
    }
  `,
})
export class AppComponent {
  readonly publicCode = /^#clinic=([a-f0-9-]{36}\.[a-f0-9]{64})$/.exec(location.hash)?.[1];
  readonly operations = signal(false);
  readonly api = inject(ApiService);
  readonly store = inject(ClinicalStore);
  private readonly fb = inject(FormBuilder);
  readonly sessionError = signal("");
  readonly signingOut = signal(false);
  readonly bookingView = signal(false);
  readonly ownerView = signal(false);
  readonly summary = signal<{
    pets?: {name:string; species:string; appointments:string[]; balance:string}[];
    title: string;
    summary: string;
    expires: string;
  } | null>(null);
  async readSummary(code: string) {
    if (this.loginBusy()) return;
    this.loginBusy.set(true);
    this.loginError.set("");
    try {
      const result = await this.api.post<NonNullable<ReturnType<typeof this.summary>>>("/owner-summary", { code });
      if (this.ownerView()) {
        this.summary.set(result);
        setTimeout(() => {
          if (this.summary()===result) {this.summary.set(null);this.ownerView.set(false);}
        }, Math.max(0,Math.min(300000,Date.parse(result.expires)-Date.now())));
      }
    } catch {
      this.loginError.set(
        "Unable to open this summary. Check the code or ask the clinic for a new one.",
      );
    } finally {
      this.loginBusy.set(false);
    }
  }
  readonly loginBusy = signal(false);
  readonly loginError = signal("");
  readonly mobileMenu = signal(false);
  skipNavigation(event: Event) {
    event.preventDefault();
    document.getElementById("clinic-content")?.focus();
  }
  cycleMenu(event: KeyboardEvent) {
    if (!this.mobileMenu() || event.key !== "Tab") return;
    const links = Array.from(
      (event.currentTarget as HTMLElement).querySelectorAll<HTMLElement>(
        "a[href], button:enabled, input:enabled",
      ),
    ).filter(
      (element) => element.tabIndex >= 0 && element.getClientRects().length > 0,
    );
    const first = links[0],
      last = links.at(-1);
    if (
      first &&
      last &&
      document.activeElement === (event.shiftKey ? first : last)
    ) {
      event.preventDefault();
      (event.shiftKey ? last : first).focus();
    }
  }
  openNav() {
    this.mobileMenu.set(true);
    requestAnimationFrame(() => {
      if (this.mobileMenu())
        document
          .querySelector<HTMLElement>(".mobile-sidebar-close")
          ?.focus({ preventScroll: true });
    });
  }
  checkWidth() {
    if (this.mobileMenu() && window.innerWidth > 1080)
      this.mobileMenu.set(false);
  }
  closeNav() {
    if (!this.mobileMenu()) return;
    this.mobileMenu.set(false);
    requestAnimationFrame(() =>
      document
        .querySelector<HTMLElement>(".mobile-toggle")
        ?.focus({ preventScroll: true }),
    );
  }
  readonly preferences = inject(PreferencesService);
  readonly rtl = this.preferences.rtl;
  readonly loginForm = this.fb.nonNullable.group({
    tenantCode: ["demo", Validators.required],
    email: ["", [Validators.required, Validators.email]],
    password: ["", Validators.required],
    otp: [""],
  });
  readonly ws = inject(Practice);
  readonly finder = signal(false);
  readonly register = signal(false);
  private router = inject(Router);
  quick(event: Event) {
    if (!this.api.session()) return;
    event.preventDefault();
    if (!document.querySelector("dialog[open]")) {
      this.mobileMenu.set(false);
      this.finder.set(true);
    }
  }
  profile(p: Pet) {
    this.finder.set(false);
    this.register.set(false);
    this.ws.selected.set(p);
    void this.router.navigate(["/patient", p.id]);
  }
  activating = signal(false);
  activated = signal(false);
  sso = signal(false);
  async activate(code: string, password: string) {
    if (this.loginBusy()) return;
    this.loginBusy.set(true);
    this.loginError.set("");
    try {
      await this.api.post("/auth/activate", { code, password });
      this.activated.set(true);
      this.activating.set(false);
    } catch (e) {
      this.loginError.set(
        e instanceof Error ? e.message : "Activation failed.",
      );
    } finally {
      this.loginBusy.set(false);
    }
  }
  constructor() {
    if (this.publicCode) {
      this.api.ready.set(true);
      return;
    }
    void this.api
      .get<{ sso: boolean }>("/auth/methods")
      .then((x) => this.sso.set(x.sso))
      .catch(() => {});
    void this.api.initialize();
    effect(() => {
      const session = this.api.session();
      untracked(() => {
        this.ws.reset();
        this.finder.set(false);
        this.register.set(false);
        this.mobileMenu.set(false);
        if (session && !session.user.deskBranch) this.store.start();
        else this.store.stop();
      });
    });
  }
  initials(name: string): string {
    return name
      .split(" ")
      .filter(Boolean)
      .slice(0, 2)
      .map((x) => x[0])
      .join("")
      .toUpperCase();
  }
  async login(): Promise<void> {
    if (this.loginForm.invalid) return;
    this.loginBusy.set(true);
    this.loginError.set("");
    try {
      await this.api.login(this.loginForm.getRawValue());
      this.loginForm.controls.password.reset("");
      this.loginForm.controls.otp.reset("");
      this.activated.set(false);
    } catch (error) {
      this.loginError.set(
        error instanceof Error ? error.message : "Sign in failed.",
      );
    } finally {
      this.loginBusy.set(false);
    }
  }
  async logout(): Promise<void> {
    this.signingOut.set(true);
    this.sessionError.set("");
    try {
      await this.api.logout();
      await this.router.navigate(["/today"], { replaceUrl: true });
    } catch (error) {
      this.sessionError.set(
        error instanceof Error
          ? error.message
          : "Sign-out could not be confirmed. Try again.",
      );
    } finally {
      this.signingOut.set(false);
    }
  }
}
