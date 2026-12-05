import { useEffect, useState } from "react";
import { Agents } from "./components/Agents";
import { Arena } from "./components/Arena";
import { DemoPanel } from "./components/DemoPanel";
import { Liquidity } from "./components/Liquidity";
import { Pitch } from "./components/Pitch";
import { Rivals } from "./components/Rivals";
import { TxLog } from "./components/TxLog";
import { Empty } from "./components/ui";
import { WalletCard } from "./components/WalletCard";
import { chain, deployment } from "./lib/env";

const TABS = [
  ["pitch", "Pitch"],
  ["arena", "Arena"],
  ["liquidity", "Liquidity"],
  ["agents", "Agents"],
  ["rivals", "Rivals"],
] as const;

type Tab = (typeof TABS)[number][0];

const initialTab = (): Tab => {
  const h = location.hash.slice(1);
  return TABS.some(([k]) => k === h) ? (h as Tab) : "pitch";
};

export function App() {
  const [tab, setTab] = useState<Tab>(initialTab);
  const [theme, setTheme] = useState(() => localStorage.getItem("colosseo.theme") ?? "light");

  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem("colosseo.theme", theme);
  }, [theme]);

  useEffect(() => {
    const on = () => setTab(initialTab());
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);

  const go = (t: Tab) => {
    setTab(t);
    history.replaceState(null, "", `#${t}`);
  };

  return (
    <div className="shell rp-story">
      <header className="top">
        <div className="brand">
          <span className="brand__mark" aria-hidden />
          <span className="brand__word">Colosseo</span>
        </div>
        <nav className="tabs">
          {TABS.map(([k, label]) => (
            <button key={k} className={`tab${tab === k ? " is-on" : ""}`} onClick={() => go(k)}>
              {label}
            </button>
          ))}
        </nav>
        <button className="rp-btn rp-btn--outline rp-btn--icon theme" aria-label="Toggle theme" onClick={() => setTheme(theme === "light" ? "dark" : "light")}>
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
      </header>

      <div className={`layout${tab === "pitch" ? " is-solo" : ""}`}>
        <main>
          {tab === "pitch" ? (
            <Pitch />
          ) : !deployment ? (
            <Empty title="No arena yet">
              <p>
                No deployment found. Deploy to the {chain.name} and write <code>deployments/fork.json</code>, or point <code>VITE_DEPLOYMENT</code> at a
                deployment file, then restart <code>pnpm -F app dev</code>.
              </p>
            </Empty>
          ) : tab === "arena" ? (
            <Arena />
          ) : tab === "liquidity" ? (
            <Liquidity />
          ) : tab === "rivals" ? (
            <Rivals />
          ) : (
            <Agents />
          )}
        </main>
        {tab !== "pitch" && (
          <aside className="rail">
            <WalletCard />
            <DemoPanel />
            <TxLog />
          </aside>
        )}
      </div>

      <footer className="rp-checker floor">
        <span className="floor__tag">
          {chain.name} · chain {chain.id}
        </span>
      </footer>
    </div>
  );
}
