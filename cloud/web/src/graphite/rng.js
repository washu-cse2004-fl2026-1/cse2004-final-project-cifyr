// SketchRNG from Etch/Design/Graphite/GraphiteSketch.swift: a string seed through 64-bit FNV-1a, then SplitMix64.
// 64-bit math is done on two uint32 halves (BigInt was ~20x slower for the 512 px paper tile).

const encoder = typeof TextEncoder === "undefined" ? null : new TextEncoder();

function utf8(text) {
  if (encoder) return encoder.encode(text);
  return Uint8Array.from(unescape(encodeURIComponent(text)), (c) => c.charCodeAt(0));
}

// High 32 bits of a 32 x 32 bit product, from 16-bit limbs so every partial product stays exact in a double.
function mulHi(a, b) {
  const a0 = a & 0xffff, a1 = a >>> 16, b0 = b & 0xffff, b1 = b >>> 16;
  const p00 = a0 * b0, p01 = a0 * b1, p10 = a1 * b0, p11 = a1 * b1;
  const mid = (p00 >>> 16) + (p01 & 0xffff) + (p10 & 0xffff);
  return (p11 + (p01 >>> 16) + (p10 >>> 16) + (mid >>> 16)) >>> 0;
}

// (ah:al) * (bh:bl) mod 2^64, written into out.
function mul64(ah, al, bh, bl, out) {
  out[1] = Math.imul(al, bl) >>> 0;
  out[0] = (mulHi(al, bl) + Math.imul(ah, bl) + Math.imul(al, bh)) >>> 0;
}

export function fnv1a64(text) {
  let hi = 0xcbf29ce4, lo = 0x84222325;
  const out = [0, 0];
  for (const byte of utf8(text)) {
    lo = (lo ^ byte) >>> 0;
    mul64(hi, lo, 0x00000100, 0x000001b3, out);
    hi = out[0];
    lo = out[1];
  }
  return [hi, lo];
}

export class SketchRNG {
  constructor(seed) {
    const [hi, lo] = typeof seed === "string" ? fnv1a64(seed) : seed;
    this.hi = hi >>> 0;
    this.lo = lo >>> 0;
    this.tmp = [0, 0];
  }

  // Returns [hi, lo] of the next 64-bit value.
  next() {
    const lo = this.lo + 0x7f4a7c15;
    this.lo = lo >>> 0;
    this.hi = (this.hi + 0x9e3779b9 + (lo > 0xffffffff ? 1 : 0)) >>> 0;
    let zh = this.hi, zl = this.lo;
    const t = this.tmp;
    // z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
    zl = (zl ^ ((zl >>> 30) | (zh << 2))) >>> 0;
    zh = (zh ^ (zh >>> 30)) >>> 0;
    mul64(zh, zl, 0xbf58476d, 0x1ce4e5b9, t);
    zh = t[0]; zl = t[1];
    // z = (z ^ (z >> 27)) * 0x94D049BB133111EB
    zl = (zl ^ ((zl >>> 27) | (zh << 5))) >>> 0;
    zh = (zh ^ (zh >>> 27)) >>> 0;
    mul64(zh, zl, 0x94d049bb, 0x133111eb, t);
    zh = t[0]; zl = t[1];
    // z ^ (z >> 31)
    zl = (zl ^ ((zl >>> 31) | (zh << 1))) >>> 0;
    zh = (zh ^ (zh >>> 31)) >>> 0;
    return [zh, zl];
  }

  // Uniform in [0, 1): the top 53 bits, exactly as Swift's (next >> 11) / 2^53.
  unit() {
    const [hi, lo] = this.next();
    return (hi * 2097152 + (lo >>> 11)) / 9007199254740992;
  }

  jitter(amount) {
    return (this.unit() - 0.5) * 2 * amount;
  }
}
