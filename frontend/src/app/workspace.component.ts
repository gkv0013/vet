import { PagedList, PagerComponent } from "./paging";
import { IconComponent } from "./art.component";
import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ActivatedRoute, RouterLink } from "@angular/router";
import { ApiService } from "./api.service";
import { AuditEvent } from "./models";
import { dateText, label } from "./clinical";
import { PreferencesService } from "./preferences.service";

@Component({
  selector: "vet-audit",
  standalone: true,
  imports: [FormsModule, PagerComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">TRACEABILITY</div>
        <h1>Activity & audit</h1>
        <p>
          Recorded actions with who performed them and when. Audit records are
          read-only.
        </p>
      </div>
      <button
        class="button"
        (click)="closeDetail(); load()"
        [disabled]="loading()"
      >
        Refresh
      </button>
    </div>
    @if (error()) {
      <div class="notice danger" role="alert" style="margin-bottom:18px">
        {{ error() }}
      </div>
    }
    <section class="panel">
      <div class="toolbar">
        <label class="search"
          >Find an event<input
            type="search"
            [ngModel]="search()"
            (ngModelChange)="closeDetail(); list.search($event)"
            maxlength="200"
            placeholder="Actor, action, record ID or summary" /></label
        ><span class="filter-summary"
          >{{ filtered().length }} events on this page</span
        >
        @if (search()) {
          <button class="button small" (click)="closeDetail(); list.search('')">
            Clear filter
          </button>
        }
      </div>
      @if (loading()) {
        <div class="loading">Loading recorded actions…</div>
      } @else {
        <div class="table-scroll">
          <table class="data-table">
            <thead>
              <tr>
                <th scope="col">When / who</th>
                <th scope="col">Action</th>
                <th scope="col">Details</th>
              </tr>
            </thead>
            <tbody>
              @for (event of filtered(); track event.id) {
                <tr>
                  <td>
                    <span class="main-value">{{ fmt(event.at) }}</span
                    ><span class="sub-value">{{ event.actor }}</span>
                  </td>
                  <td>
                    {{ label(event.action)
                    }}<span class="sub-value">{{
                      label(event.entityType)
                    }}</span>
                  </td>
                  <td>
                    <span style="white-space:pre-wrap">{{
                      opened()?.id === event.id
                        ? opened()?.summary
                        : event.summary
                    }}</span
                    ><span class="sub-value" style="overflow-wrap:anywhere">{{
                      event.entityId
                    }}</span>
                    @if (event.hasDetail) {
                      <button
                        class="link-button"
                        type="button"
                        (click)="toggle(event)"
                      >
                        {{
                          opened()?.id === event.id
                            ? "Hide clinical note"
                            : "View clinical note"
                        }}
                      </button>
                    }
                    @if (event.requestId) {
                      <small class="sub-value" style="overflow-wrap:anywhere"
                        >Request {{ event.requestId }}</small
                      >
                    }
                  </td>
                </tr>
              } @empty {
                <tr>
                  <td colspan="3">
                    <div class="empty-state">
                      <h3>No events match this view</h3>
                      <p>
                        Authorized actions will appear after they are committed.
                      </p>
                    </div>
                  </td>
                </tr>
              }
            </tbody>
          </table>
        </div>
      }
      <vet-pager
        [page]="list.page()"
        [more]="list.more()"
        [count]="list.rows().length"
        [busy]="list.busy()"
        [changed]="list.changed()"
        (go)="closeDetail(); list.load($event)"
      />
      <div class="board-footer">
        <span>Times shown in {{ api.session()!.tenant.timeZone }}.</span
        ><span>Search covers the full clinic audit history.</span>
      </div>
    </section>
  `,
})
export class AuditComponent {
  readonly api = inject(ApiService);
  private readonly route = inject(ActivatedRoute);
  private detailRequest = 0;
  readonly opened = signal<{ id: string; summary: string } | null>(null);
  closeDetail() {
    this.detailRequest++;
    this.opened.set(null);
  }
  async toggle(event: AuditEvent) {
    const hide = this.opened()?.id === event.id;
    this.closeDetail();
    if (hide) return;
    const request = this.detailRequest;
    this.error.set("");
    try {
      const reply = await this.api.get<{ summary: string }>(
        "/audit/" + event.id + "/detail",
      );
      if (request === this.detailRequest && this.filtered().includes(event))
        this.opened.set({ id: event.id, summary: reply.summary });
    } catch {
      if (request === this.detailRequest)
        this.error.set("Clinical note unavailable. Refresh and try again.");
    }
  }
  readonly list = new PagedList<AuditEvent>();
  readonly filtered = this.list.rows;
  readonly search = this.list.query;
  readonly loading = this.list.busy;
  readonly error = this.list.error;
  readonly label = label;
  constructor() {
    this.list.reset(
      "/audit",
      this.route.snapshot.queryParamMap.get("entity") ?? "",
    );
    void this.load();
  }
  fmt(iso: string) {
    return dateText(iso, this.api.session()?.tenant.timeZone ?? "UTC", true);
  }
  load() {
    return this.list.load();
  }
}

@Component({
  selector: "vet-settings",
  standalone: true,
  imports: [RouterLink, IconComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">WORKSPACE INFORMATION</div>
        <h1>Your clinical workspace</h1>
        <p>
          Understand the clinic configuration, your access, and what is ready to
          use in this release.
        </p>
      </div>
    </div>
    <div class="settings-grid">
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="clinic" />Clinic & regional settings</h3>
        </div>
        <div class="panel-body">
          <div class="status-line">
            <span>Clinic</span><strong>{{ api.session()!.tenant.name }}</strong>
          </div>
          <div class="status-line">
            <span>Country</span
            ><strong>{{ api.session()!.tenant.country }}</strong>
          </div>
          <div class="status-line">
            <span>Time zone</span
            ><strong>{{ api.session()!.tenant.timeZone }}</strong>
          </div>
          <div class="status-line">
            <span>Currency</span
            ><strong>{{ api.session()!.tenant.currency }}</strong>
          </div>
          <p class="muted small" style="margin-top:16px">
            These settings are configured for this tenant. Clinical timestamps
            are stored in UTC and displayed in the clinic's time zone.
          </p>
        </div>
      </section>
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="user" />Your session</h3>
        </div>
        <div class="panel-body">
          <div class="status-line">
            <span>Name</span><strong>{{ api.session()!.user.name }}</strong>
          </div>
          <div class="status-line">
            <span>Role</span><strong>{{ api.session()!.user.role }}</strong>
          </div>
          <div class="status-line">
            <span>Email</span
            ><strong style="overflow-wrap:anywhere">{{
              api.session()!.user.email
            }}</strong>
          </div>
          <div class="status-line">
            <span>API health</span
            ><span [class]="'pill ' + (health() === 'ok' ? 'green' : '')">{{
              health()
            }}</span>
          </div>
          <p class="muted small" style="margin-top:16px">
            Role permissions are enforced by the server. Administrator access
            does not grant veterinary prescribing or clinical approval.
          </p>
        </div>
      </section>
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="tools" />Language & direction</h3>
        </div>
        <div class="panel-body">
          <p class="muted">
            English is the current interface language. Arabic text can be
            entered in records. You can preview right-to-left layout for
            regional design review.
          </p>
          <div class="form-actions" style="justify-content:flex-start">
            <button
              class="button"
              (click)="preferences.rtl.set(!preferences.rtl())"
            >
              {{
                preferences.rtl()
                  ? "Use left-to-right layout"
                  : "Preview right-to-left layout"
              }}
            </button>
          </div>
          <p class="field-hint" style="margin-top:13px">
            Direction preview does not provide a verified Arabic clinical
            translation. It applies to this browser session.
          </p>
        </div>
      </section>
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="follow" />Service connections</h3>
          <span class="pill">Not connected</span>
        </div>
        <div class="panel-body">
          <p class="muted">
            External labs, imaging devices, messaging, payment providers,
            insurers and government services are not connected in this release.
          </p>
          <p class="muted small" style="margin-top:15px">
            Module records can capture plans and evidence. They do not send
            owner messages, charge a card, post fiscal documents, issue
            certificates or synchronize an external service.
          </p>
        </div>
      </section>
    </div>
    <section class="panel" style="margin-top:20px">
      <div class="panel-header">
        <h3><v-icon name="file" />Implementation boundaries</h3>
        <a class="button small" routerLink="/modules">Explore all modules</a>
      </div>
      <div class="panel-body">
        <div class="status-line">
          <span>Core workflows</span
          ><span class="pill green">Connected to the clinic database</span>
        </div>
        <p class="muted small" style="margin-top:9px">
          Authentication, registered owners and animals, admissions, the
          inpatient whiteboard, scheduled care with outcomes, diagnostic review,
          handover acceptance, discharge and audit.
        </p>
        <div class="status-line" style="margin-top:13px">
          <span>Broad module coverage</span
          ><span class="pill blue">Structured documentation</span>
        </div>
        <p class="muted small" style="margin-top:9px">
          Specific saved forms and documented states for specialty care,
          finance, stock, client services, operations and regional requirements.
          These require further domain workflows and integration work for
          complete operational use.
        </p>
        <div class="status-line" style="margin-top:13px">
          <span>India and Gulf deployment</span
          ><span class="pill amber">Country validation required</span>
        </div>
        <p class="muted small" style="margin-top:9px">
          Clinic time zones and currencies are configurable. Country-specific
          professional rules, prescribing, tax documents, consent, retention,
          data residency and verified translations must be validated before real
          clinical deployment. The application does not certify compliance
          across countries.
        </p>
      </div>
    </section>
  `,
})
export class SettingsComponent {
  readonly api = inject(ApiService);
  readonly preferences = inject(PreferencesService);
  readonly health = signal("Checking…");
  constructor() {
    void this.api
      .get<{ status: string; version: string }>("/health")
      .then((h) => this.health.set(h.status))
      .catch(() => this.health.set("Unavailable"));
  }
}
