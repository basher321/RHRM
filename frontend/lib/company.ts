"use client";

// Company profile: the design file's defaults (CO_DEF), replaced by the saved profile from
// GET /api/v1/public/company (spec 911) as soon as it has loaded - see useCompany().

import { useEffect, useState } from "react";

export const CO = {
  nameEn: "Rajshahi Krishi Unnayan Bank",
  nameBn: "রাজশাহী কৃষি উন্নয়ন ব্যাংক",
  short: "RAKUB",
  descBn: "উত্তর-পশ্চিমাঞ্চলে রাষ্ট্রীয় মালিকানাধীন একটি বিশেষায়িত ব্যাংক",
  dept: "Human Resources Division, Head Office",
  tagline: "Smart People • Smart Management • A Stronger Bank",
  intro: "A modern HR Payroll system for efficient employee management, attendance tracking and payroll processing.",
  slogan: "সেবা, উন্নয়ন ও সমৃদ্ধির পথে...",
  address: "",
  phone: "+8802-XXXXXXX",
  logo: "/lg_seal.png",
  building: "/lg_bld.jpg",
  email: "",
  web: "",
  watermark: true,
};

export type Company = typeof CO;

/** The API's public profile -> the design's CO fields. */
export interface PublicProfile {
  name_en: string;
  name_bn: string | null;
  short_name: string;
  description_line: string | null;
  dept_line: string | null;
  address: string | null;
  phone: string | null;
  email: string | null;
  website: string | null;
  signin_headline: string | null;
  signin_intro: string | null;
  signin_slogan: string | null;
  watermark: boolean;
  has_logo: boolean;
  updated_at: string;
}

export function companyOf(p: PublicProfile): Company {
  return {
    ...CO,
    nameEn: p.name_en,
    nameBn: p.name_bn ?? "",
    short: p.short_name,
    descBn: p.description_line ?? "",
    dept: p.dept_line ?? "",
    tagline: p.signin_headline ?? "",
    intro: p.signin_intro ?? "",
    slogan: p.signin_slogan ?? "",
    address: p.address ?? "",
    phone: p.phone ?? "",
    email: p.email ?? "",
    web: p.website ?? "",
    watermark: p.watermark,
    logo: p.has_logo ? `/api/v1/public/company/logo?v=${encodeURIComponent(p.updated_at)}` : CO.logo,
  };
}

let cached: Company | null = null;
let pending: Promise<Company> | null = null;
const listeners = new Set<(c: Company) => void>();

function loadCompany(): Promise<Company> {
  pending ??= fetch("/api/v1/public/company", { cache: "no-store" })
    .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
    .then((p: PublicProfile) => {
      cached = companyOf(p);
      return cached;
    })
    .catch(() => {
      pending = null;
      return CO;
    });
  return pending;
}

/** Called by the Company Profile page after saving, so every screen shows the change. */
export function setCompany(p: PublicProfile): void {
  cached = companyOf(p);
  pending = Promise.resolve(cached);
  listeners.forEach((f) => f(cached as Company));
}

/** The saved company profile (design defaults until it has loaded). */
export function useCompany(): Company {
  const [co, setCo] = useState<Company>(cached ?? CO);
  useEffect(() => {
    listeners.add(setCo);
    void loadCompany().then(setCo);
    return () => {
      listeners.delete(setCo);
    };
  }, []);
  return co;
}

// Office list shown on the sign-in page (BRANCHES in the design file).
export const BRANCHES = [
  "Head Office, Rajshahi",
  "Dhaka Liaison Office",
  "Rajshahi Zone",
  "Bogura Zone",
  "Rangpur Zone",
  "Dinajpur Zone",
  "Pabna Zone",
  "Kushtia Zone",
  "Natore Branch",
  "Naogaon Branch",
  "Joypurhat Branch",
  "Sirajganj Branch",
] as const;

export const ACCENTS: [string, string][] = [
  ["#4f46e5", "Indigo"],
  ["#0f766e", "Teal"],
  ["#047857", "Emerald"],
  ["#be123c", "Rose"],
  ["#7c3aed", "Violet"],
  ["#c2410c", "Orange"],
];

/** Page id (as in the design file) -> URL. */
export function pageHref(p: string): string {
  if (p === "dash") return "/";
  if (p.startsWith("crud:")) return "/crud/" + p.slice(5);
  return "/" + p;
}

/** URL -> page id. */
export function pageOf(pathname: string): string {
  if (pathname === "/" || pathname === "") return "dash";
  if (pathname.startsWith("/crud/")) return "crud:" + decodeURIComponent(pathname.slice(6));
  return pathname.slice(1);
}
