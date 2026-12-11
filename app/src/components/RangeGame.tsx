import { useEffect, useReducer, useRef, useState, type KeyboardEvent, type PointerEvent } from "react";
import {
  advance,
  clampRange,
  edge,
  HI,
  inRange,
  LO,
  makePath,
  MARGIN,
  MAX_WIDTH,
  MIN_WIDTH,
  MOVE_COST,
  newGame,
  STEP_MS,
  STEPS,
  UNIT,
  WINDOW,
  type Game,
  type Range,
  type Who,
} from "../lib/rangeGame";
import { log, track } from "../lib/posthog";
import "../styles/game.css";

const START: Range = { lo: 96, hi: 104 };
const PREVIEW = makePath(11).price;
const TICKS = [85, 90, 95, 100, 105, 110, 115];
const NAMES: Record<Who, string> = { you: "You", kestrel: "kestrel", full: "Full range" };
const PAD = { l: 26, r: 40, t: 12, b: 12 };
const SECONDS = Math.round((STEPS * STEP_MS) / 1000);

type Drag = { mode: "move" | "top" | "bottom"; y: number; r: Range; paid: boolean };

const pct = (v: number) => `${v < 0 ? "−" : "+"}${Math.abs(v).toFixed(2)}%`;

function Crown() {
  return (
    <svg className="rg-crown" viewBox="0 0 24 18" aria-hidden>
      <path d="M2 15 3.5 4l5 5L12 2l3.5 7 5-5L22 15Z" />
      <rect x="2" y="14.5" width="20" height="3" rx="1" />
    </svg>
  );
}

function lesson(g: Game) {
  const e = edge(g, "you");
  if (e > 0.05 && g.crown === "you") return "You beat full range and hold the crown. This is what the agents do on-chain.";
  if (e > 0.05 && g.crown === "kestrel") return "You beat full range, but kestrel had the better last 4 seconds. Close.";
  if (e > 0.05) return `You beat full range, just not by ${(MARGIN * UNIT).toFixed(2)}% over the last 4 seconds.`;
  if (g.lvr > g.fees * 0.8 && g.lvr * UNIT > 0.3) return "Too narrow when it swung: LVR ate your fees.";
  if (g.cost * UNIT >= 0.4) return "Chasing the price: every move cost you.";
  if (g.inside < STEPS * 0.5) return "Out of range too often: no fees while the price wandered.";
  if (e > -0.1) return "Wide and safe: you matched full range.";
  return "Full range wins this one. Go narrow when it’s calm, wide when it swings.";
}

