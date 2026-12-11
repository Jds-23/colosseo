import sqlite3InitModule from "@sqlite.org/sqlite-wasm";
import { AgentRuntime, Contracts } from "nanocode-ts";
import wasm from "nanocode-ts/nanocode_wasm.wasm?url";
import { track } from "../lib/posthog";

export type AgentEvent = { type: string; payload: Record<string, any> };
export type ToolDef = Contracts.HostTool;

const CLAUDE_ERRORS: [string, boolean, string][] = [
  ["credit_error", true, "Shared Claude credit is used up. Add your own Anthropic key above to keep playing."],
  ["authentication_error", true, "Your Anthropic key was rejected. Fix or clear it above."],
  ["rate_limit_error", false, "Shared Claude limit reached (30 calls a minute). Agents are retrying; add your own Anthropic key to skip the limit."],
];

export function claudeError(text: string) {
  const hit = CLAUDE_ERRORS.find(([type]) => text.includes(type));
  return hit ? { fatal: hit[1], message: hit[2] } : null;
}

type Trace = { sessionId: string; traceId: string | null };

const MAX_INPUT_BYTES = 800_000;
const cut = (s: string, n = 500) => (s.length > n ? `${s.slice(0, n)}…` : s);
const safe = (f: () => void) => {
  try {
    f();
  } catch {}
};

function aiInput(body: any) {
  const sys = typeof body?.system === "string" ? body.system : Array.isArray(body?.system) ? body.system.map((b: any) => b?.text ?? "").join("\n") : "";
  const messages = Array.isArray(body?.messages) ? body.messages : [];
  const all = [...(sys ? [{ role: "system", content: sys }] : []), ...messages];
  return JSON.stringify(all).length > MAX_INPUT_BYTES ? all.slice(-4) : all;
}

function captureGeneration(t: Trace, body: any, r: Record<string, unknown>) {
  safe(() =>
    track("$ai_generation", {
      $ai_trace_id: t.traceId ?? crypto.randomUUID(),
      $ai_session_id: t.sessionId,
      $ai_span_name: "claude_agent_turn_step",
      $ai_provider: "anthropic",
      $ai_model: body?.model,
      $ai_input: aiInput(body),
      $ai_stream: true,
      $ai_tools: Array.isArray(body?.tools) ? body.tools.map((x: any) => ({ type: "function", function: { name: x?.name } })) : undefined,
      $ai_max_tokens: body?.max_tokens,
      $ai_temperature: body?.temperature,
      ...r,
    }),
  );
}

async function observe(t: Trace, body: any, res: Response, started: number) {
  const base = { $ai_http_status: res.status, $ai_request_url: res.url || undefined };
  if (!res.ok) {
    const text = await res.text().catch(() => "");
    captureGeneration(t, body, { ...base, $ai_latency: (performance.now() - started) / 1000, $ai_is_error: true, $ai_error: cut(text) });
    return;
  }
  let inTok = 0, outTok = 0, cacheRead = 0, cacheWrite = 0, stop: string | undefined, model: string | undefined, ttft: number | undefined;
  const blocks = new Map<number, { type: string; name?: string; text: string }>();
  const apply = (ev: any) => {
    if (ev.type === "message_start") {
      const u = ev.message?.usage ?? {};
      inTok = u.input_tokens ?? inTok;
      cacheRead = u.cache_read_input_tokens ?? 0;
      cacheWrite = u.cache_creation_input_tokens ?? 0;
      model = ev.message?.model;
    } else if (ev.type === "content_block_start") {
      const b = ev.content_block ?? {};
      blocks.set(ev.index, { type: b.type, name: b.name, text: b.text ?? "" });
    } else if (ev.type === "content_block_delta") {
      ttft ??= (performance.now() - started) / 1000;
      const b = blocks.get(ev.index);
      if (b) b.text += ev.delta?.text ?? ev.delta?.partial_json ?? "";
    } else if (ev.type === "message_delta") {
      stop = ev.delta?.stop_reason ?? stop;
      outTok = ev.usage?.output_tokens ?? outTok;
      inTok = ev.usage?.input_tokens ?? inTok;
    }
  };
  if ((res.headers.get("content-type") ?? "").includes("text/event-stream") && res.body) {
    const reader = res.body.getReader();
    const dec = new TextDecoder();
    let buf = "";
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      buf += dec.decode(value, { stream: true });
      const parts = buf.split("\n\n");
      buf = parts.pop() ?? "";
      for (const p of parts) {
        const line = p.split("\n").find((l) => l.startsWith("data:"));
        if (line) safe(() => apply(JSON.parse(line.slice(5))));
      }
    }
  } else {
    const json = await res.json().catch(() => null);
    if (json) {
      apply({ type: "message_start", message: json });
      (json.content ?? []).forEach((b: any, i: number) => blocks.set(i, { type: b.type, name: b.name, text: b.type === "tool_use" ? JSON.stringify(b.input ?? {}) : (b.text ?? "") }));
      stop = json.stop_reason;
      outTok = json.usage?.output_tokens ?? 0;
    }
  }
  const content = [...blocks.values()].map((b) => {
    if (b.type !== "tool_use") return { type: "text", text: b.text };
    let args: unknown = b.text;
    try {
      args = JSON.parse(b.text || "{}");
    } catch {}
    return { type: "function", function: { name: b.name, arguments: args } };
  });
  captureGeneration(t, body, {
    ...base,
    ...(model ? { $ai_model: model } : {}),
    $ai_input_tokens: inTok,
    $ai_output_tokens: outTok,
    $ai_cache_read_input_tokens: cacheRead,
    $ai_cache_creation_input_tokens: cacheWrite,
    $ai_output_choices: [{ role: "assistant", content }],
    $ai_stop_reason: stop,
    $ai_latency: (performance.now() - started) / 1000,
    $ai_time_to_first_token: ttft,
    $ai_is_error: false,
  });
}

