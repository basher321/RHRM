import type { NextConfig } from "next";

// The browser talks only to the Next.js server; /api/* is passed to the FastAPI backend,
// so the session cookie stays same-origin and no CORS setting is needed.
const backend = process.env.RAKUB_BACKEND_URL ?? "http://127.0.0.1:8000";

const config: NextConfig = {
  reactStrictMode: true,
  poweredByHeader: false,
  experimental: {
    // Uploads pass through /api; the default 10 MB cut the old HR system's database
    // dump (Settings > Data Upload, backend limit 512 MB).
    proxyClientMaxBodySize: "520mb",
  },
  async rewrites() {
    return [{ source: "/api/:path*", destination: `${backend}/api/:path*` }];
  },
};

export default config;
