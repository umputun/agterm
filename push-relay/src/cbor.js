// decode reads one CBOR item from `bytes` at `offset` and returns it with the offset after it. It covers what App Attest
// sends (integers, byte and text strings, arrays, maps, simple values); indefinite lengths, tags and floats are refused,
// and a nesting limit keeps hostile input from recursing deep.
export function decode(bytes, offset = 0, depth = 0) {
	if (depth > 16) throw new Error("cbor: nested too deep");
	if (offset >= bytes.length) throw new Error("cbor: truncated");
	const head = bytes[offset];
	const major = head >> 5;
	const info = head & 0x1f;
	let pos = offset + 1;
	let arg;
	if (info < 24) {
		arg = info;
	} else if (info <= 27) {
		const size = 1 << (info - 24);
		if (pos + size > bytes.length) throw new Error("cbor: truncated");
		arg = 0;
		for (let i = 0; i < size; i++) arg = arg * 256 + bytes[pos + i];
		if (!Number.isSafeInteger(arg)) throw new Error("cbor: length too large");
		pos += size;
	} else {
		throw new Error("cbor: unsupported length");
	}
	switch (major) {
		case 0:
			return { value: arg, next: pos };
		case 1:
			return { value: -1 - arg, next: pos };
		case 2:
		case 3: {
			if (pos + arg > bytes.length) throw new Error("cbor: truncated");
			const raw = bytes.slice(pos, pos + arg);
			return { value: major === 2 ? raw : new TextDecoder("utf-8", { fatal: true }).decode(raw), next: pos + arg };
		}
		case 4: {
			const out = [];
			for (let i = 0; i < arg; i++) {
				const item = decode(bytes, pos, depth + 1);
				out.push(item.value);
				pos = item.next;
			}
			return { value: out, next: pos };
		}
		case 5: {
			const out = new Map();
			for (let i = 0; i < arg; i++) {
				const key = decode(bytes, pos, depth + 1);
				const val = decode(bytes, key.next, depth + 1);
				out.set(key.value, val.value);
				pos = val.next;
			}
			return { value: out, next: pos };
		}
		case 7:
			if (info === 20) return { value: false, next: pos };
			if (info === 21) return { value: true, next: pos };
			if (info === 22) return { value: null, next: pos };
			throw new Error("cbor: unsupported simple value");
		default:
			throw new Error("cbor: tags are not supported");
	}
}

// decodeAll reads exactly one item that fills `bytes`.
export function decodeAll(bytes) {
	const { value, next } = decode(bytes);
	if (next !== bytes.length) throw new Error("cbor: trailing bytes");
	return value;
}
