import {
  Component,
  inject,
  signal,
  Input,
  Output,
  EventEmitter,
} from "@angular/core";
import { FormsModule } from "@angular/forms";
import { dateText } from "./clinical";
import { Practice, Visit, message } from "./practice";
import { ApiService } from "./api.service";
import { ModalComponent } from "./shared/modal.component";

interface Slot {
  doctor: string;
  starts: string;
  minutes: number;
  shift: string;
}
interface Openings {
  site: string;
  patient: string;
  zone: string;
  current: string | null;
  day: string;
  first: string;
  last: string;
  slots: Slot[];
}
interface Receipt {
  state: string;
  starts?: string;
  doctor?: string;
  zone?: string;
  code?: string;
  expires?: string;
}

@Component({
  selector: "vet-owner-booking",
  standalone: true,
  imports: [FormsModule],
  styles: [
    ":host{display:block;width:100%;max-width:440px;margin:auto} .login-form{max-width:100%} label,select,input{min-width:0;max-width:100%}",
  ],
  template: `
    <form class="login-form" (ngSubmit)="submit()">
      <h2>Manage an appointment</h2>
      @if (done()) {
        <p class="notice quiet" role="status">{{ done() }}</p>
      } @else if (options(); as o) {
        <p>
          <strong>{{ o.patient }} · {{ o.site }}</strong
          ><br />Times shown in {{ o.zone }}
        </p>
        @if (o.current) {
          <p>Current appointment · {{ fmt(o.current, o.zone, true) }}</p>
        }
        @if (cancelling()) {
          <p class="notice warning">
            Cancel this appointment for {{ o.patient }}?
          </p>
          <button class="button danger block" type="submit" [disabled]="busy()">
            Confirm cancellation
          </button>
          <button
            class="button block"
            type="button"
            [disabled]="busy()"
            (click)="cancelling.set(false)"
          >
            Keep appointment
          </button>
        } @else {
          <label
            >Visit date<input
              type="date"
              [min]="o.first"
              [max]="o.last"
              [value]="o.day"
              [disabled]="busy()"
              (change)="find(day.value)"
              #day
          /></label>
          @if (o.slots.length) {
            <label
              >Available times<select
                name="choice"
                [(ngModel)]="choice"
                [disabled]="busy()"
              >
                <option [ngValue]="null">Select a time</option>
                @for (s of o.slots; track $index) {
                  <option [ngValue]="s">
                    {{ fmt(s.starts, o.zone) }} · {{ s.doctor }} ·
                    {{ s.minutes }} min
                  </option>
                }
              </select></label
            >
            <button
              class="button primary block"
              type="submit"
              [disabled]="!choice || busy()"
            >
              {{ o.current ? "Confirm reschedule" : "Confirm booking" }}
            </button>
          } @else {
            <p role="status">
              No available times on this date. Choose another date or call the
              clinic.
            </p>
          }
          @if (o.current) {
            <button
              type="button"
              class="button block"
              [disabled]="busy()"
              (click)="cancelling.set(true)"
            >
              Cancel appointment
            </button>
          }
          <button
            type="button"
            class="link"
            [disabled]="busy()"
            (click)="find(o.day)"
          >
            Refresh times
          </button>
        }
      } @else {
        <p>
          Enter the private booking code from your clinic. Each code is valid
          for one change.
        </p>
        <label
          >Booking code<input
            name="code"
            type="password"
            autocomplete="off"
            maxlength="120"
            [(ngModel)]="code"
            [disabled]="busy()"
            required
        /></label>
        <button
          class="button primary block"
          type="submit"
          [disabled]="!code.trim() || busy()"
        >
          Find appointments
        </button>
      }
      @if (error()) {
        <p role="alert" class="notice danger">{{ error() }}</p>
      }
      <button
        type="button"
        class="button block"
        [disabled]="busy()"
        (click)="back.emit()"
      >
        Back to sign in
      </button>
    </form>
  `,
})
export class OwnerBookingComponent {
  @Output() back = new EventEmitter<void>();
  private api = inject(ApiService);
  readonly options = signal<Openings | null>(null);
  readonly busy = signal(false);
  readonly error = signal("");
  readonly done = signal("");
  readonly cancelling = signal(false);
  code = "";
  choice: Slot | null = null;
  readonly fmt = dateText;
  async find(day?: string) {
    if (this.busy()) return;
    this.busy.set(true);
    this.error.set("");
    this.choice = null;
    try {
      this.options.set(
        await this.api.post<Openings>("/owner-booking", {
          code: this.code.trim(),
          action: "slots",
          day: day || undefined,
        }),
      );
    } catch (err) {
      this.error.set(message(err));
      this.options.set(null);
    } finally {
      this.busy.set(false);
    }
  }
  async submit() {
    if (this.busy() || this.done()) return;
    const o = this.options();
    if (!o) return this.find();
    const s = this.choice;
    if (!s && !this.cancelling()) return;
    this.busy.set(true);
    this.error.set("");
    try {
      const data = this.cancelling()
        ? { action: "cancel" }
        : { action: "book", day: o.day, shift: s!.shift, starts: s!.starts };
      const r = await this.api.post<Receipt>("/owner-booking", {
        ...data,
        code: this.code.trim(),
      });
      this.done.set(
        r.state === "cancelled"
          ? "Appointment cancelled for " + o.patient + "."
          : "Confirmed for " +
              o.patient +
              " with " +
              r.doctor +
              " · " +
              this.fmt(r.starts, o.zone, true) +
              " (" +
              o.zone +
              ")",
      );
      this.code = "";
      this.choice = null;
      this.options.set(null);
    } catch (err) {
      this.error.set(message(err));
    } finally {
      this.busy.set(false);
    }
  }
}

