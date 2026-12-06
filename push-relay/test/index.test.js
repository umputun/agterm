import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Relay, categories } from "../src/index.js";
import { b64url, keys, open, seal } from "../src/seal.js";

const appId = "H7K73622CK.com.umputun.agterm.iphone";
const t0 = Date.UTC(2026, 11, 4, 12);
const host = "0b8f8a4e-6d0e-4c43-9a59-6c2f5f1d2e11";
const token = "ab".repeat(32);
const ids = { window: "11111111-2222-3333-4444-555555555555", session: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", pane: "99999999-8888-7777-6666-555555555555" };
const sha256 = async (b) => new Uint8Array(await crypto.subtle.digest("SHA-256", b));
const enc = new TextEncoder();

function derSignature(raw) {
	const int = (b) => {
		let i = 0;
		while (i < 31 && b[i] === 0) i++;
		const v = b.slice(i);
		return v[0] & 0x80 ? [0x02, v.length + 1, 0, ...v] : [0x02, v.length, ...v];
	};
	const body = [...int(raw.slice(0, 32)), ...int(raw.slice(32))];
	return new Uint8Array([0x30, body.length, ...body]);
}

// cborAssertion encodes { signature, authenticatorData } the way App Attest does.
function cborAssertion(signature, authData) {
	const text = (s) => [0x60 + s.length, ...enc.encode(s)];
	const bstr = (b) => [0x58, b.length, ...b];
	return new Uint8Array([0xa2, ...text("signature"), ...bstr(signature), ...text("authenticatorData"), ...bstr(authData)]);
}

async function setup({ now = t0, sent = { status: 200, terminal: false }, limited = false } = {}) {
	const k = await keys(b64url(new Uint8Array(32).fill(3)));
	const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
	const point = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
	const pushes = [];
	const clock = { now };
	const relay = new Relay({
		keys: k,
		provider: { send: async (p) => (pushes.push(p), sent) },
		policy: { appId, environment: "production", categories },
		limiter: { limit: async () => ({ success: !limited }) },
		now: () => clock.now,
	});
	const assert_ = async (clientData, { counter = 1, app = appId } = {}) => {
		const authData = new Uint8Array(37);
		authData.set(await sha256(enc.encode(app)));
		authData[32] = 0x40;
		new DataView(authData.buffer).setUint32(33, counter);
		const nonce = await sha256(new Uint8Array([...authData, ...(await sha256(enc.encode(clientData)))]));
		const raw = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, nonce));
		return b64url(cborAssertion(derSignature(raw), authData));
	};
	const credential = await seal(k.seal, "credential", { key: b64url(point) });
	const call = async (method, path, body) => {
		const res = await relay.handle(new Request(`https://push.agterm.com${path}`, {
			method, body: body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body),
		}));
		return { status: res.status, json: await res.json() };
	};
	return { k, relay, call, credential, assert: assert_, pushes, clock };
}

async function registered(s, over = {}) {
	const ch = (await s.call("GET", "/challenge")).json.challenge;
	const clientData = JSON.stringify({ v: 1, op: "register", challenge: ch, token, host, ...over });
	return s.call("POST", "/register", { credential: s.credential, clientData, assertion: await s.assert(clientData) });
}

const pushBody = (registration, over = {}) => ({ registration, hostName: "bigmac", sessionName: "deploy", ...ids, expiresIn: 600, ...over });

test("the deployed relay takes TestFlight, App Store and ad-hoc launches but not development builds", () => {
	assert.deepEqual([2, 3, 4, 5].filter((c) => categories.includes(c)), [2, 4, 5]);
});

test("the shared register fixture's clientData hashes to its recorded value", async () => {
	const fx = JSON.parse(readFileSync(new URL("fixtures/register-body.json", import.meta.url), "utf8"));
	const body = JSON.parse(fx.body);
	assert.equal(b64url(await sha256(enc.encode(body.clientData))), fx.clientDataSha256);
	assert.deepEqual(Object.keys(JSON.parse(body.clientData)), ["v", "op", "challenge", "token", "host"]);
});

test("register mints a grant that push opens, expiring 30 days after the challenge", async () => {
	const s = await setup();
	const reg = await registered(s);
	assert.equal(reg.status, 200);
	assert.equal(reg.json.expires, Math.floor(t0 / 1000) + 30 * 24 * 3600);
	const grant = await open(s.k.seal, "registration", reg.json.registration, { now: t0 });
	assert.deepEqual(grant, { token, host, exp: reg.json.expires });
});

test("a replay later in the challenge window gets the same expiry", async () => {
	const s = await setup();
	const ch = (await s.call("GET", "/challenge")).json.challenge;
	const clientData = JSON.stringify({ v: 1, op: "register", challenge: ch, token, host });
	const body = { credential: s.credential, clientData, assertion: await s.assert(clientData) };
	const first = await s.call("POST", "/register", body);
	s.clock.now = t0 + 240_000;
	const second = await s.call("POST", "/register", body);
	assert.equal(second.status, 200);
	assert.equal(second.json.expires, first.json.expires);
	s.clock.now = t0 + 301_000;
	assert.equal((await s.call("POST", "/register", body)).status, 403);
});

