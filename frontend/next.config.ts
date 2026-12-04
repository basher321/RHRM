import type { NextConfig } from "next";

// The browser talks only to the Next.js server; /api/* is passed to the FastAPI backend,
// so the session cookie stays same-origin and no CORS setting is needed.
const backend = process.env.RAKUB_BACKEND_URL ?? "http://127.0.0.1:8000";

const config: NextConfig = {
  reactStrictMode: true,
  poweredByHeader: false,
  async rewrites() {
    return [{ source: "/api/:path*", destination: `${backend}/api/:path*` }];
  },
};

export default config;
