/**
 * Unit tests for the room's AES-GCM helpers (modules/encryption.js).
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/encryption_test.mjs
 */

import { strict as assert } from "node:assert"
import { test, describe, beforeEach } from "node:test"

import { generateKey, importKey, encrypt, decrypt, encryptBuffer, decryptBuffer } from "modules/encryption"

function flipLastByte(base64) {
  const bytes = Buffer.from(base64, "base64")
  bytes[bytes.length - 1] ^= 0x01
  return bytes.toString("base64")
}

describe("generateKey and importKey", () => {
  test("generateKey returns a Base64 AES-256-GCM JWK for the URL fragment", async () => {
    const jwk = JSON.parse(atob(await generateKey()))

    assert.equal(jwk.kty, "oct")
    assert.equal(jwk.alg, "A256GCM")
    assert.equal(Buffer.from(jwk.k, "base64url").length, 32)
  })

  test("importKey turns the fragment back into a usable key", async () => {
    const key = await importKey(await generateKey())

    assert.equal(key.algorithm.name, "AES-GCM")
    assert.equal(key.algorithm.length, 256)
    assert.deepEqual([...key.usages].sort(), ["decrypt", "encrypt"])
  })

  test("every generated key is different", async () => {
    assert.notEqual(await generateKey(), await generateKey())
  })

  test("importKey rejects a fragment that isn't a key", async (t) => {
    t.mock.method(console, "error", () => {})

    await assert.rejects(importKey("invalid"))
    await assert.rejects(importKey(btoa(JSON.stringify({ kty: "oct" }))))
  })
})

describe("encrypt and decrypt", () => {
  let key

  beforeEach(async () => {
    key = await importKey(await generateKey())
  })

  test("round-trip text, including non-ASCII", async () => {
    const message = "hello, κόσμε 🔒"

    assert.equal(await decrypt(await encrypt(message, key), key), message)
  })

  test("use a fresh IV for every message", async () => {
    const first = await encrypt("same message", key)
    const second = await encrypt("same message", key)

    assert.notEqual(first, second)
    assert.notDeepEqual(Buffer.from(first, "base64").subarray(0, 12), Buffer.from(second, "base64").subarray(0, 12))
  })

  test("output is IV (12 bytes) || ciphertext || 16-byte tag", async () => {
    const bytes = Buffer.from(await encrypt("abc", key), "base64")

    assert.equal(bytes.length, 12 + 3 + 16)
  })

  test("decrypt fails with the wrong key", async (t) => {
    t.mock.method(console, "error", () => {})
    const otherKey = await importKey(await generateKey())

    await assert.rejects(decrypt(await encrypt("secret", key), otherKey))
  })

  test("decrypt fails on a tampered ciphertext", async (t) => {
    t.mock.method(console, "error", () => {})

    await assert.rejects(decrypt(flipLastByte(await encrypt("secret", key)), key))
  })
})

describe("encryptBuffer and decryptBuffer", () => {
  let key

  beforeEach(async () => {
    key = await importKey(await generateKey())
  })

  test("round-trip binary data", async () => {
    const data = crypto.getRandomValues(new Uint8Array(65_536))

    const encrypted = await encryptBuffer(data.buffer, key)
    assert.equal(encrypted.byteLength, 12 + data.length + 16)

    assert.deepEqual(new Uint8Array(await decryptBuffer(encrypted, key)), data)
  })

  test("decryptBuffer fails on a tampered chunk", async (t) => {
    t.mock.method(console, "error", () => {})
    const encrypted = new Uint8Array(await encryptBuffer(new Uint8Array([1, 2, 3]).buffer, key))
    encrypted[20] ^= 0x01

    await assert.rejects(decryptBuffer(encrypted.buffer, key))
  })

  test("decryptBuffer fails with the wrong key", async (t) => {
    t.mock.method(console, "error", () => {})
    const otherKey = await importKey(await generateKey())

    await assert.rejects(decryptBuffer(await encryptBuffer(new Uint8Array([1, 2, 3]).buffer, key), otherKey))
  })
})