function captureToolSpan(t: Trace, name: string, input: unknown, started: number, out: { result?: unknown; error?: unknown }) {
  safe(() => {
    const failed = out.error !== undefined;
    track("$ai_span", {
      $ai_trace_id: t.traceId ?? crypto.randomUUID(),
      $ai_session_id: t.sessionId,
      $ai_span_name: name,
      $ai_input_state: input,
      $ai_output_state: failed ? undefined : JSON.parse(JSON.stringify(out.result ?? null)),
      $ai_latency: (performance.now() - started) / 1000,
      $ai_is_error: failed,
      $ai_error: failed ? cut(String((out.error as any)?.message ?? out.error)) : undefined,
    });
  });
}

type Logged = { source?: string; event?: { type?: string; payload?: Record<string, any> } };

let loaded: Promise<[WebAssembly.Module, Awaited<ReturnType<typeof sqlite3InitModule>>]> | null = null;
const load = () => (loaded ??= Promise.all([WebAssembly.compileStreaming(fetch(wasm)), sqlite3InitModule()]));

export async function createAgent(o: {
  model?: string;
  endpoint?: string;
  instructions: string;
  tools: ToolDef[];
  callTool: (name: string, input: any, signal: AbortSignal) => Promise<unknown>;
  onEvent?: (e: AgentEvent) => void;
}) {
  const [module, sqlite3] = await load();
  const db = new sqlite3.oo1.DB(":memory:", "c");
  const sql: Contracts.SqlHost = {
    transaction(_kind, _op, statements) {
      db.exec("BEGIN IMMEDIATE");
      try {
        const rows = statements.map(
          ([query, ...bind]) => db.exec({ sql: query, bind: bind as never, returnValue: "resultRows", rowMode: "array" }) as Contracts.SqlValue[][],
        );
        db.exec("COMMIT");
        return rows;
      } catch (e) {
        db.exec("ROLLBACK");
        throw e;
      }
    },
  };

  const texts = new Map<string, string[]>();
  const runtime = await AgentRuntime.instantiate(module, sql, {
    published: (events) => {
      for (const entry of events) {
        const logged = entry.event as Logged;
        if (logged.source !== "agent" || !logged.event?.type) continue;
        const e = { type: logged.event.type, payload: logged.event.payload ?? {} };
        if (e.type === "assistant.message" && entry.request_id) texts.get(entry.request_id)?.push(String(e.payload.text ?? ""));
        o.onEvent?.(e);
      }
    },
  });

  const scope = "agent";
  const sessionId = Contracts.sessionUuid();
  const trace: Trace = { sessionId, traceId: null };
  await runtime.open(
    {
      scope,
      provider: "claude",
      model: o.model ?? "claude-haiku-5-5",
      endpoint: `${location.origin}${o.endpoint ?? "/api/anthropic/v1/messages"}`,
      session_id: sessionId,
      subscription: false,
      instructions: o.instructions,
      tools: o.tools,
      workspace_tools: "none",
      web_search: false,
      event_coalesce_ms: 50,
    },
    {
      dispatch: async (request, signal) => {
        const key = localStorage.getItem("colosseo.anthropicKey");
        const headers: [string, string][] = key ? [...request.headers, ["x-user-key", key]] : request.headers;
        let body: any = null;
        safe(() => (body = JSON.parse(new TextDecoder().decode(request.body as Uint8Array))));
        const started = performance.now();
        const t: Trace = { ...trace };
        try {
          const res = await fetch(request.endpoint, { body: request.body as Uint8Array<ArrayBuffer>, headers, method: "POST", redirect: "error", signal });
          safe(() => void observe(t, body, res.clone(), started).catch(() => {}));
          return res;
        } catch (e) {
          captureGeneration(t, body, { $ai_latency: (performance.now() - started) / 1000, $ai_is_error: true, $ai_error: cut(String((e as any)?.message ?? e)) });
          throw e;
        }
      },
      tools: {
        call: async (name, input, signal) => {
          const started = performance.now();
          const t: Trace = { ...trace };
          try {
            const result = await o.callTool(name, input, signal);
            captureToolSpan(t, name, input, started, { result });
            return result;
          } catch (error) {
            captureToolSpan(t, name, input, started, { error });
            throw error;
          }
        },
      },
    },
  );

  async function run(prompt: string) {
    const request_id = crypto.randomUUID();
    trace.traceId = crypto.randomUUID();
    texts.set(request_id, []);
    try {
      await runtime.submit(scope, { metadata: {}, prompt, request_id });
      for (;;) {
        const next = (await runtime.pending(scope))[0];
        if (!next) break;
        const driven = await runtime.drive(next.report.request_id);
        if (driven.retry) throw new Error("agent runtime closed");
        if (driven.waiting) await new Promise((r) => setTimeout(r, 300));
      }
      const turn = await runtime.turn(scope, request_id);
      if (turn?.report.status !== "completed") throw new Error(`agent turn ${turn?.report.status ?? "missing"}: ${JSON.stringify(turn?.report.error ?? "")}`);
      return texts.get(request_id)!.join("\n");
    } finally {
      texts.delete(request_id);
    }
  }

  let queue: Promise<unknown> = Promise.resolve();
  return {
    ask(prompt: string): Promise<string> {
      const result = queue.then(() => run(prompt));
      queue = result.catch(() => {});
      return result;
    },
    dispose() {
      void runtime.dispose().finally(() => db.close());
    },
  };
}
