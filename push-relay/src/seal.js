// seal.js holds the relay's only secret-derived state: AES-GCM seals for registrations and app credentials, and HMAC
// challenges. Everything the relay hands out is opaque to callers and opened only here.

const enc = new TextEncoder();
const dec = new TextDecoder();

export function b64url(bytes) {
	let s = "";
	for (const b of new Uint8Array(bytes)) s += String.fromCharCode(b);
	return btoa(s).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

export function unb64url(text) {
	if (typeof text !== "string" || !/^[A-Za-z0-9_-]*$/.test(text)) throw new Error("bad base64url");
	const s = atob(text.replaceAll("-", "+").replaceAll("_", "/") + "=".repeat((4 - (text.length % 4)) % 4));
	return Uint8Array.from(s, (c) => c.charCodeAt(0));
}

// keys derives the sealing and challenge keys from the one SEAL_KEY secret, so rotating it voids both.
export async function keys(secret) {
	const raw = await crypto.subtle.importKey("raw", unb64url(secret), "HKDF", false, ["deriveKey"]);
	const derive = (info, alg, usages) =>
		crypto.subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0), info: enc.encode(info) }, raw, alg,
			false, usages);
	return {
		seal: await derive("agterm-push seal", { name: "AES-GCM", length: 256 }, ["encrypt", "decrypt"]),
		challenge: await derive("agterm-push challenge", { name: "HMAC", hash: "SHA-256", length: 256 }, ["sign", "verify"]),
	};
}

// seal encrypts `value` as JSON, bound to `kind` so a credential never opens as a registration or the other way round.
export async function seal(key, kind, value) {
	const iv = crypto.getRandomValues(new Uint8Array(12));
	const data = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(kind) }, key,
		enc.encode(JSON.stringify(value)));
	const out = new Uint8Array(12 + data.byteLength);
	out.set(iv);
	out.set(new Uint8Array(data), 12);
	return b64url(out);
}

// open returns the sealed value, or null for anything forged, of another kind or malformed. An `exp` (unix seconds) is
// honored whenever present; `expiring` makes it required, which registrations are and app credentials are not.
export async function open(key, kind, text, { now = Date.now(), expiring = true } = {}) {
	try {
		const bytes = unb64url(text);
		if (bytes.length < 13) return null;
		const data = await crypto.subtle.decrypt({ name: "AES-GCM", iv: bytes.slice(0, 12), additionalData: enc.encode(kind) },
			key, bytes.slice(12));
		const value = JSON.parse(dec.decode(data));
		if (value === null || typeof value !== "object") return null;
		if (value.exp === undefined) return expiring ? null : value;
		if (typeof value.exp !== "number" || value.exp * 1000 <= now) return null;
		return value;
	} catch {
		return null;
	}
}

const challengeLife = 300;

// challenge is `<unix seconds>.<16 random bytes>.<hmac>`; stateless, so it can be replayed inside its 5 minutes.
export async function challenge(key, now = Date.now()) {
	const body = `${Math.floor(now / 1000)}.${b64url(crypto.getRandomValues(new Uint8Array(16)))}`;
	const mac = await crypto.subtle.sign("HMAC", key, enc.encode(body));
	return `${body}.${b64url(mac)}`;
}

// validChallenge accepts a challenge this relay issued within the last 5 minutes.
export async function validChallenge(key, text, now = Date.now()) {
	if (typeof text !== "string" || text.length > 128) return false;
	const parts = text.split(".");
	if (parts.length !== 3 || !/^\d+$/.test(parts[0])) return false;
	const age = Math.floor(now / 1000) - Number(parts[0]);
	if (age < 0 || age > challengeLife) return false;
	try {
		return await crypto.subtle.verify("HMAC", key, unb64url(parts[2]), enc.encode(`${parts[0]}.${parts[1]}`));
	} catch {
		return false;
	}
}
