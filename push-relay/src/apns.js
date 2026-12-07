import { b64url } from "./seal.js";

export const topic = "com.umputun.agterm.iphone";
const team = "H7K73622CK";
const host = "https://api.push.apple.com";
// apple refuses a provider token younger than 20 minutes being replaced and one older than 60 minutes being used.
const tokenLife = 50 * 60 * 1000;
const terminalReasons = new Set(["BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered"]);

const enc = new TextEncoder();

export function pemBody(pem) {
	const body = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\s+/g, "");
	return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
}

// Provider signs APNs requests with one cached ES256 token per isolate.
export class Provider {
	// the default wraps fetch because workerd refuses it called with the Provider as `this`
	constructor({ keyPem, keyId, fetcher = (...args) => fetch(...args), clock = Date.now }) {
		this.keyPem = keyPem;
		this.keyId = keyId;
		this.fetcher = fetcher;
		this.clock = clock;
		this.cached = null;
	}

	async token() {
		return this.entry().jwt;
	}

	// entry is the cached token, signed once however many sends miss the cache at the same time: Apple refuses a
	// connection whose provider token changes too often.
	entry() {
		const now = this.clock();
		if (this.cached && now - this.cached.issued < tokenLife) return this.cached;
		const entry = { jwt: this.sign(now), issued: now };
		this.cached = entry;
		entry.jwt.catch(() => this.drop(entry));
		return entry;
	}

	drop(entry) {
		if (this.cached === entry) this.cached = null;
	}

	async sign(now) {
		this.key ??= crypto.subtle.importKey("pkcs8", pemBody(this.keyPem), { name: "ECDSA", namedCurve: "P-256" },
			false, ["sign"]);
		const part = (obj) => b64url(enc.encode(JSON.stringify(obj)));
		const input = `${part({ alg: "ES256", kid: this.keyId })}.${part({ iss: team, iat: Math.floor(now / 1000) })}`;
		const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await this.key, enc.encode(input));
		return `${input}.${b64url(sig)}`;
	}

	// send delivers one alert; `terminal` means the device token will never work again and its registration should go.
	async send({ deviceToken, payload, collapseId, expiration }) {
		const entry = this.entry();
		const res = await this.fetcher(`${host}/3/device/${deviceToken}`, {
			method: "POST",
			headers: {
				authorization: `bearer ${await entry.jwt}`,
				"apns-topic": topic,
				"apns-push-type": "alert",
				"apns-priority": "10",
				"apns-collapse-id": collapseId,
				"apns-expiration": String(expiration),
			},
			body: JSON.stringify(payload),
		});
		if (res.status === 200) return { status: 200, terminal: false };
		let reason = "";
		try {
			reason = (await res.json()).reason ?? "";
		} catch {
			// a body that is not JSON leaves the reason empty
		}
		if (reason === "ExpiredProviderToken") this.drop(entry);
		return { status: res.status, reason, terminal: res.status === 410 || terminalReasons.has(reason) };
	}
}
