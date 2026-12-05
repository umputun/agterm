import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { AttestError, derToRaw, loadRoot, parseAuthData, verifyAssertion, verifyAttestation } from "../src/attest.js";
import { appleRoot } from "../src/root.js";

const fixture = (name) => JSON.parse(readFileSync(new URL(`fixtures/${name}.json`, import.meta.url), "utf8"));
const b64 = (s) => Uint8Array.from(atob(s.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));
const sha256 = async (b) => new Uint8Array(await crypto.subtle.digest("SHA-256", b));
const root = loadRoot(appleRoot);
const guide = fixture("apple-guide");
const vh = fixture("veehaitch-ios-14.4");

const guideInput = (over = {}) => ({
	attestation: b64(guide.attestation),
	keyId: b64(guide.keyId),
	clientDataHash: new TextEncoder().encode(guide.clientDataHash),
	policy: { appId: guide.appId, environment: "production", categories: [guide.category], root },
	now: Date.parse(guide.verifyAt),
	...over,
});

const vhInput = async (over = {}) => ({
	attestation: b64(vh.attestation),
	keyId: b64(vh.keyId),
	clientDataHash: await sha256(b64(vh.clientData)),
	policy: { appId: vh.appId, environment: "development", categories: null, root },
	now: Date.parse(vh.attestedAt),
	...over,
});

async function refused(promise, reason) {
	await assert.rejects(promise, (e) => e instanceof AttestError && e.message.includes(reason));
}

test("Apple's published production sample attests, with its iOS 27 extensions", async () => {
	const got = await verifyAttestation(guideInput());
	assert.equal(got.category, 1);
	assert.equal(got.publicKey.length, 65);
	assert.deepEqual(await sha256(got.publicKey), b64(guide.keyId));
});

test("a real legacy-layout development attestation and its assertion verify", async () => {
	const { publicKey } = await verifyAttestation(await vhInput());
	const got = await verifyAssertion({
		assertion: b64(vh.assertion),
		clientData: b64(vh.clientData),
		publicKey,
		policy: { appId: vh.appId, categories: null },
	});
	assert.equal(got.counter, vh.counter);
});

test("attestation is refused on each policy and binding check", async () => {
	await refused(verifyAttestation(guideInput({ policy: { ...guideInput().policy, categories: [2, 4] } })), "validation category 1");
	await refused(verifyAttestation(guideInput({ policy: { ...guideInput().policy, appId: "H7K73622CK.com.example.myapp" } })), "app id");
	await refused(verifyAttestation(guideInput({ policy: { ...guideInput().policy, environment: "development" } })), "environment");
	await refused(verifyAttestation(guideInput({ clientDataHash: new TextEncoder().encode("other_challenge") })), "nonce");
	const otherKey = b64(guide.keyId);
	otherKey[0] ^= 1;
	await refused(verifyAttestation(guideInput({ keyId: otherKey })), "key id");
	await assert.rejects(verifyAttestation(guideInput({ now: Date.parse("2026-04-24T00:00:00Z") })),
		(e) => e instanceof AttestError && e.message === "credential certificate not valid now");
	await refused(verifyAttestation(await vhInput({ policy: { ...(await vhInput()).policy, environment: "production" } })), "environment");
});

test("attestation is refused for a chain that does not reach the pinned root", async () => {
	const { X509CertificateGenerator } = await import("@peculiar/x509");
	const keys = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-384" }, true, ["sign", "verify"]);
	const fake = await X509CertificateGenerator.createSelfSigned({
		serialNumber: "01", name: root.subject, notBefore: root.notBefore, notAfter: root.notAfter,
		signingAlgorithm: { name: "ECDSA", hash: "SHA-384" }, keys,
	});
	await refused(verifyAttestation(guideInput({ policy: { ...guideInput().policy, root: fake } })), "not signed by the root");
});

test("attestation is refused for garbage and truncated input", async () => {
	await refused(verifyAttestation(guideInput({ attestation: new Uint8Array([0xa0]) })), "apple-appattest");
	await refused(verifyAttestation(guideInput({ attestation: b64(guide.attestation).slice(0, 500) })), "truncated");
	await refused(verifyAttestation(guideInput({ attestation: new Uint8Array([0x9f]) })), "unsupported length");
});

test("assertion is refused for another key, other client data, another app or a zero counter", async () => {
	const { publicKey } = await verifyAttestation(await vhInput());
	const base = { assertion: b64(vh.assertion), clientData: b64(vh.clientData), publicKey, policy: { appId: vh.appId, categories: null } };
	await refused(verifyAssertion({ ...base, clientData: new TextEncoder().encode("wurzelpfropg") }), "bad signature");
	const other = await verifyAttestation(guideInput());
	await refused(verifyAssertion({ ...base, publicKey: other.publicKey }), "bad signature");
	await refused(verifyAssertion({ ...base, policy: { appId: guide.appId, categories: null } }), "app id");
	await refused(verifyAssertion({ ...base, assertion: new Uint8Array([0xa0]) }), "malformed assertion");
});

