import { useEffect, useState, type ReactNode } from "react";
import { Agents } from "./components/Agents";
import { Arena } from "./components/Arena";
import { Autopilot } from "./components/Autopilot";
import { DemoPanel } from "./components/DemoPanel";
import { Liquidity } from "./components/Liquidity";
import { Pitch } from "./components/Pitch";
import { Pools } from "./components/Pools";
import { Portfolio } from "./components/Portfolio";
import { Rivals } from "./components/Rivals";
import { TxLog } from "./components/TxLog";
import { Empty, Toasts } from "./components/ui";
import { WalletCard } from "./components/WalletCard";
import { chain, deployment } from "./lib/env";
import { useWallet } from "./lib/wallet";

const TABS = [
  ["pitch", "Pitch"],
  ["arena", "Arena"],
  ["liquidity", "Liquidity"],
  ["agents", "Agents"],
  ["rivals", "Rivals"],
] as const;

type Tab = (typeof TABS)[number][0];

const route = (): Tab | null => {
  const h = location.hash.slice(1);
  if (h === "advanced") return "pitch";
  return TABS.some(([k]) => k === h) ? (h as Tab) : null;
};

const noArena = (
  <Empty title="No arena yet">
    <p>
      No deployment found. Deploy to the {chain.name} and write <code>deployments/fork.json</code>, or point <code>VITE_DEPLOYMENT</code> at a
      deployment file, then restart <code>pnpm -F app dev</code>.
    </p>
  </Empty>
);

export function App() {
  const [tab, setTab] = useState<Tab | null>(route);
  const [hash, setHash] = useState(location.hash);
  const [theme, setTheme] = useState(() => localStorage.getItem("colosseo.theme") ?? "light");

  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem("colosseo.theme", theme);
  }, [theme]);

  useEffect(() => {
    const on = () => {
      setTab(route());
      setHash(location.hash);
    };
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);

  const toggle = <ThemeToggle theme={theme} onToggle={() => setTheme(theme === "light" ? "dark" : "light")} />;
  return (
    <>
      {tab ? <Advanced tab={tab} setTab={setTab} toggle={toggle} /> : <Home toggle={toggle} pools={hash === "#pools"} />}
      <Toasts />
    </>
  );
}

function Home({ toggle, pools }: { toggle: ReactNode; pools: boolean }) {
  const [open, setOpen] = useState(() => localStorage.getItem("colosseo.rail") !== "closed");
  const { mode } = useWallet();

  useEffect(() => {
    localStorage.setItem("colosseo.rail", open ? "open" : "closed");
  }, [open]);

  return (
    <div className="shell rp-story home">
      <header className="top">
        <Brand />
        <nav className="tabs">
          <button className={`tab${pools ? "" : " is-on"}`} onClick={() => (location.hash = "")}>
            Autopilot
          </button>
          <button className={`tab${pools ? " is-on" : ""}`} onClick={() => (location.hash = "pools")}>
            Pools
          </button>
        </nav>
        <div className="home__actions">
          <a className="link-btn" href="#advanced">
            Advanced
          </a>
          <button className="rp-btn rp-btn--outline rp-btn--sm" aria-pressed={open} onClick={() => setOpen(!open)}>
            {open ? "Hide panel" : "Show panel"}
          </button>
          {toggle}
        </div>
      </header>
      <div className={`home__body${open ? "" : " is-closed"}`}>
        <main className="home__chat">
          {!deployment ? (
            noArena
          ) : (
            <>
              <div className="home__view" hidden={pools}>
                <Autopilot />
              </div>
              {pools && <Pools />}
            </>
          )}
        </main>
        {open && (
          <aside className="home__rail">
            {mode && <WalletCard />}
            {deployment && <Portfolio />}
            <TxLog />
          </aside>
        )}
      </div>
    </div>
  );
}

function Advanced({ tab, setTab, toggle }: { tab: Tab; setTab: (t: Tab) => void; toggle: ReactNode }) {
  const go = (t: Tab) => {
    setTab(t);
    history.replaceState(null, "", `#${t}`);
  };

  return (
    <div className="shell rp-story">
      <header className="top">
        <Brand />
        <nav className="tabs">
          {TABS.map(([k, label]) => (
            <button key={k} className={`tab${tab === k ? " is-on" : ""}`} onClick={() => go(k)}>
              {label}
            </button>
          ))}
        </nav>
        {toggle}
      </header>

      <div className={`layout${tab === "pitch" ? " is-solo" : ""}`}>
        <main>
          {tab === "pitch" ? (
            <Pitch />
          ) : !deployment ? (
            noArena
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