test("an app credential mints a fresh grant after the first one expired", async () => {
	const s = await setup();
	const first = await registered(s);
	s.clock.now = t0 + 31 * 24 * 3600 * 1000;
	assert.equal((await s.call("POST", "/push", pushBody(first.json.registration))).status, 403);
	const second = await registered(s);
	assert.equal(second.status, 200);
	assert.equal((await s.call("POST", "/push", pushBody(second.json.registration))).status, 200);
});

test("register refuses a bad credential, assertion, op, token, host or counter", async () => {
	const s = await setup();
	const ch = (await s.call("GET", "/challenge")).json.challenge;
	const good = JSON.stringify({ v: 1, op: "register", challenge: ch, token, host });
	const signed = async (cd, opts) => ({ credential: s.credential, clientData: cd, assertion: await s.assert(cd, opts) });
	assert.equal((await s.call("POST", "/register", { ...(await signed(good)), credential: "x" })).status, 403);
	assert.equal((await s.call("POST", "/register", { ...(await signed(good)), clientData: good.replace(host, host.replace("0", "1")) })).status, 403);
	assert.equal((await s.call("POST", "/register", await signed(good, { counter: 0 }))).status, 403);
	assert.equal((await s.call("POST", "/register", await signed(good, { app: "H7K73622CK.other" }))).status, 403);
	const bad = async (over) => (await s.call("POST", "/register", await signed(JSON.stringify({ v: 1, op: "register", challenge: ch, token, host, ...over })))).status;
	assert.equal(await bad({ op: "push" }), 400);
	assert.equal(await bad({ token: "XYZ" }), 400);
	assert.equal(await bad({ host: "not-a-uuid" }), 400);
	assert.equal(await bad({ challenge: "1.2.3" }), 403);
});

test("push sends the alert built from validated names and ids", async () => {
	const s = await setup();
	const reg = await registered(s);
	const res = await s.call("POST", "/push", pushBody(reg.json.registration, { question: "q-1" }));
	assert.equal(res.status, 200);
	const p = s.pushes[0];
	assert.equal(p.deviceToken, token);
	assert.equal(p.collapseId, ids.session);
	assert.equal(p.expiration, Math.floor(t0 / 1000) + 600);
	assert.deepEqual(p.payload, {
		aps: { alert: { body: "bigmac: deploy needs you" }, sound: "default", "thread-id": ids.session },
		host, ...ids, question: "q-1",
	});
});

test("push refuses bad fields and maps APNs answers", async () => {
	const s = await setup();
	const reg = (await registered(s)).json.registration;
	for (const over of [{ hostName: "" }, { hostName: "a\nb" }, { sessionName: "x".repeat(65) }, { pane: "p" }, { question: "a b" }, { expiresIn: 0 }, { expiresIn: 3601 }]) {
		assert.equal((await s.call("POST", "/push", pushBody(reg, over))).status, 400, JSON.stringify(over));
	}
	assert.equal((await s.call("POST", "/push", pushBody("forged"))).status, 403);
	const gone = await setup({ sent: { status: 410, terminal: true } });
	assert.equal((await gone.call("POST", "/push", pushBody((await registered(gone)).json.registration))).status, 410);
	const busy = await setup({ sent: { status: 429, terminal: false } });
	assert.equal((await busy.call("POST", "/push", pushBody((await registered(busy)).json.registration))).status, 502);
	const limited = await setup({ limited: true });
	assert.equal((await limited.call("POST", "/push", pushBody((await registered(limited)).json.registration))).status, 429);
	assert.equal(limited.pushes.length, 0);
});

test("requests are size-capped, must be JSON objects, and unknown routes are 404", async () => {
	const s = await setup();
	assert.equal((await s.call("POST", "/push", "x".repeat(17 * 1024))).status, 413);
	assert.equal((await s.call("POST", "/push", JSON.stringify({ a: "€".repeat(6000) }))).status, 413);
	let pulled = 0;
	const endless = new ReadableStream({
		pull(controller) {
			pulled++;
			controller.enqueue(new Uint8Array(4096).fill(0x20));
		},
	});
	const streamed = await s.relay.handle(new Request("https://push.agterm.com/push", { method: "POST", body: endless, duplex: "half" }));
	assert.equal(streamed.status, 413);
	assert.ok(pulled < 10, `read ${pulled} chunks`);
	assert.equal((await s.call("POST", "/push", "[1]")).status, 400);
	assert.equal((await s.call("POST", "/push", "{")).status, 400);
	assert.equal((await s.call("GET", "/push")).status, 404);
	assert.equal((await s.call("POST", "/attest", { challenge: "1.2.3", keyId: "a", attestation: "a" })).status, 403);
	const ch = (await s.call("GET", "/challenge")).json.challenge;
	assert.equal((await s.call("POST", "/attest", { challenge: ch, keyId: "AAAA", attestation: "oA" })).status, 403);
});