@Component({
  selector: "vet-booking-access",
  standalone: true,
  imports: [FormsModule, ModalComponent],
  template: `
    @if (ws.canRegister()) {
      <button class="link" type="button" (click)="open()">
        {{ visit ? "Manage owner access" : "Create booking code" }}
      </button>
    }
    @if (visible()) {
      <vet-modal (closed)="close()">
        <div class="dialog-header">
          <h2>Owner booking · {{ patient }}</h2>
        </div>
        <div class="dialog-body">
          <p>
            {{
              visit
                ? "Let the owner reschedule or cancel this appointment."
                : "Let the owner book one consultation at this branch."
            }}
            A new code replaces the previous one for this patient.
          </p>
          @if (!visit) {
            <label
              >Branch<select [(ngModel)]="branch">
                <option [value]="tenant.id">{{ tenant.name }}</option>
                @for (site of sites(); track site.id) {
                  <option [value]="site.id">{{ site.name }}</option>
                }
              </select></label
            >
          }
          <div class="form-actions">
            <button
              class="button primary"
              [disabled]="busy()"
              (click)="run('issue')"
            >
              Issue private code
            </button>
            <button class="button" [disabled]="busy()" (click)="run('revoke')">
              Revoke current code
            </button>
          </div>
          @if (!visit) {
            <details>
              <summary>Household portal · all pets at this branch</summary>
              <p>Confirm the owner’s identity and authority for every pet. This separate 24-hour code shows upcoming visits and new owner balances only.</p>
              <label>Household consent reference
                <input [(ngModel)]="consent" maxlength="180" autocomplete="off" />
              </label>
              <div class="form-actions">
                <button class="button" [disabled]="busy() || consent.trim().length < 2" (click)="run('family')">Issue household code</button>
                <button class="button" [disabled]="busy()" (click)="run('revokeFamily')">Revoke household access</button>
              </div>
            </details>
          }
          @if (receipt(); as r) {
            @if (r.code) {
              <label
                >{{ r.state === "family" ? "Household code" : "One-use code" }}<input
                  readonly
                  [value]="r.code"
                  #token
                  (click)="token.select()"
              /></label>
              <p>
                Give this code directly to the verified owner. Use {{ r.state === "family" ? "Owner access" : "Manage an appointment" }} on the sign-in page. Expires
                {{ fmt(r.expires, tenant.timeZone, true) }}. It is shown only
                here.
              </p>
            } @else {
              <p class="notice quiet" role="status">
                {{
                  r.state === "queued"
                    ? "Reminder queued in Messages for staff to send."
                    : r.state === "revoked"
                      ? "Code revoked."
                      : "A code was issued. Issue another to replace it if needed."
                }}
              </p>
            }
          }
          @if (visit) {
            <h3>Appointment reminder</h3>
            <p>
              Queue a staff reminder 24 hours before the visit, or now if
              sooner.
            </p>
            <label
              >Channel<select [(ngModel)]="channel">
                @for (c of channels; track c) {
                  <option>{{ c }}</option>
                }
              </select></label
            >
            <label
              >Consent reference<input maxlength="180" [(ngModel)]="consent"
            /></label>
            <button
              class="button"
              [disabled]="busy() || !consent.trim()"
              (click)="run('remind')"
            >
              Queue reminder
            </button>
          }
          @if (error()) {
            <p class="notice danger" role="alert">{{ error() }}</p>
          }
          <div class="form-actions">
            <button class="button" [disabled]="busy()" (click)="close()">
              Close
            </button>
          </div>
        </div></vet-modal
      >
    }
  `,
})
export class BookingAccessComponent {
  @Input({ required: true }) patientId!: string;
  @Input({ required: true }) patient!: string;
  @Input() visit?: Visit;
  readonly ws = inject(Practice);
  readonly tenant = this.ws.api.session()!.tenant;
  readonly visible = signal(false);
  readonly busy = signal(false);
  readonly receipt = signal<Receipt | null>(null);
  readonly sites = signal<{ id: string; name: string }[]>([]);
  readonly error = signal("");
  readonly fmt = dateText;
  readonly channels = ["Phone", "Email", "SMS", "WhatsApp"];
  branch = this.tenant.id;
  consent = "";
  channel = "Phone";
  close() {
    if (!this.busy()) {
      this.visible.set(false);
      this.receipt.set(null);
      this.consent = "";
    }
  }
  async open() {
    this.error.set("");
    this.receipt.set(null);
    this.consent = "";
    this.visible.set(true);
    if (!this.visit)
      try {
        this.sites.set(
          await this.ws.api.get<{ id: string; name: string }[]>("/branches"),
        );
      } catch (err) {
        this.error.set(message(err));
      }
  }
  async run(action: string) {
    if (this.busy()) return;
    this.busy.set(true);
    this.error.set("");
    this.receipt.set(null);
    const scope =
      action === "revoke"
        ? {}
        : this.visit
          ? { visitId: this.visit.id, version: this.visit.version }
          : { branch: this.branch };
    try {
      this.receipt.set(
        await this.ws.api.post<Receipt>(
          "/animals/" + this.patientId + "/booking-access",
          {
            action,
            ...scope,
            ...(action === "family" ? { consent: this.consent.trim() } : {}),
            ...(action === "remind"
              ? { channel: this.channel, consent: this.consent.trim() }
              : {}),
          },
        ),
      );
    } catch (err) {
      this.error.set(message(err));
    } finally {
      this.busy.set(false);
    }
  }
}
