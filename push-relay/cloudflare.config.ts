import { bindings, defineConfig } from "cf/config";
import * as entrypoint from "./src/index.js" with { type: "cf-worker" };

export default defineConfig({
	worker: {
		name: "agterm-push",
		compatibilityDate: "2026-11-27",
		entrypoint,
		domains: ["push.agterm.com"],
		workersDev: false,
		previewUrls: false,
		env: {
			APNS_KEY: bindings.secret(),
			APNS_KEY_ID: bindings.secret(),
			SEAL_KEY: bindings.secret(),
			PUSH_LIMIT: bindings.rateLimit({ namespace: "7101", simple: { limit: 30, period: 60 } }),
		},
	},
});
