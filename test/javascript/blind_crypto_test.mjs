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
  const signatureHex = unblindSignature({
    signedBlindedHex: serverSign(payload.blindedMessageHex),
    blindingFactorHex: payload.blindingFactorHex,
    modulusHex
  })
  return { ...payload, signatureHex }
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
