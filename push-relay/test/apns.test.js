import { test } from "node:test";
import assert from "node:assert/strict";
import { Provider, topic } from "../src/apns.js";
import { unb64url } from "../src/seal.js";

async function keyPair() {
	const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
	const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
	const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----\n`;
	return { pem, publicKey: pair.publicKey };
}

function stub(responses) {
	const calls = [];
	const fetcher = async (url, init) => {
		calls.push({ url, init });
		const next = responses.shift() ?? { status: 200 };
		return new Response(next.body ?? null, { status: next.status });
	};
	return { calls, fetcher };
}

const alert = { deviceToken: "ab".repeat(32), payload: { aps: { alert: "x" } }, collapseId: "s1", expiration: 1765000000 };

test("token is an ES256 JWT over team and kid that verifies with the key", async () => {
	const { pem, publicKey } = await keyPair();
	const p = new Provider({ keyPem: pem, keyId: "KID123", clock: () => 1_765_000_000_000 });
	const [h, c, s] = (await p.token()).split(".");
	assert.deepEqual(JSON.parse(new TextDecoder().decode(unb64url(h))), { alg: "ES256", kid: "KID123" });
	assert.deepEqual(JSON.parse(new TextDecoder().decode(unb64url(c))), { iss: "H7K73622CK", iat: 1_765_000_000 });
	const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, unb64url(s),
		new TextEncoder().encode(`${h}.${c}`));
	assert.equal(ok, true);
});

test("token is reused inside 50 minutes and renewed after", async () => {
	const { pem } = await keyPair();
	let now = 1_765_000_000_000;
	const p = new Provider({ keyPem: pem, keyId: "K", clock: () => now });
	const first = await p.token();
	now += 49 * 60 * 1000;
	assert.equal(await p.token(), first);
	now += 2 * 60 * 1000;
	assert.notEqual(await p.token(), first);
});

test("send posts the alert with the APNs headers", async () => {
	const { pem } = await keyPair();
	const { calls, fetcher } = stub([{ status: 200 }]);
	const p = new Provider({ keyPem: pem, keyId: "K", fetcher });
	assert.deepEqual(await p.send(alert), { status: 200, terminal: false });
	assert.equal(calls[0].url, `https://api.push.apple.com/3/device/${"ab".repeat(32)}`);
	const h = calls[0].init.headers;
	assert.equal(h["apns-topic"], topic);
	assert.equal(h["apns-push-type"], "alert");
	assert.equal(h["apns-collapse-id"], "s1");
	assert.equal(h["apns-expiration"], "1765000000");
	assert.match(h.authorization, /^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
	assert.deepEqual(JSON.parse(calls[0].init.body), { aps: { alert: "x" } });
});

test("send marks only dead-token answers terminal", async () => {
	const { pem } = await keyPair();
	const cases = [
		[{ status: 410, body: '{"reason":"Unregistered"}' }, true],
		[{ status: 400, body: '{"reason":"BadDeviceToken"}' }, true],
		[{ status: 400, body: '{"reason":"DeviceTokenNotForTopic"}' }, true],
		[{ status: 429, body: '{"reason":"TooManyRequests"}' }, false],
		[{ status: 500, body: "not json" }, false],
	];
	for (const [response, terminal] of cases) {
		const p = new Provider({ keyPem: pem, keyId: "K", fetcher: stub([response]).fetcher });
		assert.equal((await p.send(alert)).terminal, terminal, response.body);
	}
});

test("an expired provider token is renewed on the next send", async () => {
	const { pem } = await keyPair();
	let now = 1_765_000_000_000;
	const { calls, fetcher } = stub([{ status: 403, body: '{"reason":"ExpiredProviderToken"}' }, { status: 200 }]);
	const p = new Provider({ keyPem: pem, keyId: "K", fetcher, clock: () => now });
	await p.send(alert);
	now += 1000;
	await p.send(alert);
	assert.notEqual(calls[0].init.headers.authorization, calls[1].init.headers.authorization);
});

test("concurrent sends on a cold or stale cache share one token", async () => {
	const { pem } = await keyPair();
	let now = 1_765_000_000_000;
	const { calls, fetcher } = stub([]);
	const p = new Provider({ keyPem: pem, keyId: "K", fetcher, clock: () => now });
	await Promise.all([p.send(alert), p.send(alert), p.send(alert)]);
	now += 51 * 60 * 1000;
	await Promise.all([p.send(alert), p.send(alert)]);
	const tokens = calls.map((c) => c.init.headers.authorization);
	assert.equal(new Set(tokens.slice(0, 3)).size, 1);
	assert.equal(new Set(tokens.slice(3)).size, 1);
	assert.notEqual(tokens[0], tokens[3]);
});

test("a late ExpiredProviderToken keeps a newer cached token", async () => {
	const { pem } = await keyPair();
	let now = 1_765_000_000_000;
	let release;
	let arrived;
	const held = new Promise((resolve) => (release = resolve));
	const reached = new Promise((resolve) => (arrived = resolve));
	const calls = [];
	const fetcher = async (url, init) => {
		calls.push(init.headers.authorization);
		if (calls.length === 1) {
			arrived();
			await held;
			return new Response('{"reason":"ExpiredProviderToken"}', { status: 403 });
		}
		return new Response(null, { status: 200 });
	};
	const p = new Provider({ keyPem: pem, keyId: "K", fetcher, clock: () => now });
	const late = p.send(alert);
	await reached;
	now += 51 * 60 * 1000;
	await p.send(alert);
	release();
	await late;
	await p.send(alert);
	assert.notEqual(calls[0], calls[1]);
	assert.equal(calls[2], calls[1]);
});

// regression: workerd's fetch throws Illegal invocation when called with another object as `this`
test("the default fetcher calls the global fetch unbound", async (t) => {
	const { pem } = await keyPair();
	const original = globalThis.fetch;
	t.after(() => {
		globalThis.fetch = original;
	});
	globalThis.fetch = function () {
		if (this !== undefined && this !== globalThis) throw new TypeError("Illegal invocation");
		return Promise.resolve(new Response(null, { status: 200 }));
	};
	const p = new Provider({ keyPem: pem, keyId: "K" });
	assert.deepEqual(await p.send(alert), { status: 200, terminal: false });
});
