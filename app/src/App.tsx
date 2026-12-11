import { useEffect, useState, type ReactNode } from "react";
import { Landing } from "./components/Landing";
import { Empty, Toasts } from "./components/ui";
import { Wizard } from "./components/Wizard";
import { chain, deployment } from "./lib/env";
import { track } from "./lib/posthog";

const isDemo = () => location.hash === "#demo";

const noArena = (
  <Empty title="No arena yet">
    <p>
      No deployment found. Deploy to {chain.name} and write <code>deployments/base-sepolia.json</code>, or point <code>VITE_DEPLOYMENT</code> at a
      deployment file, then restart <code>pnpm -F app dev</code>.
    </p>
  </Empty>
);

export function App() {
  const [demo, setDemo] = useState(isDemo);
  const [theme, setTheme] = useState(() => localStorage.getItem("colosseo.theme") ?? "light");

  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem("colosseo.theme", theme);
  }, [theme]);

  useEffect(() => {
    if (isDemo()) track("demo_opened");
    const on = () => {
      setDemo(isDemo());
      if (isDemo()) track("demo_opened");
      window.scrollTo(0, 0);
    };
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);

  const toggle = <ThemeToggle theme={theme} onToggle={() => setTheme(theme === "light" ? "dark" : "light")} />;
  return (
    <>
      {demo ? <Demo toggle={toggle} /> : <Landing brand={<Brand />} toggle={toggle} />}
      <Toasts />
    </>
  );
}

function Demo({ toggle }: { toggle: ReactNode }) {
  return (
    <div className="shell rp-story home">
      <header className="top">
        <a className="brand-link" href="#" aria-label="Colosseo home">
          <Brand />
        </a>
        <div className="home__actions">
          <a className="link-btn" href="#">
            Home
          </a>
          {toggle}
        </div>
      </header>
      <div className="home__body">
        <main className="home__chat">{deployment ? <Wizard /> : noArena}</main>
      </div>
    </div>
  );
}

function Brand() {
  return (
    <div className="brand">
      <span className="brand__mark" aria-hidden />
      <span className="brand__word">Colosseo</span>
    </div>
  );
}

function ThemeToggle({ theme, onToggle }: { theme: string; onToggle: () => void }) {
  return (
    <button className="rp-btn rp-btn--outline rp-btn--icon theme" aria-label="Toggle theme" onClick={onToggle}>
      {theme === "light" ? (
        <svg viewBox="0 0 24 24">
          <path d="M20 14.5A8 8 0 0 1 9.5 4 8 8 0 1 0 20 14.5z" />
        </svg>
      ) : (
        <svg viewBox="0 0 24 24">
          <circle cx="12" cy="12" r="4" />
          <path d="M12 2v2M12 20v2M2 12h2M20 12h2M5 5l1.5 1.5M17.5 17.5 19 19M5 19l1.5-1.5M17.5 6.5 19 5" />
        </svg>
      )}
    </button>
  );
}
