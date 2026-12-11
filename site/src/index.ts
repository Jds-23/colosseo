import { mockEvents, type Body } from "../../app/mock-claude";

const ANTHROPIC = "https://api.anthropic.com/v1/messages";
const MAX_TOKENS = 8192;

async function mock(req: Request, dumb: boolean) {
	const body = (await req.json()) as Body;
	const enc = new TextEncoder();
	const it = mockEvents(body, dumb);
	const stream = new ReadableStream({
		async pull(c) {
			const { value, done } = await it.next();
			if (done) c.close();
			else c.enqueue(enc.encode(value));
		},
	});
	return new Response(stream, { headers: { "content-type": "text/event-stream", "cache-control": "no-cache" } });
}

const fail = (status: number, type: string, message: string) => Response.json({ type: "error", error: { type, message } }, { status });

async function messages(req: Request, env: Env) {
	const own = req.headers.get("x-user-key");
	let key = own;
	if (!key) {
		key = env.ANTHROPIC_API_KEY;
		if (!key) return mock(req, false);
		const { success } = await env.LIMIT.limit({ key: req.headers.get("cf-connecting-ip") ?? "unknown" });
		if (!success) return fail(429, "rate_limit_error", "Shared Claude limit reached (30 calls a minute). Wait a minute or add your own Anthropic key.");
	}
	let body: { model?: unknown; max_tokens?: number };
	try {
		body = await req.json();
	} catch {
		return new Response("bad json", { status: 400 });
	}
	if (typeof body.model !== "string" || !/^claude-haiku-/.test(body.model)) return new Response("model not allowed", { status: 400 });
	body.max_tokens = Math.min(body.max_tokens ?? MAX_TOKENS, MAX_TOKENS);
	const headers = new Headers({
		"content-type": "application/json",
		"x-api-key": key,
		"anthropic-version": req.headers.get("anthropic-version") ?? "2023-06-01",
	});
	const beta = req.headers.get("anthropic-beta");
	if (beta) headers.set("anthropic-beta", beta);
	const res = await fetch(ANTHROPIC, { method: "POST", headers, body: JSON.stringify(body) });
	if (res.status === 401 && own) return fail(401, "authentication_error", "Your Anthropic key was rejected.");
	if (!own && (res.status === 401 || res.status === 403 || res.status === 400)) {
		const text = await res.text();
		if (res.status !== 400 || text.includes("credit balance")) {
			console.error("anthropic", res.status, text);
			return fail(402, "credit_error", "Shared Claude credit is used up. Add your own Anthropic key to keep playing.");
		}
		return new Response(text, { status: 400, headers: { "content-type": "application/json" } });
	}
	const out = new Headers(res.headers);
	for (const h of [...out.keys()]) if (h.startsWith("anthropic-") || h === "request-id") out.delete(h);
	return new Response(res.body, { status: res.status, headers: out });
}

function zerodev(req: Request, env: Env, chain: string) {
	const url = `https://rpc.zerodev.app/api/v3/${env.ZERODEV_PROJECT_ID}/chain/${chain}`;
	return fetch(url, { method: req.method, headers: { "content-type": req.headers.get("content-type") ?? "application/json", origin: new URL(req.url).origin }, body: req.body });
}

function ingest(req: Request) {
	const url = new URL(req.url);
	const host = url.pathname.startsWith("/ingest/static/") ? "us-assets.i.posthog.com" : "us.i.posthog.com";
	const target = `https://${host}${url.pathname.replace(/^\/ingest/, "")}${url.search}`;
	const headers = new Headers(req.headers);
	headers.delete("cookie");
	headers.set("host", host);
	return fetch(target, { method: req.method, headers, body: req.body });
}

export default {
	async fetch(req, env) {
		const { pathname } = new URL(req.url);
		if (req.method === "POST" && pathname === "/api/anthropic/v1/messages") return messages(req, env);
		if (req.method === "POST" && pathname === "/api/bot/v1/messages") return mock(req, true);
		if (pathname.startsWith("/ingest/")) return ingest(req);
		const chain = pathname.match(/^\/api\/zerodev\/(\d+)/)?.[1];
		if (chain) return zerodev(req, env, chain);
		return new Response("not found", { status: 404 });
	},
} satisfies ExportedHandler<Env>;
