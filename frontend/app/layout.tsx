import type { Metadata, Viewport } from "next";
import type { ReactNode } from "react";
import "./prototype.css";

export const metadata: Metadata = { title: "HR Payroll" };
export const viewport: Viewport = { width: "device-width", initialScale: 1, viewportFit: "cover" };

// Theme and accent are applied before the first paint, from the same localStorage keys
// the design file uses ('theme', 'acc'), so there is no flash of the wrong colours.
const preload = `try{var t=JSON.parse(localStorage.getItem('theme'));document.documentElement.dataset.theme=t==='dark'?'dark':'light';var a=JSON.parse(localStorage.getItem('acc'));if(a&&/^#[0-9a-f]{6}$/i.test(a))document.documentElement.style.setProperty('--acc',a)}catch(e){document.documentElement.dataset.theme='light'}`;

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en" data-theme="light" suppressHydrationWarning>
      <head>
        <script dangerouslySetInnerHTML={{ __html: preload }} />
        <link rel="preconnect" href="https://fonts.googleapis.com" />
        <link
          rel="stylesheet"
          href="https://fonts.googleapis.com/css2?family=Hind+Siliguri:wght@400;600;700&family=Plus+Jakarta+Sans:wght@400;500;600;700;800&display=swap"
        />
      </head>
      <body>{children}</body>
    </html>
  );
}
