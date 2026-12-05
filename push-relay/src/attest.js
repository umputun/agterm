import "reflect-metadata";
import * as x509 from "@peculiar/x509";
import { decode, decodeAll } from "./cbor.js";

x509.cryptoProvider.set(crypto);

const nonceOid = "1.2.840.113635.100.8.2";
const aaguids = {
	production: new TextEncoder().encode("appattest\0\0\0\0\0\0\0"),
	development: new TextEncoder().encode("appattestdevelop"),
};
const categoryKey = "apple_validation_category_01";
const versionKey = "apple_bundle_version_01";

export class AttestError extends Error {}

function fail(reason) {
	throw new AttestError(reason);
}

const sha256 = async (bytes) => new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));

function equal(a, b) {
	if (a.length !== b.length) return false;
	let diff = 0;
	for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
	return diff === 0;
}

function concat(a, b) {
	const out = new Uint8Array(a.length + b.length);
	out.set(a);
	out.set(b, a.length);
	return out;
}

// parseAuthData reads WebAuthn authenticator data in both App Attest layouts: without and, from iOS 27, with a CBOR map of
// Apple extensions at the end, which Apple appends without setting the extension flag. `attested` says the data holds a
// credential (an attestation's); an assertion's holds none although Apple sets the 0x40 flag on it too.
export function parseAuthData(bytes, attested = false) {
	if (bytes.length < 37) fail("authenticator data too short");
	const out = {
		rpIdHash: bytes.slice(0, 32),
		flags: bytes[32],
		counter: new DataView(bytes.buffer, bytes.byteOffset + 33, 4).getUint32(0),
		extensions: new Map(),
	};
	let pos = 37;
	if (attested) {
		if (bytes.length < pos + 18) fail("attested credential data too short");
		out.aaguid = bytes.slice(pos, pos + 16);
		const len = (bytes[pos + 16] << 8) | bytes[pos + 17];
		pos += 18;
		if (bytes.length < pos + len) fail("credential id truncated");
		out.credentialId = bytes.slice(pos, pos + len);
		pos += len;
		pos = decode(bytes, pos).next;
	}
	if (pos < bytes.length) {
		const ext = decode(bytes, pos);
		if (!(ext.value instanceof Map) || ext.next !== bytes.length) fail("malformed extensions");
		out.extensions = ext.value;
	}
	return out;
}

// checkExtensions applies the policy to the iOS 27 launch category; phones before iOS 27 send no extensions.
function checkExtensions(extensions, policy) {
	const out = {};
	if (extensions.has(categoryKey)) {
		const raw = extensions.get(categoryKey);
		if (!(raw instanceof Uint8Array) || raw.length !== 4) fail("malformed validation category");
		out.category = new DataView(raw.buffer, raw.byteOffset, 4).getUint32(0, true);
		if (policy.categories && !policy.categories.includes(out.category)) fail(`validation category ${out.category}`);
	}
	if (extensions.has(versionKey)) {
		const version = extensions.get(versionKey);
		if (typeof version !== "string") fail("malformed bundle version");
		out.bundleVersion = version;
	}
	return out;
}

function within(cert, role, now) {
	if (now < cert.notBefore.getTime() || now > cert.notAfter.getTime()) fail(`${role} certificate not valid now`);
}

// checkChain accepts only the credential certificate signed by an intermediate CA that Apple's pinned root signed, each
// valid at `now`; path building alone is not a trust decision.
async function checkChain(x5c, root, now) {
	if (!Array.isArray(x5c) || x5c.length !== 2 || !x5c.every((c) => c instanceof Uint8Array)) fail("x5c must hold two certificates");
	let leaf;
	let ca;
	try {
		leaf = new x509.X509Certificate(x5c[0]);
		ca = new x509.X509Certificate(x5c[1]);
	} catch {
		fail("unreadable certificate");
	}
	within(leaf, "credential", now);
	within(ca, "intermediate", now);
	within(root, "root", now);
	const caBasic = ca.getExtension(x509.BasicConstraintsExtension);
	if (!caBasic?.ca) fail("intermediate is not a CA");
	if (leaf.getExtension(x509.BasicConstraintsExtension)?.ca) fail("credential certificate is a CA");
	if (ca.issuer !== root.subject || leaf.issuer !== ca.subject) fail("certificate names do not chain");
	if (!(await ca.verify({ publicKey: root.publicKey, signatureOnly: true }))) fail("intermediate not signed by the root");
	if (!(await leaf.verify({ publicKey: ca.publicKey, signatureOnly: true }))) fail("credential not signed by the intermediate");
	return leaf;
}

