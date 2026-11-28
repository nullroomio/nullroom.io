/**
 * Unit tests for the join-code crypto (modules/handshake_crypto.js).
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/handshake_crypto_test.mjs
 */

import { strict as assert } from "node:assert"
import { createHash } from "node:crypto"
import { test, describe } from "node:test"

import { generatePhrase, computeIdentifier, encryptUrl, decryptUrl, createHandshake } from "modules/handshake_crypto"
import { WORDLIST } from "utils/wordlist"

const ROOM_URL = "https://nullroom.io/rooms/0b7a3c4e-1f2d-4c5b-9a8e-7d6c5b4a3f2e#eyJhbGciOiJBMjU2R0NNIn0="

describe("generatePhrase", () => {
  test("returns four dash-separated words from the BIP-39 list", () => {
    assert.equal(WORDLIST.length, 2048)

    for (let i = 0; i < 20; i++) {
      const words = generatePhrase().split("-")
      assert.equal(words.length, 4)
      for (const word of words) assert.ok(WORDLIST.includes(word), `${word} is in the wordlist`)
    }
  })

  test("returns a different phrase each time", () => {
    const phrases = new Set(Array.from({ length: 20 }, generatePhrase))

    assert.equal(phrases.size, 20)
  })
})

describe("computeIdentifier", () => {
  test("is the SHA-256 hex of the phrase, the same digest the server keys Redis by", async () => {
    const phrase = "neon-zebra-piano-rocket"

    assert.equal(await computeIdentifier(phrase), createHash("sha256").update(phrase).digest("hex"))
  })
})

describe("encryptUrl and decryptUrl", () => {
  test("round-trip the room URL with the phrase", async () => {
    const phrase = generatePhrase()

    assert.equal(await decryptUrl(await encryptUrl(ROOM_URL, phrase), phrase), ROOM_URL)
  })

  test("the blob doesn't contain the URL or its key", async () => {
    const blob = Buffer.from(await encryptUrl(ROOM_URL, generatePhrase()), "base64").toString("latin1")

    assert.ok(!blob.includes("nullroom.io"))
    assert.ok(!blob.includes("eyJhbGciOiJBMjU2R0NNIn0"))
  })

  test("use a fresh IV each time", async () => {
    const phrase = generatePhrase()

    assert.notEqual(await encryptUrl(ROOM_URL, phrase), await encryptUrl(ROOM_URL, phrase))
  })

  test("decryptUrl fails with the wrong phrase", async () => {
    const blob = await encryptUrl(ROOM_URL, "neon-zebra-piano-rocket")

    await assert.rejects(decryptUrl(blob, "neon-zebra-piano-rockets"))
  })

  test("decryptUrl fails on a tampered blob", async () => {
    const phrase = generatePhrase()
    const bytes = Buffer.from(await encryptUrl(ROOM_URL, phrase), "base64")
    bytes[bytes.length - 1] ^= 0x01

    await assert.rejects(decryptUrl(bytes.toString("base64"), phrase))
  })
})

describe("createHandshake", () => {
  test("returns a phrase, its identifier and the URL encrypted under it", async () => {
    const { phrase, identifier, encryptedBlob } = await createHandshake(ROOM_URL)

    assert.match(phrase, /^[a-z]+(-[a-z]+){3}$/)
    assert.equal(identifier, await computeIdentifier(phrase))
    assert.equal(await decryptUrl(encryptedBlob, phrase), ROOM_URL)
  })
})
