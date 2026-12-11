import { bindings, defineConfig } from "cf/config";
import * as entrypoint from "./src/index.ts" with { type: "cf-worker" };

export default defineConfig({
	worker: {
		name: "colosseo",
		compatibilityDate: "2026-11-27",
		entrypoint,
		assets: {
			notFoundHandling: "single-page-application",
			runWorkerFirst: ["/api/*", "/ingest/*"],
		},
		env: {
			LIMIT: bindings.rateLimit({ namespace: "1001", simple: { limit: 30, period: 60 } }),
			ANTHROPIC_API_KEY: bindings.secret(),
			ZERODEV_PROJECT_ID: bindings.secret(),
		},
	},
});