// leafNonce reads the credential certificate's nonce extension: SEQUENCE { [1] { OCTET STRING (32) } }.
function leafNonce(leaf) {
	const ext = leaf.getExtension(nonceOid);
	if (!ext) fail("no nonce extension");
	const v = new Uint8Array(ext.value);
	const prefix = [0x30, 0x24, 0xa1, 0x22, 0x04, 0x20];
	if (v.length !== 38 || prefix.some((b, i) => v[i] !== b)) fail("malformed nonce extension");
	return v.slice(6);
}

// leafPoint is the credential certificate's P-256 public key as an X9.62 uncompressed point.
function leafPoint(leaf) {
	const spki = new Uint8Array(leaf.publicKey.rawData);
	if (spki.length !== 91 || spki[26] !== 0x04) fail("credential key is not P-256");
	return spki.slice(26);
}

// verifyAttestation checks an App Attest attestation by Apple's published steps and returns the attested public key.
// `policy` is { appId, environment, categories (null for any), root (the pinned X509Certificate) }.
export async function verifyAttestation({ attestation, keyId, clientDataHash, policy, now = Date.now() }) {
	let obj;
	try {
		obj = decodeAll(attestation);
	} catch (e) {
		fail(`attestation: ${e.message}`);
	}
	if (!(obj instanceof Map) || obj.get("fmt") !== "apple-appattest") fail("not an apple-appattest object");
	const stmt = obj.get("attStmt");
	const authData = obj.get("authData");
	if (!(stmt instanceof Map) || !(authData instanceof Uint8Array)) fail("malformed attestation");
	const leaf = await checkChain(stmt.get("x5c"), policy.root, now);
	const nonce = await sha256(concat(authData, clientDataHash));
	if (!equal(leafNonce(leaf), nonce)) fail("nonce mismatch");
	const point = leafPoint(leaf);
	if (!equal(await sha256(point), keyId)) fail("key id does not match the credential key");
	const auth = parseAuthData(authData, true);
	if (!equal(auth.rpIdHash, await sha256(new TextEncoder().encode(policy.appId)))) fail("app id mismatch");
	if (auth.counter !== 0) fail("counter is not zero");
	if (!auth.aaguid || !equal(auth.aaguid, aaguids[policy.environment])) fail("wrong environment");
	if (!equal(auth.credentialId, keyId)) fail("credential id mismatch");
	return { publicKey: point, ...checkExtensions(auth.extensions, policy) };
}

// derToRaw turns an ASN.1 ECDSA signature into the 64-byte r||s form Web Crypto verifies.
export function derToRaw(der) {
	const bad = () => fail("malformed signature");
	if (der[0] !== 0x30 || der[1] !== der.length - 2) bad();
	const out = new Uint8Array(64);
	let pos = 2;
	for (const half of [0, 32]) {
		if (der[pos] !== 0x02) bad();
		let len = der[pos + 1];
		let start = pos + 2;
		pos = start + len;
		if (pos > der.length) bad();
		while (len > 32 && der[start] === 0) {
			start++;
			len--;
		}
		if (len > 32) bad();
		out.set(der.slice(start, start + len), half + 32 - len);
	}
	if (pos !== der.length) bad();
	return out;
}

// verifyAssertion checks an App Attest assertion over `clientData` with the attested `publicKey` and returns its counter.
// The counter is checked only to be positive: tracking that it increases would need relay state.
export async function verifyAssertion({ assertion, clientData, publicKey, policy }) {
	let obj;
	try {
		obj = decodeAll(assertion);
	} catch (e) {
		fail(`assertion: ${e.message}`);
	}
	const signature = obj instanceof Map ? obj.get("signature") : undefined;
	const authData = obj instanceof Map ? obj.get("authenticatorData") : undefined;
	if (!(signature instanceof Uint8Array) || !(authData instanceof Uint8Array)) fail("malformed assertion");
	const nonce = await sha256(concat(authData, await sha256(clientData)));
	let key;
	try {
		key = await crypto.subtle.importKey("raw", publicKey, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
	} catch {
		fail("bad public key");
	}
	const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, derToRaw(signature), nonce);
	if (!ok) fail("bad signature");
	const auth = parseAuthData(authData);
	if (!equal(auth.rpIdHash, await sha256(new TextEncoder().encode(policy.appId)))) fail("app id mismatch");
	if (auth.counter <= 0) fail("counter is not positive");
	checkExtensions(auth.extensions, policy);
	return { counter: auth.counter };
}

export function loadRoot(pem) {
	return new x509.X509Certificate(pem);
}
