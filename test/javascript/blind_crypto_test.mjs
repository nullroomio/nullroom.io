/**
 * Unit tests for the client side of the RSA blind-token flow (utils/blind_crypto.js).
 * The test plays the server: it signs the blinded message with a real RSA key.
 * Node's own RSA-PSS (SHA-384, no salt) checks that the tokens are standard
 * RFC 9474 signatures, the kind the server verifies with OpenSSL.
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/blind_crypto_test.mjs
 */

import { strict as assert } from "node:assert"
import { constants, generateKeyPairSync, sign, verify } from "node:crypto"
import { test, describe } from "node:test"

import { createBlindedPayload, unblindSignature, verifySignature } from "utils/blind_crypto"

function base64urlToHex(value) {
  return Buffer.from(value, "base64url").toString("hex")
}

function modPow(base, exponent, modulus) {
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

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 })
const jwk = privateKey.export({ format: "jwk" })
const modulusHex = base64urlToHex(jwk.n)
const exponentHex = base64urlToHex(jwk.e)
const n = BigInt(`0x${modulusHex}`)
const e = BigInt(`0x${exponentHex}`)
const d = BigInt(`0x${base64urlToHex(jwk.d)}`)
const PSS = { padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 0 }

// What the server does with the blinded message: raw RSA signing.
function serverSign(blindedMessageHex) {
  return modPow(BigInt(`0x${blindedMessageHex}`), d, n).toString(16)
}

async function issueToken() {
  const payload = await createBlindedPayload({ modulusHex, exponentHex })
  const signedBlindedHex = serverSign(payload.blindedMessageHex)
  const signatureHex = unblindSignature({ signedBlindedHex, blindingFactorHex: payload.blindingFactorHex, modulusHex })
  return { ...payload, signedBlindedHex, signatureHex }
}

function modInverse(a, m) {
  let [t, newT, r, newR] = [0n, 1n, m, a % m]
  while (newR !== 0n) {
    const q = r / newR
    ;[t, newT] = [newT, t - q * newT]
    ;[r, newR] = [newR, r - q * newR]
  }
  return t < 0n ? t + m : t
}

function bitLength(value) {
  return value.toString(2).length
}

// The server's linking attack: for each blinded signature s' it issued, s'/s
// mod n is the client's blinding factor. If clients draw r from a short range,
// the claim whose ratio falls in that range is the one that bought the
// receipt. Returns that claim's index, or -1.
function linkReceipt(signedBlindedHexes, signatureHex, maxBits) {
  const sInverse = modInverse(BigInt(`0x${signatureHex}`), n)
  return signedBlindedHexes.findIndex((hex) => bitLength((BigInt(`0x${hex}`) * sInverse) % n) <= maxBits)
}

function check({ messageHex, signatureHex }) {
  return verifySignature({ messageHex, signatureHex, exponentHex, modulusHex })
}

