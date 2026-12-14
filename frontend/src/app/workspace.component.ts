import { TranslatePipe } from "./translate.pipe";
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
  imports: [TranslatePipe, FormsModule, PagerComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">{{ 'TRACEABILITY' | tr }}</div>
        <h1>{{ 'Activity &amp; audit' | tr }}</h1>
        <p>
          {{ 'Recorded actions with who performed them and when. Audit records are read-only.' | tr }}
        </p>
      </div>
      <button
        class="button"
        (click)="closeDetail(); load()"
        [disabled]="loading()"
      >
        {{ 'Refresh' | tr }}
      </button>
    </div>
    @if (error()) {
      <div class="notice danger" role="alert" style="margin-bottom:18px">
        {{ error() | tr }}
      </div>
    }
    <section class="panel">
      <div class="toolbar">
        <label class="search"
          >{{ 'Find an event' | tr }}<input
            type="search"
            [ngModel]="search()"
            (ngModelChange)="closeDetail(); list.search($event)"
            maxlength="200"
            [placeholder]="'Actor, action, record ID or summary' | tr" /></label
        ><span class="filter-summary"
          >{{ filtered().length }} {{ 'events on this page' | tr }}</span
        >
        @if (search()) {
          <button class="button small" (click)="closeDetail(); list.search('')">
            {{ 'Clear filter' | tr }}
          </button>
        }
      </div>
      @if (loading()) {
        <div class="loading">{{ 'Loading recorded actions…' | tr }}</div>
      } @else {
        <div class="table-scroll">
          <table class="data-table">
            <thead>
              <tr>
                <th scope="col">{{ 'When / who' | tr }}</th>
                <th scope="col">{{ 'Action' | tr }}</th>
                <th scope="col">{{ 'Details' | tr }}</th>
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
                    {{ label(event.action) | tr }}<span class="sub-value">{{ label(event.entityType) | tr }}</span>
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
                        {{ (opened()?.id === event.id
                            ? "Hide clinical note"
                            : "View clinical note") | tr }}
                      </button>
                    }
                    @if (event.requestId) {
                      <small class="sub-value" style="overflow-wrap:anywhere"
                        >{{ 'Request' | tr }} {{ event.requestId }}</small
                      >
                    }
                  </td>
                </tr>
              } @empty {
                <tr>
                  <td colspan="3">
                    <div class="empty-state">
                      <h3>{{ 'No events match this view' | tr }}</h3>
                      <p>
                        {{ 'Authorized actions will appear after they are committed.' | tr }}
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
        <span>{{ 'Times shown in' | tr }} {{ api.session()!.tenant.timeZone }}.</span
        ><span>{{ 'Search covers the full clinic audit history.' | tr }}</span>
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
  imports: [TranslatePipe, RouterLink, IconComponent],
  template: `
    <div class="page-heading">
      <div>
        <div class="eyebrow">{{ 'WORKSPACE INFORMATION' | tr }}</div>
        <h1>{{ 'Your clinical workspace' | tr }}</h1>
        <p>
          {{ 'Understand the clinic configuration, your access, and what is ready to use in this release.' | tr }}
        </p>
      </div>
    </div>
    <div class="settings-grid">
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="clinic" />{{ 'Clinic &amp; regional settings' | tr }}</h3>
        </div>
        <div class="panel-body">
          <div class="status-line">
            <span>{{ 'Clinic' | tr }}</span><strong>{{ api.session()!.tenant.name }}</strong>
          </div>
          <div class="status-line">
            <span>{{ 'Country' | tr }}</span
            ><strong>{{ api.session()!.tenant.country }}</strong>
          </div>
          <div class="status-line">
            <span>{{ 'Time zone' | tr }}</span
            ><strong>{{ api.session()!.tenant.timeZone }}</strong>
          </div>
          <div class="status-line">
            <span>{{ 'Currency' | tr }}</span
            ><strong>{{ api.session()!.tenant.currency }}</strong>
          </div>
          <p class="muted small" style="margin-top:16px">
            {{ 'These settings are configured for this tenant. Clinical timestamps are stored in UTC and displayed in the clinic\'s time zone.' | tr }}
          </p>
        </div>
      </section>
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="user" />{{ 'Your session' | tr }}</h3>
        </div>
        <div class="panel-body">
          <div class="status-line">
            <span>{{ 'Name' | tr }}</span><strong>{{ api.session()!.user.name }}</strong>
          </div>
          <div class="status-line">
            <span>{{ 'Role' | tr }}</span><strong>{{ api.session()!.user.role | tr }}</strong>
          </div>
          <div class="status-line">
            <span>{{ 'Email' | tr }}</span
            ><strong style="overflow-wrap:anywhere">{{
              api.session()!.user.email
            }}</strong>
          </div>
          <div class="status-line">
            <span>{{ 'API health' | tr }}</span
            ><span [class]="'pill ' + (health() === 'ok' ? 'green' : '')">{{ health() | tr }}</span>
          </div>
          <p class="muted small" style="margin-top:16px">
            {{ 'Role permissions are enforced by the server. Administrator access does not grant veterinary prescribing or clinical approval.' | tr }}
          </p>
        </div>
      </section>
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="tools" />{{ 'Language &amp; direction' | tr }}</h3>
        </div>
        <div class="panel-body">
          <p class="muted">
            {{ 'Choose an interface language. This browser remembers your selection.' | tr }}
          </p>
          <div class="form-actions" style="justify-content:flex-start">
            <button
              class="button settings-language"
              [attr.lang]="preferences.rtl() ? 'en' : 'ar'"
              [disabled]="preferences.loading()" (click)="preferences.toggle()"
            >
              {{ preferences.rtl() ? 'English' : 'العربية' }}
            </button>
          </div>
          <p class="field-hint" style="margin-top:13px">
            {{ 'Patient names, clinical notes and saved data stay in their original language.' | tr }}
          </p>
        </div>
      </section>
      <section class="panel">
        <div class="panel-header">
          <h3><v-icon name="follow" />{{ 'Service connections' | tr }}</h3>
          <span class="pill">{{ 'Not connected' | tr }}</span>
        </div>
        <div class="panel-body">
          <p class="muted">
            {{ 'External labs, imaging devices, messaging, payment providers, insurers and government services are not connected in this release.' | tr }}
          </p>
          <p class="muted small" style="margin-top:15px">
            {{ 'Module records can capture plans and evidence. They do not send owner messages, charge a card, post fiscal documents, issue certificates or synchronize an external service.' | tr }}
          </p>
        </div>
      </section>
    </div>
    <section class="panel" style="margin-top:20px">
      <div class="panel-header">
        <h3><v-icon name="file" />{{ 'Implementation boundaries' | tr }}</h3>
        <a class="button small" routerLink="/modules">{{ 'Explore all modules' | tr }}</a>
      </div>
      <div class="panel-body">
        <div class="status-line">
          <span>{{ 'Core workflows' | tr }}</span
          ><span class="pill green">{{ 'Connected to the clinic database' | tr }}</span>
        </div>
        <p class="muted small" style="margin-top:9px">
          {{ 'Authentication, registered owners and animals, admissions, the inpatient whiteboard, scheduled care with outcomes, diagnostic review, handover acceptance, discharge and audit.' | tr }}
        </p>
        <div class="status-line" style="margin-top:13px">
          <span>{{ 'Broad module coverage' | tr }}</span
          ><span class="pill blue">{{ 'Structured documentation' | tr }}</span>
        </div>
        <p class="muted small" style="margin-top:9px">
          {{ 'Specific saved forms and documented states for specialty care, finance, stock, client services, operations and regional requirements. These require further domain workflows and integration work for complete operational use.' | tr }}
        </p>
        <div class="status-line" style="margin-top:13px">
          <span>{{ 'India and Gulf deployment' | tr }}</span
          ><span class="pill amber">{{ 'Country validation required' | tr }}</span>
        </div>
        <p class="muted small" style="margin-top:9px">
          {{ 'Clinic time zones and currencies are configurable. Country-specific professional rules, prescribing, tax documents, consent, retention, data residency and verified translations must be validated before real clinical deployment. The application does not certify compliance across countries.' | tr }}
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
