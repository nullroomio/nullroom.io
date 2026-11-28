/**
 * Unit tests for the client side of the RSA blind-token flow (utils/blind_crypto.js).
 * The test plays the server: it signs the blinded message with a real RSA key.
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/blind_crypto_test.mjs
 */

import { strict as assert } from "node:assert"
import { generateKeyPairSync } from "node:crypto"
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

const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 })
const jwk = privateKey.export({ format: "jwk" })
const modulusHex = base64urlToHex(jwk.n)
const exponentHex = base64urlToHex(jwk.e)
const n = BigInt(`0x${modulusHex}`)
const d = BigInt(`0x${base64urlToHex(jwk.d)}`)

// What the server does with the blinded message: raw RSA signing.
function serverSign(blindedMessageHex) {
  return modPow(BigInt(`0x${blindedMessageHex}`), d, n).toString(16)
}

function issueToken() {
  const payload = createBlindedPayload({ modulusHex, exponentHex })
  const signatureHex = unblindSignature({
    signedBlindedHex: serverSign(payload.blindedMessageHex),
    blindingFactorHex: payload.blindingFactorHex,
    modulusHex
  })
  return { ...payload, signatureHex }
}

describe("blind signatures", () => {
  test("an unblinded server signature verifies against the original message", () => {
    const { messageHex, signatureHex } = issueToken()

    assert.ok(verifySignature({ messageHex, signatureHex, exponentHex, modulusHex }))
  })

  test("the server never sees the message it signs", () => {
    const { messageHex, blindedMessageHex } = createBlindedPayload({ modulusHex, exponentHex })

    assert.notEqual(blindedMessageHex, messageHex)
  })

  test("messages carry 256 bits of randomness and are below the modulus", () => {
    const messages = new Set()
    for (let i = 0; i < 10; i++) {
      const { messageHex } = createBlindedPayload({ modulusHex, exponentHex })
      const message = BigInt(`0x${messageHex}`)
      assert.ok(message > 1n && message < n)
      assert.ok(messageHex.length <= 64)
      messages.add(messageHex)
    }

    assert.equal(messages.size, 10)
  })

  test("a signature doesn't verify for another message", () => {
    const first = issueToken()
    const second = issueToken()

    assert.ok(!verifySignature({ messageHex: second.messageHex, signatureHex: first.signatureHex, exponentHex, modulusHex }))
  })

  test("a tampered signature doesn't verify", () => {
    const { messageHex, signatureHex } = issueToken()
    const tampered = (BigInt(`0x${signatureHex}`) ^ 1n).toString(16)

    assert.ok(!verifySignature({ messageHex, signatureHex: tampered, exponentHex, modulusHex }))
  })

  test("the blinded signature itself doesn't verify for the message", () => {
    const payload = createBlindedPayload({ modulusHex, exponentHex })
    const signedBlindedHex = serverSign(payload.blindedMessageHex)

    assert.ok(!verifySignature({ messageHex: payload.messageHex, signatureHex: signedBlindedHex, exponentHex, modulusHex }))
  })
})

describe("hex input", () => {
  test("accepts a 0x prefix", () => {
    const { messageHex, signatureHex } = issueToken()

    assert.ok(verifySignature({
      messageHex: `0x${messageHex}`, signatureHex: `0X${signatureHex}`, exponentHex: `0x${exponentHex}`, modulusHex: `0x${modulusHex}`
    }))
  })

  test("rejects input that isn't hex", () => {
    assert.throws(() => createBlindedPayload({ modulusHex: "not-hex", exponentHex }), /Invalid hex input/)
    assert.throws(() => createBlindedPayload({ modulusHex: "", exponentHex }), /Invalid hex input/)
  })

  test("rejects a blinding factor with no inverse", () => {
    assert.throws(
      () => unblindSignature({ signedBlindedHex: "2", blindingFactorHex: "6", modulusHex: "9" }),
      /not invertible/
    )
  })
})
