function stripHexPrefix(value) {
  return String(value || "").replace(/^0x/i, "")
}

function hexToBigInt(value) {
  const hex = stripHexPrefix(value)
  if (!/^[0-9a-fA-F]+$/.test(hex)) throw new Error("Invalid hex input")
  return BigInt(`0x${hex}`)
}

function bigIntToHex(value) {
  if (value < 0n) throw new Error("Negative values are not supported")
  return value.toString(16)
}

function modPow(base, exponent, modulus) {
  if (modulus <= 0n) throw new Error("Modulus must be positive")
  let result = 1n
  let b = base % modulus
  let e = exponent

  while (e > 0n) {
    if (e & 1n) result = (result * b) % modulus
    e >>= 1n
    b = (b * b) % modulus
  }

  return result
}

function gcd(a, b) {
  let x = a
  let y = b
  while (y !== 0n) {
    const temp = y
    y = x % y
    x = temp
  }
  return x < 0n ? -x : x
}

function modInverse(a, m) {
  let t = 0n
  let newT = 1n
  let r = m
  let newR = ((a % m) + m) % m

  while (newR !== 0n) {
    const q = r / newR
    ;[t, newT] = [newT, t - q * newT]
    ;[r, newR] = [newR, r - q * newR]
  }

  if (r !== 1n) throw new Error("Value is not invertible modulo n")
  if (t < 0n) t += m
  return t
}

function randomBytes(length) {
  const bytes = new Uint8Array(length)
  crypto.getRandomValues(bytes)
  return bytes
}

function bytesToHex(bytes) {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("")
}

function hexToBytes(hex) {
  const bytes = new Uint8Array(hex.length / 2)
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16)
  return bytes
}

function bytesToBigInt(bytes) {
  return BigInt(`0x${bytesToHex(bytes) || "0"}`)
}

function byteLength(n) {
  return Math.ceil(n.toString(16).length / 2)
}

function bigIntToBytes(value, length) {
  return hexToBytes(value.toString(16).padStart(length * 2, "0"))
}

function base64url(bytes) {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

// The blinding factor r must be uniform below n (RFC 9474). A short r lets
// the server match a receipt to its blinded signature s', because s'/s mod n
// gives back r. Taking 16 bytes more than n before reducing keeps the bias
// below 2^-128.
function randomCoprime(n) {
  const length = byteLength(n) + 16
  let candidate

  do {
    candidate = bytesToBigInt(randomBytes(length)) % n
  } while (candidate <= 1n || gcd(candidate, n) !== 1n)

  return candidate
}

// Tokens follow RFC 9474 RSABSSA-SHA384-PSSZERO-Deterministic: the message is
// 32 random bytes, PSS-encoded with SHA-384 and no salt before blinding. The
// unblinded signature is then a standard RSA-PSS signature that the server
// checks with OpenSSL. Signing the raw message instead would let anyone pick
// a signature s and claim s^e mod n as its message.
const HASH = "SHA-384"
const HASH_BYTES = 48
const MESSAGE_BYTES = 32

async function sha384(bytes) {
  return new Uint8Array(await crypto.subtle.digest(HASH, bytes))
}

// MGF1 (RFC 8017 B.2.1) with SHA-384.
async function mgf1(seed, length) {
  const mask = new Uint8Array(length)
  for (let counter = 0, offset = 0; offset < length; counter++, offset += HASH_BYTES) {
    const block = new Uint8Array(seed.length + 4)
    block.set(seed)
    new DataView(block.buffer).setUint32(seed.length, counter)
    const hash = await sha384(block)
    mask.set(hash.subarray(0, Math.min(HASH_BYTES, length - offset)), offset)
  }
  return mask
}

// EMSA-PSS-ENCODE (RFC 8017 9.1.1) with an empty salt.
async function pssEncode(message, emBits) {
  const emLen = Math.ceil(emBits / 8)
  if (emLen < HASH_BYTES + 2) throw new Error("Modulus too small")

  const mPrime = new Uint8Array(8 + HASH_BYTES)
  mPrime.set(await sha384(message), 8)
  const hash = await sha384(mPrime)

  const db = new Uint8Array(emLen - HASH_BYTES - 1)
  db[db.length - 1] = 0x01
  const mask = await mgf1(hash, db.length)
  for (let i = 0; i < db.length; i++) db[i] ^= mask[i]
  db[0] &= 0xff >> (8 * emLen - emBits)

  const encoded = new Uint8Array(emLen)
  encoded.set(db)
  encoded.set(hash, db.length)
  encoded[emLen - 1] = 0xbc
  return encoded
}

export async function createBlindedPayload({ modulusHex, exponentHex }) {
  const n = hexToBigInt(modulusHex)
  const e = hexToBigInt(exponentHex)

  const message = randomBytes(MESSAGE_BYTES)
  const encoded = bytesToBigInt(await pssEncode(message, n.toString(2).length - 1))
  if (gcd(encoded, n) !== 1n) throw new Error("Encoded message is not invertible modulo n")

  const blindingFactor = randomCoprime(n)
  const blindedMessage = (encoded * modPow(blindingFactor, e, n)) % n

  return {
    messageHex: bytesToHex(message),
    blindingFactorHex: bigIntToHex(blindingFactor),
    blindedMessageHex: bigIntToHex(blindedMessage)
  }
}

export function unblindSignature({ signedBlindedHex, blindingFactorHex, modulusHex }) {
  const sPrime = hexToBigInt(signedBlindedHex)
  const r = hexToBigInt(blindingFactorHex)
  const n = hexToBigInt(modulusHex)

  const rInverse = modInverse(r, n)
  const signature = (sPrime * rInverse) % n

  return bigIntToHex(signature).padStart(byteLength(n) * 2, "0")
}

export async function verifySignature({ messageHex, signatureHex, exponentHex, modulusHex }) {
  hexToBigInt(messageHex)
  const signature = hexToBigInt(signatureHex)
  const e = hexToBigInt(exponentHex)
  const n = hexToBigInt(modulusHex)

  const messageDigits = stripHexPrefix(messageHex)
  if (messageDigits.length !== MESSAGE_BYTES * 2 || signature >= n) return false

  const size = byteLength(n)
  const key = await crypto.subtle.importKey(
    "jwk",
    { kty: "RSA", n: base64url(bigIntToBytes(n, size)), e: base64url(bigIntToBytes(e, byteLength(e))), ext: true },
    { name: "RSA-PSS", hash: HASH },
    false,
    ["verify"]
  )

  return crypto.subtle.verify({ name: "RSA-PSS", saltLength: 0 }, key, bigIntToBytes(signature, size), hexToBytes(messageDigits))
}
