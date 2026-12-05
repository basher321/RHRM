"use client";

import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from "react";
import { useRouter } from "next/navigation";
import { api, ApiError, setCsrf } from "./api";

export interface Me {
  user: { id: string; username: string; display_name: string; email: string | null; home_office_id: string | null };
  roles: { code: string; name: string; scope_kind: string; scope_office_name: string | null }[];
  permissions: Record<string, string[]>;
  menu: { menu_code: string; parent_code: string | null; label_en: string; label_bn: string | null; route: string | null; sort_order: number }[];
  must_change_password: boolean;
  password_expired: boolean;
  idle_expires_at: string;
  absolute_expires_at: string;
  csrf_token?: string | null;
}

interface SessionValue {
  me: Me;
  can: (resource: string, action: string) => boolean;
  isAdmin: boolean;
  secondsLeft: number;
  logout: (message?: string) => Promise<void>;
}

const Ctx = createContext<SessionValue | null>(null);

export function useSession(): SessionValue {
  const v = useContext(Ctx);
  if (!v) throw new Error("useSession outside SessionProvider");
  return v;
}

/** Message shown once on the sign-in page (e.g. after an automatic sign-out). */
export function setLoginMessage(m: string): void {
  try {
    sessionStorage.setItem("rakub_lgmsg", m);
  } catch {
    /* ignore */
  }
}

export function takeLoginMessage(): string {
  try {
    const m = sessionStorage.getItem("rakub_lgmsg") ?? "";
    sessionStorage.removeItem("rakub_lgmsg");
    return m;
  } catch {
    return "";
  }
}

const REFRESH_EVERY_MS = 60_000;

export function SessionProvider({ children }: { children: ReactNode }) {
  const router = useRouter();
  const [me, setMe] = useState<Me | null>(null);
  const [endsAt, setEndsAt] = useState<number>(0);
  const [now, setNow] = useState<number>(() => Date.now());
  const lastRefresh = useRef<number>(0);
  const activity = useRef<boolean>(false);

  const toLogin = useCallback(
    (message?: string) => {
      setCsrf(null);
      if (message) setLoginMessage(message);
      router.replace("/login");
    },
    [router],
  );

  useEffect(() => {
    let alive = true;
    api<Me>("/api/v1/auth/me")
      .then((m) => {
        if (!alive) return;
        // A new or restored tab has an empty sessionStorage: take the token from /me.
        if (m.csrf_token) setCsrf(m.csrf_token);
        if (m.must_change_password || m.password_expired) {
          toLogin("Change your password before continuing.");
          return;
        }
        setMe(m);
        setEndsAt(Math.min(Date.parse(m.idle_expires_at), Date.parse(m.absolute_expires_at)));
        lastRefresh.current = Date.now();
      })
      .catch(() => toLogin());
    return () => {
      alive = false;
    };
  }, [toLogin]);

  // Activity keeps the server session alive: at most one /session call per minute.
  useEffect(() => {
    const mark = () => {
      activity.current = true;
    };
    window.addEventListener("keydown", mark);
    window.addEventListener("pointerdown", mark);
    const t = window.setInterval(() => {
      setNow(Date.now());
      if (activity.current && Date.now() - lastRefresh.current >= REFRESH_EVERY_MS) {
        activity.current = false;
        lastRefresh.current = Date.now();
        api<{ seconds_left: number }>("/api/v1/auth/session")
          .then((s) => setEndsAt(Date.now() + s.seconds_left * 1000))
          .catch(() => undefined);
      }
    }, 1000);
    return () => {
      window.removeEventListener("keydown", mark);
      window.removeEventListener("pointerdown", mark);
      window.clearInterval(t);
    };
  }, []);

  const secondsLeft = endsAt ? Math.max(0, Math.floor((endsAt - now) / 1000)) : 0;

  useEffect(() => {
    if (me && endsAt && secondsLeft <= 0) toLogin("You were signed out after a period without activity.");
  }, [me, endsAt, secondsLeft, toLogin]);

  const logout = useCallback(
    async (message?: string) => {
      try {
        await api("/api/v1/auth/logout", { method: "POST" });
      } catch (e) {
        if (!(e instanceof ApiError)) throw e;
      }
      toLogin(message);
    },
    [toLogin],
  );

  if (!me) return null;
  const can = (resource: string, action: string) => (me.permissions[resource] ?? []).includes(action);
  const isAdmin = "users_roles" in me.permissions || "administration" in me.permissions;
  return <Ctx.Provider value={{ me, can, isAdmin, secondsLeft, logout }}>{children}</Ctx.Provider>;
}

/** Theme and accent colour, kept in localStorage under the design file's keys. */
export function readStore<T>(k: string): T | null {
  try {
    return JSON.parse(localStorage.getItem(k) ?? "null") as T | null;
  } catch {
    return null;
  }
}

export function writeStore(k: string, v: unknown): void {
  try {
    localStorage.setItem(k, JSON.stringify(v));
  } catch {
    /* ignore */
  }
}

export function toggleTheme(): void {
  const dark = document.documentElement.dataset.theme === "dark";
  document.documentElement.dataset.theme = dark ? "light" : "dark";
  writeStore("theme", dark ? "light" : "dark");
}

export function setAccent(c: string): void {
  document.documentElement.style.setProperty("--acc", c);
  writeStore("acc", c);
}
