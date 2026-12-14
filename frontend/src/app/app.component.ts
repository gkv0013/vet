import { DeskComponent } from "./desk.component";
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
  imports: [
    OwnerBookingComponent,
    FinderComponent,
    RegisterComponent,
    IconComponent,
    PetComponent,
    RouterOutlet,
    RouterLink,
    ClinicSidebarComponent,
    DeskComponent,
    ModulePathComponent,
    ReactiveFormsModule,
  ],
  template: `
    @if (!api.ready()) {
      <div class="boot">
        <span class="brand-mark">v</span>
        <h1>Veterinary Workspace</h1>
        <p>Opening your clinical workspace…</p>
      </div>
    } @else if (!api.session()) {
      <div class="login-screen">
        <section class="login-story">
          <div class="wordmark">
            <span class="brand-mark"><v-icon name="paw" /></span>Veterinary
          </div>
          <div class="story-intro">
            <h1>Every visit,<br />from hello to home.</h1>
            <p>
              Appointments, patient histories and ward care in one place for
              your whole team.
            </p>
          </div>
          <div class="story-pets" aria-hidden="true">
            <div class="companions"></div>
          </div>
        </section>
        <section class="login-panel">
          @if (bookingView()) {
            <vet-owner-booking (back)="bookingView.set(false)" />
          } @else if (activating()) {
            <form
              class="login-form"
              (submit)="
                $event.preventDefault(); activate(invite.value, pass.value)
              "
            >
              <h1>Activate staff access</h1>
              <label
                >One-time invitation code<input
                  #invite
                  required
                  type="password"
                  autocomplete="off"
                  maxlength="100"
              /></label>
              <label
                >Choose password · 12–128 characters<input
                  #pass
                  type="password"
                  autocomplete="new-password"
                  required
                  minlength="12"
                  maxlength="128"
              /></label>
              @if (loginError()) {
                <p class="notice danger" role="alert">{{ loginError() }}</p>
              }
              <button class="button primary" [disabled]="loginBusy()">
                Activate account
              </button>
              <button
                type="button"
                class="button"
                (click)="activating.set(false); loginError.set('')"
              >
                Back to sign in
              </button>
            </form>
          } @else if (ownerView()) {
            <form
              class="login-form"
              (submit)="$event.preventDefault(); readSummary(accessCode.value)"
            >
              <h2>Shared visit summary</h2>
              @if (summary(); as doc) {
                <h3>{{ doc.title }}</h3>
                <p style="white-space:pre-wrap;overflow-wrap:anywhere">
                  {{ doc.summary }}
                </p>
                @for (pet of doc.pets || []; track $index) {
                  <section style="overflow-wrap:anywhere">
                    <h3>{{ pet.name }} · {{ pet.species }}</h3>
                    <p>New balance · {{ pet.balance }}</p>
                    @for (time of pet.appointments; track $index) {
                      <p>{{ time }}</p>
                    } @empty { <p>No upcoming visits here.</p> }
                  </section>
                }
                <p class="muted">Access expires {{ doc.expires }}</p>
              } @else {
                <p class="muted">
                  Use your household code to see pets and appointments, or enter a shared visit code.
                </p>
              }
              <label [hidden]="!!summary()"
                >Access code<input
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
                  View summary
                </button>
              }
              @if (loginError()) {
                <p class="notice danger" role="alert">{{ loginError() }}</p>
              }
              <button
                type="button"
                class="button"
                (click)="
                  summary.set(null); ownerView.set(false); loginError.set('')
                "
              >
                Close and return to sign in
              </button>
            </form>
          } @else {
            <form
              [formGroup]="loginForm"
              (ngSubmit)="login()"
              class="login-form"
            >
              <div class="login-emblem">
                <span class="brand-mark"><v-icon name="paw" /></span> Veterinary
              </div>
              <h2>Sign in to your clinic</h2>
              <p class="muted">
                Enter your clinic code and account details to continue.
              </p>
              <label
                >Clinic code<input
                  formControlName="tenantCode"
                  autocomplete="organization"
                  placeholder="Clinic code"
                  required /></label
              ><label
                >Email<input
                  type="email"
                  formControlName="email"
                  autocomplete="username"
                  placeholder="you@clinic.com"
                  required /></label
              ><label
                >Password<input
                  type="password"
                  formControlName="password"
                  autocomplete="current-password"
                  required
              /></label>
              <label
                >Authenticator or recovery code (if enabled)<input
                  formControlName="otp"
                  autocomplete="one-time-code"
                  maxlength="32"
              /></label>
              @if (activated()) {
                <p role="status">
                  Account activated. Sign in with your clinic code and email.
                </p>
              }
              @if (loginError()) {
                <div class="notice danger" role="alert">{{ loginError() }}</div>
              }
              <button
                class="button primary block"
                type="submit"
                [disabled]="loginBusy() || loginForm.invalid"
              >
                {{ loginBusy() ? "Signing in…" : "Sign in" }}
              </button>
              <button
                class="button block"
                type="button"
                (click)="loginError.set(''); ownerView.set(true)"
              >
                Owner access · View a shared summary
              </button>
              <button
                type="button"
                class="button block"
                (click)="bookingView.set(true)"
              >
                Manage an appointment
              </button>
              <a class="button block" href="/room.html" target="_blank" rel="noopener noreferrer">Join a video visit</a>
              <button
                class="button block"
                type="button"
                (click)="activating.set(true); loginError.set('')"
              >
                Activate staff invitation
              </button>
              @if (sso()) {
                <a class="button block" href="/connect/sso"
                  >Sign in with clinic identity</a
                >
              }
              <div class="notice quiet">
                <strong>Evaluating the local demo?</strong>
                <p>
                  Use clinic <code>demo</code>, an account from your setup
                  guide, and the password configured during installation. Demo
                  data is fictional.
                </p>
              </div>
            </form>
          }
        </section>
      </div>
    } @else if (api.session()?.user?.deskBranch) {
      @defer (on immediate) {
        <vet-desk />
      }
    } @else {
      <div
        class="app-shell"
        [class.rtl-preview]="rtl()"
        [attr.dir]="rtl() ? 'rtl' : 'ltr'"
      >
        <a
          class="skip-content"
          href="#clinic-content"
          (click)="skipNavigation($event)"
          [attr.inert]="mobileMenu() ? '' : null"
          >Skip to content</a
        >
        <aside
          class="sidebar"
          [class.expanded]="mobileMenu()"
          id="workspace-navigation"
          aria-label="Clinic navigation"
          (keydown)="cycleMenu($event)"
        >
          <button
            class="mobile-sidebar-close"
            type="button"
            (click)="closeNav()"
            aria-label="Close navigation"
          >
            ×
          </button>
          <a class="brand" routerLink="/today" (click)="closeNav()"
            ><span class="brand-mark"><v-icon name="paw" /></span
            ><strong>Veterinary</strong></a
          >
          <div class="clinic-name">
            <v-icon name="clinic" />
            <div>
              {{ api.session()!.tenant.name
              }}<small
                >{{ api.session()!.tenant.country }} ·
                {{ api.session()!.tenant.code }}</small
              >
            </div>
          </div>
          <v-clinic-sidebar (closed)="closeNav()" />
          <a class="button" routerLink="/desk" (click)="closeNav()"
            >{{ rtl() ? "مكتب العمليات" : "Operations desk" }}</a
          >
          <div class="sidebar-bottom" role="status">
            <span class="tiny-dot" [class.offline]="!store.live()"></span
            >{{ store.live() ? "Live updates" : "Periodic refresh" }}
          </div>
        </aside>
        @if (mobileMenu()) {
          <button
            type="button"
            class="nav-shade"
            aria-label="Dismiss navigation"
            tabindex="-1"
            (click)="closeNav()"
          ></button>
        }
        <main class="main-shell" [attr.inert]="mobileMenu() ? '' : null">
          <header class="topbar">
            <button
              class="button icon mobile-toggle"
              (click)="openNav()"
              aria-label="Toggle navigation"
              aria-controls="workspace-navigation"
              [attr.aria-expanded]="mobileMenu()"
            >
              <v-icon name="menu" />
            </button>
            <button
              class="global-search"
              aria-label="Find a pet, owner or page"
              (click)="finder.set(true)"
            >
              <v-icon name="search" /><span>{{ rtl() ? "ابحث عن حيوان أو مالك أو صفحة" : "Find a pet, owner or page" }}</span
              ><kbd>Ctrl K</kbd>
            </button>
            @if (ws.canRegister()) {
              <button
                class="button primary add-global"
                (click)="register.set(true)"
                aria-label="Register patient"
              >
                <v-icon name="plus" /><span>{{ rtl() ? "تسجيل مريض" : "Register patient" }}</span>
              </button>
            }
            @if (ws.selected(); as p) {
              <div class="pinned">
                <a [routerLink]="['/patient', p.id]"
                  ><v-pet [species]="p.species" />{{ p.name }}</a
                ><button
                  aria-label="Clear selected patient"
                  (click)="ws.selected.set(null)"
                >
                  ×
                </button>
              </div>
            }
            <a
              class="queue-link"
              routerLink="/attention"
              aria-label="Open attention queue"
              title="Attention queue"
              ><v-icon name="bell"
            /></a>
            <div class="topbar-user">
              <span class="user-avatar">{{
                initials(api.session()!.user.name)
              }}</span>
              <div>
                <strong>{{ api.session()!.user.name }}</strong
                ><small>{{ api.session()!.user.role }}</small>
              </div>
              <button
                type="button"
                class="button subtle logout"
                aria-label="Sign out"
                title="Sign out"
                (click)="logout()"
                [disabled]="signingOut()"
              >
                <v-icon name="exit" /><span>{{
                  signingOut() ? "Signing out…" : rtl() ? "تسجيل الخروج" : "Sign out"
                }}</span>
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
              <div role="alert" class="notice danger">{{ ws.error() }}</div>
            }
            @if (sessionError()) {
              <div
                class="notice danger"
                role="alert"
                style="margin-bottom:18px"
              >
                {{ sessionError() }}
              </div>
            }
            <v-module-path />
            <router-outlet />
          </div>
          <footer class="app-footer">
            <span
              >{{ api.session()!.tenant.name }} ·
              {{ api.session()!.tenant.timeZone }}</span
            ><a routerLink="/settings">Workspace information</a>
          </footer>
        </main>
      </div>
    }
  `,
})
export class AppComponent {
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
  readonly rtl = inject(PreferencesService).rtl;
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
