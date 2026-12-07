import { test } from "node:test";
import assert from "node:assert/strict";
import { b64url, challenge, keys, open, seal, unb64url, validChallenge } from "../src/seal.js";

const secret = b64url(new Uint8Array(32).fill(7));
const other = b64url(new Uint8Array(32).fill(9));
const now = Date.UTC(2026, 11, 4, 12);
const exp = now / 1000 + 3600;

test("b64url round trips and refuses foreign alphabets", () => {
	const bytes = Uint8Array.from([0, 251, 255, 62, 63]);
	assert.deepEqual(unb64url(b64url(bytes)), bytes);
	assert.throws(() => unb64url("a+b/"));
});

test("seal opens with the same key and kind", async () => {
	const { seal: key } = await keys(secret);
	const text = await seal(key, "reg", { token: "abc", exp });
	assert.deepEqual(await open(key, "reg", text, { now }), { token: "abc", exp });
});

test("seal refuses another kind, another key, tampering, garbage and expiry", async () => {
	const { seal: key } = await keys(secret);
	const { seal: wrong } = await keys(other);
	const text = await seal(key, "reg", { token: "abc", exp });
	assert.equal(await open(key, "cred", text, { now }), null);
	assert.equal(await open(wrong, "reg", text, { now }), null);
	const bytes = unb64url(text);
	bytes[bytes.length - 1] ^= 1;
	assert.equal(await open(key, "reg", b64url(bytes), { now }), null);
	assert.equal(await open(key, "reg", "not base64!", { now }), null);
	assert.equal(await open(key, "reg", "", { now }), null);
	assert.equal(await open(key, "reg", text, { now: exp * 1000 }), null);
	assert.equal(await open(key, "reg", await seal(key, "reg", { token: "abc" }), { now }), null);
});

test("a value without expiry opens only when expiry is not required", async () => {
	const { seal: key } = await keys(secret);
	const text = await seal(key, "cred", { key: "pub" });
	assert.deepEqual(await open(key, "cred", text, { now, expiring: false }), { key: "pub" });
	assert.equal(await open(key, "cred", text, { now }), null);
	assert.equal(await open(key, "cred", await seal(key, "cred", "pub"), { now, expiring: false }), null);
	assert.equal(await open(key, "cred", await seal(key, "cred", { exp: "soon" }), { now, expiring: false }), null);
});

test("challenge is valid for five minutes from this relay only", async () => {
	const { challenge: key } = await keys(secret);
	const { challenge: wrong } = await keys(other);
	const text = await challenge(key, now);
	assert.equal(await validChallenge(key, text, now), true);
	assert.equal(await validChallenge(key, text, now + 300_000), true);
	assert.equal(await validChallenge(key, text, now + 301_000), false);
	assert.equal(await validChallenge(key, text, now - 1000), false);
	assert.equal(await validChallenge(wrong, text, now), false);
	const [ts, rnd, mac] = text.split(".");
	assert.equal(await validChallenge(key, `${Number(ts) + 1}.${rnd}.${mac}`, now + 1000), false);
	assert.equal(await validChallenge(key, "1.2", now), false);
	assert.equal(await validChallenge(key, 42, now), false);
});