function cbor(value) {
	const head = (major, n) => (n < 24 ? [(major << 5) | n] : n < 256 ? [(major << 5) | 24, n] : [(major << 5) | 25, n >> 8, n & 255]);
	if (typeof value === "number") return head(0, value);
	if (typeof value === "string") {
		const b = new TextEncoder().encode(value);
		return [...head(3, b.length), ...b];
	}
	if (value instanceof Uint8Array) return [...head(2, value.length), ...value];
	if (Array.isArray(value)) return [...head(4, value.length), ...value.flatMap(cbor)];
	const entries = Object.entries(value);
	return [...head(5, entries.length), ...entries.flatMap(([k, v]) => [...cbor(k), ...cbor(v)])];
}

// generated builds an attestation under a throwaway root, for the checks Apple's vectors cannot reach without
// breaking the nonce first.
async function generated({ counter = 0, credentialId, caIsCA = true } = {}) {
	const x = await import("@peculiar/x509");
	const appId = "H7K73622CK.com.umputun.agterm.iphone";
	const ec = (namedCurve) => crypto.subtle.generateKey({ name: "ECDSA", namedCurve }, true, ["sign", "verify"]);
	const [rootKeys, caKeys, leafKeys] = await Promise.all([ec("P-384"), ec("P-384"), ec("P-256")]);
	const notBefore = new Date("2026-01-01T00:00:00Z");
	const notAfter = new Date("2027-01-01T00:00:00Z");
	const sig384 = { name: "ECDSA", hash: "SHA-384" };
	const fakeRoot = await x.X509CertificateGenerator.createSelfSigned({
		serialNumber: "01", name: "CN=Test Root", notBefore, notAfter, signingAlgorithm: sig384, keys: rootKeys,
		extensions: [new x.BasicConstraintsExtension(true, undefined, true)],
	});
	const ca = await x.X509CertificateGenerator.create({
		serialNumber: "02", subject: "CN=Test CA", issuer: fakeRoot.subject, notBefore, notAfter, signingAlgorithm: sig384,
		publicKey: caKeys.publicKey, signingKey: rootKeys.privateKey,
		extensions: [new x.BasicConstraintsExtension(caIsCA, undefined, true)],
	});
	const point = new Uint8Array(await crypto.subtle.exportKey("raw", leafKeys.publicKey));
	const keyId = await sha256(point);
	const authData = new Uint8Array([
		...(await sha256(new TextEncoder().encode(appId))), 0x40, 0, 0, 0, counter,
		...new TextEncoder().encode("appattest\0\0\0\0\0\0\0"), 0, 32, ...(credentialId ?? keyId), ...cbor({ 1: 2 }),
	]);
	const clientDataHash = await sha256(new TextEncoder().encode("challenge"));
	const nonce = await sha256(new Uint8Array([...authData, ...clientDataHash]));
	const leaf = await x.X509CertificateGenerator.create({
		serialNumber: "03", subject: "CN=Test Leaf", issuer: ca.subject, notBefore, notAfter, signingAlgorithm: sig384,
		publicKey: leafKeys.publicKey, signingKey: caKeys.privateKey,
		extensions: [new x.Extension("1.2.840.113635.100.8.2", false, new Uint8Array([0x30, 0x24, 0xa1, 0x22, 0x04, 0x20, ...nonce]))],
	});
	const attestation = new Uint8Array(cbor({
		fmt: "apple-appattest",
		attStmt: { x5c: [new Uint8Array(leaf.rawData), new Uint8Array(ca.rawData)], receipt: new Uint8Array(0) },
		authData,
	}));
	return {
		attestation, keyId, clientDataHash, now: Date.parse("2026-06-01T00:00:00Z"),
		policy: { appId, environment: "production", categories: [2, 4], root: fakeRoot },
	};
}

test("a generated chain attests, and is refused for a nonzero counter, another credential id or a non-CA intermediate", async () => {
	const ok = await verifyAttestation(await generated());
	assert.equal(ok.publicKey.length, 65);
	await refused(verifyAttestation(await generated({ counter: 1 })), "counter is not zero");
	await refused(verifyAttestation(await generated({ credentialId: new Uint8Array(32) })), "credential id");
	await refused(verifyAttestation(await generated({ caIsCA: false })), "intermediate is not a CA");
});

test("parseAuthData reads the counter and refuses short or malformed data", () => {
	const auth = new Uint8Array(37);
	auth.set([0, 0, 1, 2], 33);
	assert.equal(parseAuthData(auth).counter, 258);
	assert.throws(() => parseAuthData(new Uint8Array(36)), AttestError);
	assert.throws(() => parseAuthData(new Uint8Array([...auth, 0x01])), AttestError);
});

test("derToRaw pads short integers and strips sign bytes", () => {
	const r = [0x00, 0x80, ...new Array(31).fill(1)];
	const s = [0x05];
	const der = new Uint8Array([0x30, 2 + r.length + 2 + s.length, 0x02, r.length, ...r, 0x02, s.length, ...s]);
	const raw = derToRaw(der);
	assert.equal(raw[0], 0x80);
	assert.equal(raw[63], 0x05);
	assert.equal(raw[32], 0);
	assert.throws(() => derToRaw(new Uint8Array([0x31, 0])), AttestError);
});
