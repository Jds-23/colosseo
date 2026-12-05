const ANTHROPIC = "https://api.anthropic.com/v1/messages";
const MAX_TOKENS = 8192;

async function messages(req: Request, env: Env) {
	let key = req.headers.get("x-user-key");
	if (!key) {
		key = env.ANTHROPIC_API_KEY;
		if (!key) return new Response("no key", { status: 503 });
		const { success } = await env.LIMIT.limit({ key: req.headers.get("cf-connecting-ip") ?? "unknown" });
		if (!success) return new Response("rate limited", { status: 429 });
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
	return fetch(ANTHROPIC, { method: "POST", headers, body: JSON.stringify(body) });
}

function zerodev(req: Request, env: Env, chain: string) {
	const url = `https://rpc.zerodev.app/api/v3/${env.ZERODEV_PROJECT_ID}/chain/${chain}`;
	return fetch(url, { method: req.method, headers: { "content-type": req.headers.get("content-type") ?? "application/json" }, body: req.body });
}

export default {
	async fetch(req, env) {
		const { pathname } = new URL(req.url);
		if (req.method === "POST" && pathname === "/api/anthropic/v1/messages") return messages(req, env);
		const chain = pathname.match(/^\/api\/zerodev\/(\d+)/)?.[1];
		if (chain) return zerodev(req, env, chain);
		return new Response("not found", { status: 404 });
	},
} satisfies ExportedHandler<Env>;
