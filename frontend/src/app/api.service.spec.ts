import "@angular/compiler";
import { completePages } from "./paging";
import { Injector } from "@angular/core";
import {
  HttpClient,
  HttpErrorResponse,
  HttpHeaders,
} from "@angular/common/http";
import { Subject, firstValueFrom, of } from "rxjs";
import { apiContract, apiFailure } from "./api-contract";
import { HttpRequest, HttpResponse } from "@angular/common/http";
import { describe, expect, it, vi } from "vitest";
import { ApiError, ApiService } from "./api.service";
import type { Session } from "./models";

const session: Session = {
  user: {
    id: "user-1",
    name: "Dr Maya",
    email: "doctor@example.test",
    role: "vet",
  },
  tenant: {
    id: "tenant-1",
    name: "Test Clinic",
    code: "demo",
    country: "India",
    currency: "INR",
    timeZone: "Asia/Kolkata",
  },
  csrfToken: "test-csrf-value",
};
function client() {
  const replies: Subject<unknown>[] = [];
  const request = vi.fn(
    (
      _method: string,
      _url: string,
      _options: { headers: HttpHeaders; withCredentials: boolean },
    ) => {
      const reply = new Subject<unknown>();
      replies.push(reply);
      return reply;
    },
  );
  const injector = Injector.create({
    providers: [ApiService, { provide: HttpClient, useValue: { request } }],
  });
  const api = injector.get(ApiService);
  api.session.set(session);
  return { api, request, replies };
}

describe("Authenticated mutation boundaries", () => {
  it("keeps branch queries CSRF-protected and reserves command keys for writes", async () => {
    const { api, request, replies } = client();
    for (const area of ["checkout", "finance", "clinical", "office", "ward", "supply", "settlements"]) {
      for (const method of ["query", "command"]) {
        const result = api.post(`/expansion/${area}/${method}`, { branch: "test", action: "sample" });
        const index = replies.length - 1;
        const headers = request.mock.calls[index][2].headers;
        expect(headers.get("X-CSRF-Token")).toBe(session.csrfToken);
        expect(headers.has("Idempotency-Key")).toBe(method === "command");
        replies[index].next({ id: "sample" });
        await result;
      }
    }
  });
  it("sends browser credentials, CSRF and a command identity without exposing the session cookie", async () => {
    const { api, request, replies } = client();
    const result = api.post("/owners", { name: "Demo Owner" });
    const options = request.mock.calls[0][2];
    expect(request.mock.calls[0].slice(0, 2)).toEqual(["POST", "/api/owners"]);
    expect(options.withCredentials).toBe(true);
    expect(options.headers.get("X-CSRF-Token")).toBe("test-csrf-value");
    expect(options.headers.get("Idempotency-Key")).toMatch(/^[0-9a-f-]{36}$/);
    expect(options.headers.has("Authorization")).toBe(false);
    replies[0].next({ id: "saved-1" });
    await expect(result).resolves.toEqual({ id: "saved-1" });
  });
  it("reuses the same command identity after an unconfirmed network failure", async () => {
    const { api, request, replies } = client();
    const first = api.post("/tasks/task-1/outcome", {
      version: 1,
      status: "completed",
    });
    const failure = expect(first).rejects.toMatchObject({ status: 0 });
    const firstKey = request.mock.calls[0][2].headers.get("Idempotency-Key");
    replies[0].error(new HttpErrorResponse({ status: 0 }));
    await failure;
    const retry = api.post("/tasks/task-1/outcome", {
      version: 1,
      status: "completed",
    });
    expect(request.mock.calls[1][2].headers.get("Idempotency-Key")).toBe(
      firstKey,
    );
    replies[1].next({ id: "task-1", status: "completed" });
    await retry;
    const next = api.post("/tasks/task-1/outcome", {
      version: 1,
      status: "completed",
    });
    expect(request.mock.calls[2][2].headers.get("Idempotency-Key")).not.toBe(
      firstKey,
    );
    replies[2].next({ id: "task-1", status: "completed" });
    await next;
  });
  it("keeps server conflict detail available to the clinical form", async () => {
    const { api, replies } = client();
    const result = api.patch("/admissions/stay-1", { version: 1 });
    const failure = expect(result).rejects.toEqual(
      new ApiError("This record changed. Refresh and retry.", 409, "conflict"),
    );
    replies[0].error(
      new HttpErrorResponse({
        status: 409,
        error: {
          error: {
            code: "conflict",
            message: "This record changed. Refresh and retry.",
          },
        },
      }),
    );
    await failure;
    expect(api.session()).toBe(session);
  });
  it("removes the in-memory session when the server expires it", async () => {
    const { api, replies } = client();
    const result = api.get("/whiteboard");
    const failure = expect(result).rejects.toMatchObject({ status: 401 });
    replies[0].error(new HttpErrorResponse({ status: 401 }));
    await failure;
    expect(api.session()).toBeNull();
  });
  it("does not claim sign-out while the server could not confirm it", async () => {
    const { api, replies } = client();
    const logout = api.logout();
    const failure = expect(logout).rejects.toMatchObject({ status: 0 });
    replies[0].error(new HttpErrorResponse({ status: 0 }));
    await failure;
    expect(api.session()).toBe(session);
  });
});