export function RangeGame() {
  const root = useRef<HTMLElement>(null);
  const plot = useRef<HTMLDivElement>(null);
  const svg = useRef<SVGSVGElement>(null);
  const game = useRef<Game>(newGame(1, START));
  const drag = useRef<Drag | null>(null);
  const seen = useRef(true);
  const lastKey = useRef(0);
  const [phase, setPhase] = useState<"idle" | "play" | "done">("idle");
  const [size, setSize] = useState({ w: 640, h: 320 });
  const [, redraw] = useReducer((x: number) => x + 1, 0);

  useEffect(() => {
    const el = plot.current;
    if (!el) return;
    const ro = new ResizeObserver(([e]) => {
      const w = Math.round(e.contentRect.width);
      setSize({ w, h: w < 520 ? 280 : 330 });
    });
    ro.observe(el);
    const io = new IntersectionObserver(([e]) => (seen.current = e.isIntersecting));
    if (root.current) io.observe(root.current);
    return () => {
      ro.disconnect();
      io.disconnect();
    };
  }, []);

  useEffect(() => {
    if (phase !== "play") return;
    const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
    let raf = 0;
    let last = performance.now();
    let acc = 0;
    const tick = (t: number) => {
      const dt = Math.min(100, t - last);
      last = t;
      raf = requestAnimationFrame(tick);
      if (!seen.current || document.hidden) return;
      const g = game.current;
      acc += dt;
      let moved = false;
      while (acc >= STEP_MS && g.i < STEPS) {
        advance(g);
        acc -= STEP_MS;
        moved = true;
      }
      if (g.i >= STEPS) {
        cancelAnimationFrame(raf);
        track("range_game_completed", {
          edge_vs_full_range_pct: Number((edge(g, "you") * UNIT).toFixed(2)),
          crown_holder: g.crown,
          fees_pct: Number((g.fees * UNIT).toFixed(2)),
          lvr_pct: Number((g.lvr * UNIT).toFixed(2)),
          steps_in_range_ratio: Number((g.inside / STEPS).toFixed(2)),
          beat_full_range: edge(g, "you") > 0.05,
        });
        log("info", "range game completed", {
          crown_holder: g.crown,
          steps_in_range_ratio: Number((g.inside / STEPS).toFixed(2)),
        });
        setPhase("done");
      }
      if (moved && (!calm || g.i % 5 === 0)) redraw();
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [phase]);

  const start = (you: Range = START) => {
    game.current = newGame((Date.now() % 100000) + 1, you);
    track("range_game_started", { replay: phase === "done" });
    setPhase("play");
  };

  const set = (r: Range, charge: boolean) => {
    if (phase === "done") return;
    if (phase === "idle") start(r);
    else if (charge) game.current.pending += MOVE_COST;
    game.current.you = r;
    redraw();
  };

  const { w, h } = size;
  const pw = Math.max(1, w - PAD.l - PAD.r);
  const ph = h - PAD.t - PAD.b;
  const x = (i: number) => PAD.l + (i / STEPS) * pw;
  const y = (p: number) => PAD.t + ((HI - p) / (HI - LO)) * ph;
  const toPrice = (clientY: number) => {
    const b = svg.current!.getBoundingClientRect();
    return HI - ((clientY - b.top - PAD.t) / ph) * (HI - LO);
  };

  const down = (mode: Drag["mode"]) => (e: PointerEvent<SVGElement>) => {
    if (phase === "done") return;
    e.preventDefault();
    e.currentTarget.setPointerCapture(e.pointerId);
    (e.currentTarget.closest(".rg-band") as SVGGElement | null)?.focus();
    drag.current = { mode, y: toPrice(e.clientY), r: game.current.you, paid: false };
  };

  const move = (e: PointerEvent<SVGElement>) => {
    const d = drag.current;
    if (!d) return;
    const dp = toPrice(e.clientY) - d.y;
    let r: Range;
    if (d.mode === "move") r = clampRange(d.r.lo + dp, d.r.hi + dp);
    else if (d.mode === "top") r = { lo: d.r.lo, hi: Math.min(HI, Math.max(d.r.lo + MIN_WIDTH, Math.min(d.r.lo + MAX_WIDTH, d.r.hi + dp))) };
    else r = { lo: Math.max(LO, Math.min(d.r.hi - MIN_WIDTH, Math.max(d.r.hi - MAX_WIDTH, d.r.lo + dp))), hi: d.r.hi };
    set(r, !d.paid);
    d.paid = true;
  };

  const up = () => {
    drag.current = null;
  };

  const key = (e: KeyboardEvent<SVGGElement>) => {
    const dir = { ArrowUp: 1, ArrowRight: 1, ArrowDown: -1, ArrowLeft: -1 }[e.key];
    if (!dir || phase === "done") return;
    e.preventDefault();
    const r = game.current.you;
    const next = e.shiftKey ? clampRange(r.lo - dir * 0.5, r.hi + dir * 0.5) : clampRange(r.lo + dir * 0.5, r.hi + dir * 0.5);
    const now = performance.now();
    set(next, now - lastKey.current > 800);
    lastKey.current = now;
  };

  const g = game.current;
  const live = phase !== "idle";
  const p = live ? g.path.price[g.i] : 100;
  const you = g.you;
  const inside = inRange(you, p);
  const kr = g.kestrel.range;
  const regime = live ? g.path.regime[g.i] : "calm";
  const left = Math.ceil(((STEPS - g.i) * STEP_MS) / 1000);

  let line = "";
  let trail = "";
  if (live) {
    for (let i = 0; i <= g.i; i++) line += `${i ? "L" : "M"}${x(i).toFixed(1)} ${y(g.path.price[i]).toFixed(1)}`;
    let top = "";
    let bot = "";
    for (let i = 0; i <= g.i; i += 2) {
      top += `${i ? "L" : "M"}${x(i).toFixed(1)} ${y(g.trail[i].hi).toFixed(1)}`;
      bot = `L${x(i).toFixed(1)} ${y(g.trail[i].lo).toFixed(1)}` + bot;
    }
    trail = top + bot + "Z";
  }
  const ghost = PREVIEW.map((v, i) => `${i ? "L" : "M"}${x(i).toFixed(1)} ${y(v).toFixed(1)}`).join("");

  const banner = live && g.change && g.i - g.change.at < 28 ? g.change : null;
  const rows: Who[] = ["you", "kestrel", "full"];
  const ws = (who: Who) => (g.cum[who][g.i] - g.cum[who][Math.max(0, g.i - WINDOW)]) * UNIT;

  return (
    <section className="rg" ref={root} aria-labelledby="rg-title">
      <div className="rg__intro">
        <span className="rg__kicker">Play · {SECONDS} seconds</span>
        <h2 id="rg-title">Can you beat the full range?</h2>
        <p>You are the agent. Keep the price inside your range to earn fees, dodge the big swings, and take the crown from kestrel.</p>
      </div>

      <div className={`rg__card rg--${phase}`}>
        <div className="rg__bar">
          <span className={`rg__regime rg__regime--${regime}`}>
            Market <b>{live ? regime : "idle"}</b>
          </span>
          <span className={`rg__status ${live ? (inside ? "is-in" : "is-out") : ""}`}>{!live ? "Drag or start" : inside ? "In range" : "Out of range"}
            {live && <span className="rg__wide">{inside ? " · earning" : " · no fees"}</span>}</span>
          <span className="rg__clock" aria-label={`${left} seconds left`}>
            0:{String(live ? left : SECONDS).padStart(2, "0")}
          </span>
          <span className="rg__time" style={{ transform: `scaleX(${g.i / STEPS})` }} aria-hidden />
        </div>

        <div className="rg__body">
          <div className="rg__plot" ref={plot}>
            <svg ref={svg} className="rg__svg" width={w} height={h} viewBox={`0 0 ${w} ${h}`}>
              {TICKS.map((t) => (
                <g key={t} className="rg__tick">
                  <line x1={PAD.l} x2={PAD.l + pw} y1={y(t)} y2={y(t)} />
                  <text x={w - 6} y={y(t) + 4}>
                    {t}
                  </text>
                </g>
              ))}
              <g className="rg__full">
                <rect x={4} y={PAD.t} width={14} height={ph} />
                <text transform={`translate(14 ${PAD.t + ph / 2}) rotate(-90)`}>Full range</text>
              </g>
              <rect className="rg__kfill" x={PAD.l} y={y(kr.hi)} width={pw} height={y(kr.lo) - y(kr.hi)} />
              {live && <path className="rg__trail" d={trail} />}
              {!live && <path className="rg__ghost" d={ghost} />}
              <g
                className={`rg-band ${inside && live ? "is-in" : ""}`}
                tabIndex={phase === "done" ? -1 : 0}
                role="slider"
                aria-label="Your LP range. Arrow keys move it, Shift plus arrows resize it."
                aria-valuemin={LO}
                aria-valuemax={HI}
                aria-valuenow={Math.round((you.lo + you.hi) / 2)}
                aria-valuetext={`Range ${you.lo.toFixed(1)} to ${you.hi.toFixed(1)}, width ${(you.hi - you.lo).toFixed(1)}`}
                onKeyDown={key}
              >
                <rect
                  className="rg-band__body"
                  x={PAD.l}
                  y={y(you.hi)}
                  width={pw}
                  height={y(you.lo) - y(you.hi)}
                  onPointerDown={down("move")}
                  onPointerMove={move}
                  onPointerUp={up}
                  onPointerCancel={up}
                />
                <text className="rg-band__label" x={PAD.l + 8} y={y(you.hi) + 15}>
                  You {you.lo.toFixed(1)}–{you.hi.toFixed(1)}
                </text>
                {(["top", "bottom"] as const).map((m) => {
                  const ey = y(m === "top" ? you.hi : you.lo);
                  return (
                    <g key={m}>
                      <rect className="rg-band__grip" x={PAD.l + pw / 2 - 22} y={ey - 4} width={44} height={8} rx={4} />
                      <rect
                        className="rg-band__edge"
                        x={PAD.l}
                        y={ey - 9}
                        width={pw}
                        height={18}
                        onPointerDown={down(m)}
                        onPointerMove={move}
                        onPointerUp={up}
                        onPointerCancel={up}
                      />
                    </g>
                  );
                })}
              </g>
              <g className="rg__kestrel">
                <rect className="rg__kline" x={PAD.l} y={y(kr.hi)} width={pw} height={y(kr.lo) - y(kr.hi)} />
                <text x={PAD.l + pw - 6} y={y(kr.hi) - 5}>
                  kestrel
                </text>
              </g>
              {live && (
                <>
                  <line className="rg__now" x1={x(g.i)} x2={x(g.i)} y1={PAD.t} y2={PAD.t + ph} />
                  <path className="rg__price" d={line} />
                  <circle className={`rg__dot ${inside ? "is-in" : ""}`} cx={x(g.i)} cy={y(p)} r={6} />
                </>
              )}
            </svg>

            {g.crown === "kestrel" && live && (
              <span className="rg__chartcrown" style={{ left: PAD.l + pw - 98, top: y(kr.hi) - 24 }} aria-hidden>
                <Crown />
              </span>
            )}
            {g.crown === "you" && live && (
              <span className="rg__chartcrown" style={{ left: PAD.l + 8, top: y(you.hi) - 24 }} aria-hidden>
                <Crown />
              </span>
            )}

            {banner && (
              <div key={banner.at} className={`rg__banner rg__banner--${banner.who}`} aria-hidden>
                {banner.who === "you" ? "Crown claimed!" : banner.who === "kestrel" ? "kestrel takes the crown" : "Crown back to full range"}
              </div>
            )}

            {phase === "idle" && (
              <div className="rg__overlay">
                <ul className="rg__how">
                  <li>
                    <b>Drag</b> the lime band, pull its edges to resize
                  </li>
                  <li>
                    Price inside = <b className="rg__fee">fees</b>
                  </li>
                  <li>
                    Big swings inside = <b className="rg__lvr">LVR</b>
                  </li>
                  <li>Narrower = more of both</li>
                </ul>
                <button type="button" className="rp-btn rp-btn--sticker" onClick={() => start()}>
                  Start round
                </button>
              </div>
            )}

            {phase === "done" && (
              <div className="rg__result" role="status">
                <div className="rg__burst rp-burst rp-burst--sm">
                  <span className="rp-burst__num">{pct(edge(g, "you"))}</span>
                  <span className="rp-burst__unit">vs full range</span>
                </div>
                <div className="rg__verdict">
                  <span className="rg__holder">
                    <Crown /> {g.crown === "you" ? "You hold the crown" : `${NAMES[g.crown]} holds the crown`}
                  </span>
                  <small className="rg__why">Best over the last 4s, by {(MARGIN * UNIT).toFixed(2)}%</small>
                  <p>{lesson(g)}</p>
                  <div className="rg__actions">
                    <button type="button" className="rp-btn rp-btn--sticker rp-btn--sm" onClick={() => start()}>
                      Play again
                    </button>
                    <a className="rp-btn rp-btn--outline rp-btn--sm" href="#demo">
                      Do this on-chain →
                    </a>
                  </div>
                </div>
              </div>
            )}
          </div>

          <div className="rg__board">
            <ol className="rg__rows">
              {rows.map((who) => (
                <li key={who} className={`rg__row rg__row--${who} ${g.crown === who ? "is-crown" : ""}`}>
                  <span className="rg__swatch" aria-hidden />
                  <span className="rg__name">
                    {NAMES[who]}
                    {g.crown === who && <Crown />}
                  </span>
                  <span className="rg__edge">{who === "full" ? pct(g.cum.full[g.i] * UNIT) : pct(edge(g, who))}</span>
                  <span className="rg__sub">{who === "full" ? "benchmark, earned" : `vs full · last 4s ${pct(ws(who) - ws("full"))}`}</span>
                </li>
              ))}
            </ol>
            <dl className="rg__ledger">
              <div>
                <dt>Your fees</dt>
                <dd className="rg__fee">{pct(g.fees * UNIT)}</dd>
              </div>
              <div>
                <dt>Your LVR</dt>
                <dd className="rg__lvr">{pct(-g.lvr * UNIT)}</dd>
              </div>
              <div>
                <dt>Moves</dt>
                <dd>{pct(-g.cost * UNIT)}</dd>
              </div>
            </dl>
            <p className="rg__rule">
              <Crown /> Crown moves when a challenger beats the holder by {(MARGIN * UNIT).toFixed(2)}% over the last 4s. Each move costs{" "}
              {(MOVE_COST * UNIT).toFixed(2)}%.
            </p>
          </div>
        </div>
      </div>
      <p className="rg__sr" aria-live="polite">
        {phase === "done" ? `Round over. ${NAMES[g.crown]} holds the crown.` : g.change ? `${NAMES[g.change.who]} holds the crown.` : ""}
      </p>
    </section>
  );
}
