import sqlite3InitModule from "@sqlite.org/sqlite-wasm";
import { AgentRuntime, Contracts } from "nanocode-ts";
import wasm from "nanocode-ts/nanocode_wasm.wasm?url";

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
  await runtime.open(
    {
      scope,
      provider: "claude",
      model: o.model ?? "claude-haiku-5-5",
      endpoint: `${location.origin}${o.endpoint ?? "/api/anthropic/v1/messages"}`,
      session_id: Contracts.sessionUuid(),
      subscription: false,
      instructions: o.instructions,
      tools: o.tools,
      workspace_tools: "none",
      web_search: false,
      event_coalesce_ms: 50,
    },
    {
      dispatch: (request, signal) => {
        const key = localStorage.getItem("colosseo.anthropicKey");
        const headers: [string, string][] = key ? [...request.headers, ["x-user-key", key]] : request.headers;
        return fetch(request.endpoint, { body: request.body as Uint8Array<ArrayBuffer>, headers, method: "POST", redirect: "error", signal });
      },
      tools: { call: (name, input, signal) => o.callTool(name, input, signal) },
    },
  );

  async function run(prompt: string) {
    const request_id = crypto.randomUUID();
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
