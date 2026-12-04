"use client";

// "Pin to my menu" (S.pin in the design): a per-browser list of register keys shown in
// the sidebar under "My menu". Kept in localStorage like the design; the server's
// shortcuts API cannot remove an item, so it is not used for pins.

import { useEffect, useState } from "react";
import { readStore, writeStore } from "./session";

const KEY = "pin";
const EVENT = "rakub-pins";

export function readPins(): string[] {
  const v = readStore<unknown>(KEY);
  return Array.isArray(v) ? v.filter((x): x is string => typeof x === "string") : [];
}

export function togglePin(key: string): void {
  const now = readPins();
  writeStore(KEY, now.includes(key) ? now.filter((x) => x !== key) : [...now, key]);
  window.dispatchEvent(new Event(EVENT));
}

export function usePins(): string[] {
  const [pins, setPins] = useState<string[]>([]);
  useEffect(() => {
    const load = () => setPins(readPins());
    load();
    window.addEventListener(EVENT, load);
    window.addEventListener("storage", load);
    return () => {
      window.removeEventListener(EVENT, load);
      window.removeEventListener("storage", load);
    };
  }, []);
  return pins;
}
