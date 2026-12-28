import { Injectable, inject, signal } from "@angular/core";
import {
  HttpClient,
  HttpErrorResponse,
  HttpHeaders,
} from "@angular/common/http";
import { firstValueFrom, fromEvent, takeUntil } from "rxjs";
import { Session } from "./models";

import { ApiError, apiFailure } from "./api-contract";
export { ApiError } from "./api-contract";
@Injectable({ providedIn: "root" })
export class ApiService {
  private readonly http = inject(HttpClient);
  private readonly pendingCommands = new Map<string, string>();
  // Share only overlapping reference reads. Each signed-in session has its own cache.
  private readonly lookups = new WeakMap<
    Session,
    Map<string, Promise<unknown>>
  >();
  readonly session = signal<Session | null>(null);
  readonly ready = signal(false);
  async initialize(): Promise<void> {
    try {
      this.session.set(await this.get<Session>("/auth/me"));
    } catch {
      this.session.set(null);
    } finally {
      this.ready.set(true);
    }
  }
  async login(body: {
    tenantCode: string;
    email: string;
    password: string;
    otp?: string;
  }): Promise<void> {
    this.pendingCommands.clear();
    this.session.set(await this.request<Session>("POST", "/auth/login", body));
  }
  async logout(): Promise<void> {
    await this.post("/auth/logout", {});
    this.pendingCommands.clear();
    this.session.set(null);
  }
  get<T>(path: string, signal?: AbortSignal): Promise<T> {
    const session = this.session();
    if (!session || signal || !/^\/masters\/[a-z_]+$/.test(path))
      return this.request<T>("GET", path, undefined, undefined, signal);
    const current =
      this.lookups.get(session) ?? new Map<string, Promise<unknown>>();
    this.lookups.set(session, current);
    const pending = current.get(path);
    if (pending) return pending as Promise<T>;
    const data = this.request<T>("GET", path).finally(() =>
      current.delete(path),
    );
    current.set(path, data);
    return data;
  }
  post<T>(
    path: string,
    body: unknown,
    key?: string,
    signal?: AbortSignal,
  ): Promise<T> {
    return this.request<T>("POST", path, body, key, signal);
  }
  put<T>(path: string, body: unknown): Promise<T> {
    return this.request<T>("PUT", path, body);
  }
  patch<T>(path: string, body: unknown): Promise<T> {
    return this.request<T>("PATCH", path, body);
  }
  private async request<T>(
    method: string,
    path: string,
    body?: unknown,
    key?: string,
    signal?: AbortSignal,
  ): Promise<T> {
    signal?.throwIfAborted();
    const sessionAtStart = this.session();
    let headers = new HttpHeaders();
    if (method !== "GET" && this.session())
      headers = headers.set("X-CSRF-Token", this.session()!.csrfToken);
    const command =
      method === "POST" &&
      path !== "/owner-summary" &&
      path !== "/owner-booking" &&
      path !== "/clinic/query" &&
      !/^\/expansion\/(checkout|finance|clinical|office|ward|supply|settlements)\/query$/.test(path) &&
      path !== "/clinic/public" &&
      path !== "/directory/search" &&
      !path.startsWith("/auth/")
        ? `${this.session()?.user.id}:${path}:${JSON.stringify(body)}`
        : null;
    if (command) {
      if (
        !this.pendingCommands.has(command) &&
        this.pendingCommands.size >= 128
      )
        throw new Error(
          "Too many unconfirmed saves. Check recent activity before signing in again.",
        );
      const commandKey =
        key ?? this.pendingCommands.get(command) ?? crypto.randomUUID();
      this.pendingCommands.set(command, commandKey);
      headers = headers.set("Idempotency-Key", commandKey);
    }
    try {
      const request = this.http.request<T>(method, `/api${path}`, {
        body,
        headers,
        withCredentials: true,
        timeout: 30000,
      });
      const response = await firstValueFrom(
        signal ? request.pipe(takeUntil(fromEvent(signal, "abort"))) : request,
      );
      if (method !== "GET" && path.startsWith("/masters/") && sessionAtStart)
        this.lookups.delete(sessionAtStart);
      if (command && sessionAtStart === this.session())
        this.pendingCommands.delete(command);
      return response;
    } catch (error) {
      if (
        error instanceof HttpErrorResponse &&
        sessionAtStart === this.session()
      ) {
        if (command && error.status >= 400 && error.status < 500)
          this.pendingCommands.delete(command);
        if (error.status === 401 && path !== "/auth/login") {
          this.pendingCommands.clear();
          this.session.set(null);
        }
        throw apiFailure(error);
      }
      throw error;
    }
  }
}