describe("API version 2", () => {
  it("negotiates v2 and unwraps an array without changing its shape", async () => {
    const request = new HttpRequest("GET", "/api/staff");
    const event = await firstValueFrom(
      apiContract(request, (req) => {
        expect(req.headers.get("X-API-Version")).toBe("2");
        return of(
          new HttpResponse({
            body: {
              success: true,
              code: "OK",
              message: "Request completed.",
              requestId: "r1",
              data: [{ id: 1 }],
            },
          }),
        );
      }),
    );
    expect((event as HttpResponse<unknown>).body).toEqual([{ id: 1 }]);
  });

  it("rejects a malformed success response", async () => {
    const request = new HttpRequest("GET", "/api/staff");
    await expect(
      firstValueFrom(
        apiContract(request, () =>
          of(new HttpResponse({ body: { success: true } })),
        ),
      ),
    ).rejects.toMatchObject({ code: "INVALID_RESPONSE" });
  });

  it("asks for a refresh only for stale records", () => {
    const stale = apiFailure(
      new HttpErrorResponse({
        status: 409,
        error: {
          success: false,
          code: "VERSION_CONFLICT",
          message: "Conflict",
          requestId: "r3",
          errors: [
            { field: "version", code: "VERSION_CONFLICT", message: "Refresh." },
          ],
        },
      }),
    );
    expect(stale.message).toMatch(/refresh/i);
    expect(stale.issues[0].field).toBe("version");
  });

  it("preserves field paths, business codes and request IDs", () => {
    const conflict = apiFailure(
      new HttpErrorResponse({
        status: 409,
        error: {
          success: false,
          code: "APPT_SLOT_UNAVAILABLE",
          message: "Conflict",
          requestId: "r2",
          errors: [
            {
              code: "APPT_SLOT_UNAVAILABLE",
              field: "data.starts_at",
              message: "Pick another slot.",
            },
          ],
        },
      }),
    );
    expect(conflict.code).toBe("APPT_SLOT_UNAVAILABLE");
    expect(conflict.requestId).toBe("r2");
    expect(conflict.issues[0].field).toBe("data.starts_at");
    expect(conflict.message).not.toMatch(/refresh/i);
  });
});

describe("Paged clinical reads", () => {
  it("deduplicates concurrent master reads only in the same session", async () => {
    const { api, replies, request } = client();
    const one = api.get("/masters/breeds"),
      two = api.get("/masters/breeds");
    expect(request).toHaveBeenCalledTimes(1);
    api.session.set({ ...session });
    const other = api.get("/masters/breeds");
    expect(request).toHaveBeenCalledTimes(2);
    replies[0].next(["one"]);
    replies[1].next(["two"]);
    expect(await Promise.all([one, two, other])).toEqual([
      ["one"],
      ["one"],
      ["two"],
    ]);
  });
  it("cancels obsolete searches at the HTTP subscription", async () => {
    const { api, replies } = client();
    const ctl = new AbortController();
    const result = api.get("/owners?page=0", ctl.signal);
    expect(replies[0].observed).toBe(true);
    ctl.abort();
    await expect(result).rejects.toBeDefined();
    expect(replies[0].observed).toBe(false);
  });
  it("restarts a changed snapshot without mixing revisions", async () => {
    const input = [
      { revision: 1, more: true, items: [0] },
      { revision: 2, more: false, items: [2] },
      { revision: 2, more: true, items: [1] },
      { revision: 2, more: false, items: [2] },
    ];
    const result = await completePages(
      async () => input.shift()!,
      (x) => x.items,
      new AbortController().signal,
    );
    expect(result.items).toEqual([1, 2]);
  });
  it("rejects a broken continuation", async () => {
    await expect(
      completePages(
        async (i) => ({ revision: 1, more: true, items: i ? [] : [1] }),
        (x) => x.items,
        new AbortController().signal,
      ),
    ).rejects.toThrow(/incomplete/);
  });
});