describe("blind signatures", () => {
  test("an unblinded server signature verifies against the original message", async () => {
    assert.ok(await check(await issueToken()))
  })

  test("the token is a standard RSA-PSS SHA-384 signature with no salt", async () => {
    const { messageHex, signatureHex } = await issueToken()
    const message = Buffer.from(messageHex, "hex")
    const signature = Buffer.from(signatureHex, "hex")

    assert.equal(signature.length, 256, "signature is padded to the modulus length")
    assert.ok(verify("sha384", message, { key: publicKey, ...PSS }, signature))
    assert.deepEqual(signature, sign("sha384", message, { key: privateKey, ...PSS }), "matches Node's own signature")
  })

  test("accepts a signature Node made directly", async () => {
    const message = crypto.getRandomValues(new Uint8Array(32))
    const signature = sign("sha384", message, { key: privateKey, ...PSS })

    assert.ok(await check({ messageHex: Buffer.from(message).toString("hex"), signatureHex: signature.toString("hex") }))
  })

  test("rejects a token forged without the server: pick s, claim s^e mod n as the message", async () => {
    const s = BigInt(`0x${Buffer.from(crypto.getRandomValues(new Uint8Array(200))).toString("hex")}`) % n
    const forgedMessage = modPow(s, e, n)

    assert.ok(!await check({ messageHex: forgedMessage.toString(16), signatureHex: s.toString(16) }))
  })

  test("the server never sees the message it signs", async () => {
    const { messageHex, blindedMessageHex } = await createBlindedPayload({ modulusHex, exponentHex })

    assert.ok(!blindedMessageHex.includes(messageHex))
  })

  test("messages are 32 random bytes", async () => {
    const messages = new Set()
    for (let i = 0; i < 10; i++) {
      const { messageHex } = await createBlindedPayload({ modulusHex, exponentHex })
      assert.match(messageHex, /^[0-9a-f]{64}$/)
      messages.add(messageHex)
    }

    assert.equal(messages.size, 10)
  })

  test("a signature doesn't verify for another message", async () => {
    const first = await issueToken()
    const second = await issueToken()

    assert.ok(!await check({ messageHex: second.messageHex, signatureHex: first.signatureHex }))
  })

  test("a tampered signature doesn't verify", async () => {
    const { messageHex, signatureHex } = await issueToken()
    const tampered = (BigInt(`0x${signatureHex}`) ^ 1n).toString(16)

    assert.ok(!await check({ messageHex, signatureHex: tampered }))
  })

  test("the blinded signature itself doesn't verify for the message", async () => {
    const payload = await createBlindedPayload({ modulusHex, exponentHex })

    assert.ok(!await check({ messageHex: payload.messageHex, signatureHex: serverSign(payload.blindedMessageHex) }))
  })

  test("a message that isn't 32 bytes doesn't verify", async () => {
    const { messageHex, signatureHex } = await issueToken()

    assert.ok(!await check({ messageHex: messageHex.slice(2), signatureHex }))
    assert.ok(!await check({ messageHex: `00${messageHex}`, signatureHex }))
  })

  test("a signature not below the modulus doesn't verify", async () => {
    const { messageHex } = await issueToken()

    assert.ok(!await check({ messageHex, signatureHex: modulusHex }))
  })
})

describe("unlinkability", () => {
  const nBits = bitLength(n)

  test("the blinding factor is drawn from the whole range below the modulus", async () => {
    for (let i = 0; i < 20; i++) {
      const { blindingFactorHex } = await createBlindedPayload({ modulusHex, exponentHex })
      const r = BigInt(`0x${blindingFactorHex}`)

      assert.ok(r < n)
      assert.ok(bitLength(r) > nBits - 64, `a ${bitLength(r)}-bit blinding factor under a ${nBits}-bit modulus`)
    }
  })

  test("the server can't match a receipt to the blinded signature it issued", async () => {
    const tokens = await Promise.all(Array.from({ length: 5 }, issueToken))
    const claims = tokens.map((token) => token.signedBlindedHex)

    for (const token of tokens) {
      assert.equal(linkReceipt(claims, token.signatureHex, 512), -1)
      assert.equal(linkReceipt(claims, token.signatureHex, nBits - 64), -1)
    }
  })

  test("the same check does match a receipt blinded with a short factor", async () => {
    const tokens = await Promise.all(Array.from({ length: 5 }, issueToken))
    const target = tokens[2]
    // What the server returns when r is 64 random bytes: s' = s * r mod n.
    const shortR = BigInt(`0x${Buffer.from(crypto.getRandomValues(new Uint8Array(64))).toString("hex")}`) | 1n
    const claims = tokens.map((token) => token.signedBlindedHex)
    claims[2] = ((BigInt(`0x${target.signatureHex}`) * shortR) % n).toString(16)

    assert.equal(linkReceipt(claims, target.signatureHex, 512), 2)
  })
})

describe("hex input", () => {
  test("accepts a 0x prefix", async () => {
    const { messageHex, signatureHex } = await issueToken()

    assert.ok(await verifySignature({
      messageHex: `0x${messageHex}`, signatureHex: `0X${signatureHex}`, exponentHex: `0x${exponentHex}`, modulusHex: `0x${modulusHex}`
    }))
  })

  test("rejects input that isn't hex", async () => {
    await assert.rejects(createBlindedPayload({ modulusHex: "not-hex", exponentHex }), /Invalid hex input/)
    await assert.rejects(createBlindedPayload({ modulusHex: "", exponentHex }), /Invalid hex input/)
    await assert.rejects(check({ messageHex: "zz", signatureHex: "aa" }), /Invalid hex input/)
  })

  test("rejects a modulus too small for the encoding", async () => {
    await assert.rejects(createBlindedPayload({ modulusHex: "ff".repeat(40), exponentHex }), /Modulus too small/)
  })

  test("rejects a blinding factor with no inverse", () => {
    assert.throws(
      () => unblindSignature({ signedBlindedHex: "2", blindingFactorHex: "6", modulusHex: "9" }),
      /not invertible/
    )
  })
})
