import { Provider } from "./apns.js";
import { AttestError, loadRoot, verifyAssertion, verifyAttestation } from "./attest.js";
import { appleRoot } from "./root.js";
import { b64url, challenge, keys, open, seal, unb64url, validChallenge } from "./seal.js";

const appId = "H7K73622CK.com.umputun.agterm.iphone";
// categories are the iOS 27 launch categories the relay enrolls: TestFlight (2), App Store (4) and ad-hoc (5), which the
// team installs directly; a debuggable development build (3) is refused.
export const categories = [2, 4, 5];
const maxBody = 16 * 1024;
const grantLife = 30 * 24 * 3600;
const uuid = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;
const deviceToken = /^[0-9a-f]{64,200}$/;
const questionId = /^[A-Za-z0-9_-]{1,64}$/;
const control = /[\u0000-\u001f\u007f-\u009f]/;

class Refusal extends Error {
	constructor(status, reason) {
		super(reason);
		this.status = status;
	}
}

const refuse = (reason, status = 400) => {
	throw new Refusal(status, reason);
};

const reply = (status, body) => Response.json(body, { status });

// read takes the body's bytes up to maxBody and stops reading past it, so a body without Content-Length is never
// buffered whole.
async function read(request) {
	if (Number(request.headers.get("content-length") ?? 0) > maxBody) refuse("too large", 413);
	if (!request.body) return new Uint8Array(0);
	const reader = request.body.getReader();
	const chunks = [];
	let size = 0;
	for (;;) {
		const { done, value } = await reader.read();
		if (done) break;
		size += value.byteLength;
		if (size > maxBody) {
			await reader.cancel();
			refuse("too large", 413);
		}
		chunks.push(value);
	}
	const out = new Uint8Array(size);
	let pos = 0;
	for (const chunk of chunks) {
		out.set(chunk, pos);
		pos += chunk.byteLength;
	}
	return out;
}

async function body(request) {
	const bytes = await read(request);
	try {
		const value = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
		if (value === null || typeof value !== "object" || Array.isArray(value)) refuse("not an object");
		return value;
	} catch (e) {
		if (e instanceof Refusal) throw e;
		refuse("not json");
	}
}

function bytes(text, name) {
	try {
		return unb64url(String(text).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, ""));
	} catch {
		refuse(`bad ${name}`);
	}
}

function name(value, field) {
	if (typeof value !== "string" || value.length === 0 || value.length > 64 || control.test(value)) refuse(`bad ${field}`);
	return value;
}

function id(value, field) {
	if (typeof value !== "string" || !uuid.test(value)) refuse(`bad ${field}`);
	return value.toLowerCase();
}

// Relay answers the phone's enrollment and the hosts' push requests; deps are injected so tests run without secrets.
export class Relay {
	constructor({ keys, provider, policy, limiter, now = Date.now }) {
		Object.assign(this, { keys, provider, policy, limiter, now });
	}

	async handle(request) {
		const { pathname } = new URL(request.url);
		const route = `${request.method} ${pathname}`;
		try {
			if (route === "GET /challenge") return reply(200, { challenge: await challenge(this.keys.challenge, this.now()) });
			if (route === "POST /attest") return reply(200, await this.attest(await body(request)));
			if (route === "POST /register") return reply(200, await this.register(await body(request)));
			if (route === "POST /push") return await this.push(await body(request));
			return reply(404, { error: "not found" });
		} catch (e) {
			if (e instanceof Refusal) return reply(e.status, { error: e.message });
			if (e instanceof AttestError) {
				console.log(`${route} refused: ${e.message}`);
				return reply(403, { error: "attestation refused" });
			}
			console.log(`${route} failed: ${e?.name}`);
			return reply(500, { error: "internal" });
		}
	}

	async attest(req) {
		if (typeof req.challenge !== "string" || !(await validChallenge(this.keys.challenge, req.challenge, this.now()))) {
			refuse("bad challenge", 403);
		}
		const keyId = bytes(req.keyId, "keyId");
		const clientDataHash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(req.challenge)));
		const { publicKey } = await verifyAttestation({
			attestation: bytes(req.attestation, "attestation"), keyId, clientDataHash, policy: this.policy, now: this.now(),
		});
		return { credential: await seal(this.keys.seal, "credential", { key: b64url(publicKey) }) };
	}

	// register mints a push grant from an assertion over the exact clientData text; its expiry runs from the challenge's
	// issue time, so a replay inside the challenge window grants nothing longer.
	async register(req) {
		const cred = await open(this.keys.seal, "credential", req.credential, { now: this.now(), expiring: false });
		if (!cred) refuse("bad credential", 403);
		if (typeof req.clientData !== "string") refuse("bad clientData");
		const clientData = new TextEncoder().encode(req.clientData);
		await verifyAssertion({
			assertion: bytes(req.assertion, "assertion"), clientData, publicKey: unb64url(cred.key), policy: this.policy,
		});
		let data;
		try {
			data = JSON.parse(req.clientData);
		} catch {
			refuse("bad clientData");
		}
		if (data?.v !== 1 || data.op !== "register") refuse("bad clientData");
		if (!(await validChallenge(this.keys.challenge, data.challenge, this.now()))) refuse("bad challenge", 403);
		if (typeof data.token !== "string" || !deviceToken.test(data.token)) refuse("bad token");
		const host = id(data.host, "host");
		const exp = Number(data.challenge.split(".")[0]) + grantLife;
		return { registration: await seal(this.keys.seal, "registration", { token: data.token, host, exp }), expires: exp };
	}

	async push(req) {
		const grant = await open(this.keys.seal, "registration", req.registration, { now: this.now() });
		if (!grant) refuse("bad registration", 403);
		const hostName = name(req.hostName, "hostName");
		const sessionName = name(req.sessionName, "sessionName");
		const ids = { window: id(req.window, "window"), session: id(req.session, "session"), pane: id(req.pane, "pane") };
		if (req.question !== undefined && (typeof req.question !== "string" || !questionId.test(req.question))) refuse("bad question");
		if (!Number.isInteger(req.expiresIn) || req.expiresIn < 1 || req.expiresIn > 3600) refuse("bad expiresIn");
		if (this.limiter && !(await this.limiter.limit({ key: grant.token })).success) return reply(429, { error: "rate limited" });
		const payload = {
			aps: { alert: { body: `${hostName}: ${sessionName} needs you` }, sound: "default", "thread-id": ids.session },
			host: grant.host,
			...ids,
			...(req.question === undefined ? {} : { question: req.question }),
		};
		const sent = await this.provider.send({
			deviceToken: grant.token, payload, collapseId: ids.session, expiration: Math.floor(this.now() / 1000) + req.expiresIn,
		});
		console.log(`push ${sent.status}${sent.reason ? ` ${sent.reason}` : ""}`);
		if (sent.status === 200) return reply(200, { sent: true });
		if (sent.terminal) return reply(410, { error: "unregistered" });
		return reply(502, { error: "apns refused", status: sent.status });
	}
}

// one Relay per isolate, so concurrent first requests share its provider and the provider's cached token
let relay;

export default {
	async fetch(request, env) {
		relay ??= keys(env.SEAL_KEY).then((k) => new Relay({
			keys: k,
			provider: new Provider({ keyPem: env.APNS_KEY, keyId: env.APNS_KEY_ID }),
			policy: { appId, environment: "production", categories, root: loadRoot(appleRoot) },
			limiter: env.PUSH_LIMIT,
		}));
		return (await relay).handle(request);
	},
};
