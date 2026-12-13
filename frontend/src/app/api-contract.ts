import {
  Directive,
  ElementRef,
  HostListener,
  Input,
  inject,
} from "@angular/core";
import {
  HttpErrorResponse,
  HttpInterceptorFn,
  HttpResponse,
} from "@angular/common/http";
import { map } from "rxjs";

export interface FieldIssue {
  field: string;
  code: string;
  message: string;
}

export class ApiError extends Error {
  constructor(
    message: string,
    public readonly status: number,
    public readonly code: string,
    public readonly requestId?: string,
    public readonly issues: FieldIssue[] = [],
  ) {
    super(message);
  }
}

export const apiContract: HttpInterceptorFn = (req, next) => {
  if (!req.url.startsWith("/api/")) return next(req);
  return next(req.clone({ setHeaders: { "X-API-Version": "2" } })).pipe(
    map((event) => {
      if (
        !(event instanceof HttpResponse) ||
        event.status === 204 ||
        req.method === "HEAD"
      )
        return event;
      const body = event.body;
      if (
        !body ||
        typeof body !== "object" ||
        !("success" in body) ||
        body.success !== true ||
        !("data" in body) ||
        !("code" in body) ||
        typeof body.code !== "string" ||
        !("requestId" in body) ||
        typeof body.requestId !== "string" ||
        !("message" in body) ||
        typeof body.message !== "string"
      )
        throw new ApiError(
          "Unexpected API response. Refresh after the update finishes.",
          event.status,
          "INVALID_RESPONSE",
          event.headers.get("X-Request-ID") ?? undefined,
        );
      return event.clone({ body: body.data });
    }),
  );
};

export function apiFailure(error: HttpErrorResponse): ApiError {
  const response = error.error;
  const detail = response?.success === false ? response : response?.error;
  const requestId =
    response?.requestId ?? error.headers?.get("X-Request-ID") ?? undefined;
  const code =
    typeof detail?.code === "string"
      ? detail.code
      : error.status === 0
        ? "NETWORK_UNAVAILABLE"
        : "REQUEST_FAILED";
  const issues = Array.isArray(detail?.errors)
    ? detail.errors.filter(
        (x: FieldIssue) =>
          x &&
          typeof x.field === "string" &&
          typeof x.code === "string" &&
          typeof x.message === "string",
      )
    : [];
  let message =
    typeof detail?.message === "string"
      ? detail.message
      : error.status === 0
        ? "Connection unavailable. No successful save has been confirmed."
        : "The request could not be completed. Please try again.";
  if (code === "APPT_SLOT_UNAVAILABLE")
    message = "That slot is unavailable. Choose a different time or clinician.";
  if (code === "OUTSIDE_DOCTOR_SHIFT")
    message = "Choose a time inside the doctor’s published shift.";
  if (code === "ENCOUNTER_ALREADY_EXISTS")
    message = "An encounter already exists. Refresh the visit to review it.";
  if (code === "VERSION_CONFLICT")
    message =
      "Someone updated this record. Refresh and review the latest version before saving.";
  if (requestId && (error.status >= 500 || code === "REQUEST_FAILED"))
    message += " Reference " + requestId + ".";
  return new ApiError(message, error.status, code, requestId, issues);
}

// Only decorate fields belonging to the form which submitted this request.
// Never use a server-supplied field name as a CSS selector.
@Directive({ selector: "form[apiIssues]", standalone: true })
export class ApiIssuesDirective {
  private readonly form =
    inject<ElementRef<HTMLFormElement>>(ElementRef).nativeElement;
  private readonly highlighted = new Set<HTMLElement>();

  @Input() set apiIssues(error: ApiError | null) {
    for (const node of this.highlighted) this.clear(node);
    if (!error?.issues.length) return;
    const nodes = Array.from(
      this.form.querySelectorAll<HTMLElement>(
        "[data-field], [name], [formControlName]",
      ),
    );
    for (const issue of error.issues) {
      const key = issue.field.replace(/^(fields|data)\./, "");
      const target = nodes.find((n) =>
        [
          n.dataset["field"],
          n.getAttribute("name"),
          n.getAttribute("formControlName"),
        ].includes(key),
      );
      if (!target) continue;
      this.highlighted.add(target);
      target.classList.add("api-invalid");
      target.setAttribute("aria-invalid", "true");
    }
    this.highlighted.values().next().value?.focus();
  }

  @HostListener("input", ["$event.target"])
  @HostListener("change", ["$event.target"])
  clear(element: EventTarget | null) {
    if (!(element instanceof HTMLElement) || !this.highlighted.delete(element))
      return;
    element.classList.remove("api-invalid");
    element.removeAttribute("aria-invalid");
  }
}
