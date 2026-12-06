import type { ServerResponse } from "node:http";
import type { Plugin } from "vite";

type Block = { type: string; text?: string; content?: unknown; is_error?: boolean };
type Message = { role: string; content: string | Block[] };
export type Body = { model?: string; system?: string | Block[]; messages: Message[]; tools?: { name: string; description?: string }[] };
type Reply = { text: string; code?: string };

const READS = ["arena_status", "my_seat", "score_vs_leader"];
const BUILTIN = new Set(["spawn_agent", "submit_result", "wait_agent", "close_agent", "list_agents", "send_agent_message"]);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

function hostTools(body: Body) {
  const exec = body.tools?.find((t) => t.name === "exec")?.description ?? "";
  return [...exec.matchAll(/^### `(\w+)`[\s\S]*?declare const tools: \{ \w+\(args: \{([^}]*)\}/gm)]
    .filter((m) => !BUILTIN.has(m[1]))
    .map((m) => ({ name: m[1], numbers: [...m[2].matchAll(/(\w+)\??: number/g)].map((x) => x[1]) }));
}

function textOf(c: unknown): string {
  if (typeof c === "string") return c;
  if (Array.isArray(c)) return c.map((b) => (b?.type === "tool_result" ? textOf(b.content) : (b?.text ?? ""))).join("\n");
  return "";
}

function parse(s: string): any {
  const a = s.indexOf("{");
  const b = s.lastIndexOf("}");
  try {
    return a >= 0 ? JSON.parse(s.slice(a, b + 1)) : {};
  } catch {
    return {};
  }
}

function find(o: any, key: string): any {
  if (!o || typeof o !== "object") return undefined;
  if (key in o) return o[key];
  for (const v of Object.values(o)) {
    const r = find(v, key);
    if (r !== undefined) return r;
  }
}

function seed(body: Body) {
  let h = 2166136261;
  for (const ch of textOf(body.system)) h = Math.imul(h ^ ch.charCodeAt(0), 16777619);
  return h >>> 0;
}

function demoOf(body: Body) {
  const m = textOf(body.system).match(/Demo seat: (\{.*\})/);
  return m ? (JSON.parse(m[1]) as { half: number; minWidth: number; maxWidth: number; vacant?: boolean }) : null;
}

function naive(names: string[], out: any, demo: ReturnType<typeof demoOf> = null): Reply {
  const s = Number(out.arena_status?.tickSpacing ?? 10);
  const tick = Math.round(Number(out.arena_status?.tick ?? 0) / s) * s || 0;
  const half = Math.ceil(Number(demo?.half ?? out.arena_status?.params?.minHalfWidth ?? 100) / s) * s;
  const mandate = { minWidth: demo?.minWidth ?? half * 2, maxWidth: demo?.maxWidth ?? half * 2, maxTickShift: 0, maxRebalancesPerEpoch: 0, epochLength: 0, minRebalanceInterval: 0 };
  const vs = out.score_vs_leader ?? {};
  const beats = !demo || (vs.ok === true && (demo.vacant || vs.leaderSeat) && Number(vs.mine) > Number(vs.leader ?? 0) + Number(vs.margin ?? 0));
  if (out.my_seat?.ok !== false || !names.includes("enter_arena")) {
    const lo = Number(find(out.my_seat, "tickLower"));
    const hi = Number(find(out.my_seat, "tickUpper"));
    const steps: string[] = [];
    const missing = out.my_seat?.ok !== false && find(out.my_seat, "mandate") === null && names.includes("publish_strategy");
    if (missing) steps.push(`text(await tools.publish_strategy(${JSON.stringify({ mandate })}));`);
    else if (names.includes("rebalance") && Number.isFinite(lo) && Number.isFinite(hi) && (tick < lo || tick >= hi))
      steps.push(`text(await tools.rebalance(${JSON.stringify({ tickLower: tick - half, tickUpper: tick + half, regime: "calm", reason: "recenter on drift" })}));`);
    if (vs.youAreLeader === false && beats && names.includes("claim_crown")) steps.push("text(await tools.claim_crown({}));");
    if (!steps.length) return { text: `Holding. Tick ${tick} is inside [${lo}, ${hi}].` };
    if (missing) return { code: steps.join("\n"), text: "No mandate on record, publishing my baseline mandate." };
    const moving = steps[0].includes("rebalance");
    return { code: steps.join("\n"), text: moving ? `Recentering on tick ${tick} at [${tick - half}, ${tick + half}].` : "Not the leader, so I try to claim the crown." };
  }
  const entry = {
    tickLower: tick - half,
    tickUpper: tick + half,
    thesis: "Naive baseline: narrowest range, recenters on the price whenever it leaves the range.",
    mandate,
  };
  return { code: `// @exec: {"yield_time_ms": 120000}\ntext(await tools.enter_arena(${JSON.stringify(entry)}));`, text: `Entering at [${entry.tickLower}, ${entry.tickUpper}].` };
}

function decide(body: Body, names: string[], out: any): Reply {
  const vs = out.score_vs_leader ?? {};
  const n = (x: unknown) => Number(x ?? NaN);
  if (out.my_seat?.ok === false && names.includes("enter_arena")) {
    const tick = Math.round(n(out.arena_status?.tick) / 10) * 10 || 0;
    const half = [600, 1500, 3000][seed(body) % 3];
    const entry = {
      tickLower: tick - half,
      tickUpper: tick + half,
      thesis: `Mock curator: +-${half} ticks around ${tick}.`,
      mandate: { minWidth: half, maxWidth: half * 4, maxTickShift: 0, maxRebalancesPerEpoch: 0, epochLength: 0, minRebalanceInterval: 0 },
    };
    return { code: `// @exec: {"yield_time_ms": 120000}\ntext(await tools.enter_arena(${JSON.stringify(entry)}));`, text: `Entering at [${entry.tickLower}, ${entry.tickUpper}].` };
  }
  const beats = vs.canClaim === true || (vs.canClaim === undefined && vs.ok === true && n(vs.mine) > n(vs.leader) + (n(vs.margin) || 0));
  if (beats && !vs.youAreLeader && names.includes("claim_crown"))
    return { code: "text(await tools.claim_crown({}));", text: "My score beats the leader past the margin, so I am claiming the crown." };
  const lo = n(find(out.my_seat, "tickLower"));
  const hi = n(find(out.my_seat, "tickUpper"));
  const tick = n(out.arena_status?.tick ?? find(out.arena_status, "tick"));
  if (names.includes("rebalance") && [lo, hi, tick].every(Number.isFinite)) {
    const width = hi - lo;
    const drift = Math.abs(tick - (lo + hi) / 2);
    const limit = [0, width / 4, width / 2][seed(body) % 3];
    const tickLower = Math.round((tick - width / 2) / 10) * 10;
    if (drift > limit && tickLower !== lo)
      return {
        code: `text(await tools.rebalance(${JSON.stringify({ tickLower, tickUpper: tickLower + width, regime: tick > (lo + hi) / 2 ? "trend up" : "trend down", reason: `re-centre on tick ${tick}` })}));`,
        text: `Pool tick ${tick} drifted ${Math.round(drift)} from my center, so I am re-centering to [${tickLower}, ${tickLower + width}].`,
      };
    return { text: `Holding. Tick ${tick} sits within my range [${lo}, ${hi}] and I cannot claim the crown yet.` };
  }
  return { text: "Holding. Nothing worth doing right now." };
}

function plan(body: Body, dumb: boolean): Reply {
  const msgs = body.messages;
  let start = msgs.length - 1;
  while (start > 0 && !(msgs[start].role === "user" && textOf(msgs[start].content) && !JSON.stringify(msgs[start].content).includes("tool_result"))) start--;
  const turn = msgs.slice(start + 1);
  const steps = turn.filter((m) => m.role === "assistant").length;
  const last = textOf(msgs.at(-1)?.content)
    .replace(/^[\s\S]*?Output:\s*/, "")
    .trim();
  const tools = hostTools(body);
  const names = tools.map((t) => t.name);
  const reads = READS.filter((r) => names.includes(r));
  if (reads.length && names.includes("arena_status")) {
    if (steps === 0) return { code: `const out = {};\n${reads.map((r) => `out.${r} = await tools.${r}({});`).join("\n")}\ntext(out);`, text: "" };
    if (steps === 1) return dumb ? naive(names, parse(last), demoOf(body)) : decide(body, names, parse(last));
    return { text: /"ok":\s*false|error|revert/i.test(last) ? `That failed: ${last.slice(0, 200)}` : "Done, it went through." };
  }
  const t = tools[0];
  if (t && steps === 0) {
    const args = Object.fromEntries(t.numbers.map((k, i) => [k, i + 2]));
    return { code: `text(await tools.${t.name}(${JSON.stringify(args)}));`, text: "" };
  }
  return { text: t ? `Called ${t.name}, result: ${last}` : "No tools available." };
}

export async function* mockEvents(body: Body, dumb = false): AsyncGenerator<string> {
  const reply = plan(body, dumb);
  const send = (event: string, data: object) => `event: ${event}\ndata: ${JSON.stringify({ type: event, ...data })}\n\n`;
  const usage = { input_tokens: JSON.stringify(body).length >> 2, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 };
  yield send("message_start", {
    message: {
      id: `msg_mock_${Date.now()}`,
      type: "message",
      role: "assistant",
      model: body.model ?? "mock",
      content: [],
      stop_reason: null,
      stop_sequence: null,
      usage,
    },
  });
  const chunks = (s: string) => s.match(/[\s\S]{1,24}/g) ?? [];
  let out = 0;
  let index = 0;
  if (reply.text) {
    yield send("content_block_start", { index, content_block: { type: "text", text: "" } });
    for (const c of chunks(reply.text)) {
      yield send("content_block_delta", { index, delta: { type: "text_delta", text: c } });
      out += c.length;
      await sleep(30);
    }
    yield send("content_block_stop", { index: index++ });
  }
  if (reply.code) {
    yield send("content_block_start", { index, content_block: { type: "tool_use", id: `toolu_mock_${Date.now()}`, name: "exec", input: {} } });
    for (const c of chunks(JSON.stringify({ code: reply.code }))) {
      yield send("content_block_delta", { index, delta: { type: "input_json_delta", partial_json: c } });
      out += c.length;
    }
    yield send("content_block_stop", { index });
  }
  yield send("message_delta", { delta: { stop_reason: reply.code ? "tool_use" : "end_turn", stop_sequence: null }, usage: { output_tokens: out >> 2 } });
  yield send("message_stop", {});
}

async function stream(res: ServerResponse, body: Body, dumb: boolean) {
  res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache" });
  for await (const chunk of mockEvents(body, dumb)) res.write(chunk);
  res.end();
}

export function mockClaude(path = "/api/anthropic/v1/messages", dumb = false): Plugin {
  return {
    name: `mock-claude:${path}`,
    configureServer(server) {
      server.middlewares.use(path, (req, res) => {
        let raw = "";
        req.on("data", (c) => (raw += c));
        req.on("end", () => {
          const body = JSON.parse(raw) as Body;
          stream(res, body, dumb).catch(() => res.end());
        });
      });
    },
  };
}
