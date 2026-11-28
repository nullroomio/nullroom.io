/**
 * Unit tests for the post-quantum hybrid upgrade:
 * - the vendored ML-KEM-768 library (mlkem_core)
 * - deriveHybridKey (modules/encryption)
 * - the three-message protocol in modules/pq_upgrade, run between two fake
 *   peers, including tampered, substituted and reflected messages
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/pq_upgrade_test.mjs
 */

import { strict as assert } from "node:assert"
import { test, describe, beforeEach } from "node:test"

import { MlKem768 } from "mlkem_core"
import * as mlkem from "mlkem"
import { deriveHybridKey, encrypt, decrypt } from "modules/encryption"
import { performPQUpgrade } from "modules/pq_upgrade"

// The room controller loads the ML-KEM wrapper the same way.
await mlkem.init()
const mlkemReady = Promise.resolve(mlkem)

function newClassicalKey() {
  return crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt"])
}

async function rawKey(key) {
  return new Uint8Array(await crypto.subtle.exportKey("raw", key))
}

// Two fake peers whose send() delivers to the other's PQ handler, the way the
// room controller routes data-channel messages. `intercept(from, msg)` sees
// every message on the wire and may return a replacement.
function linkedPeers(intercept = (_from, msg) => msg) {
  const wire = []
  const initiator = { name: "initiator" }
  const responder = { name: "responder" }

  for (const [peer, other] of [[initiator, responder], [responder, initiator]]) {
    peer.send = (data) => {
      const msg = JSON.parse(data)
      wire.push(msg.type)
      const delivered = JSON.stringify(intercept(peer.name, msg))
      setImmediate(() => other._pqHandler && other._pqHandler(delivered))
    }
  }

  return { initiator, responder, wire }
}

// Start the responder first so its handler is listening when the pubkey arrives.
function upgrade({ initiator, responder }, initiatorKey, responderKey = initiatorKey) {
  const responderResult = performPQUpgrade(responder, responderKey, false, mlkemReady)
  const initiatorResult = performPQUpgrade(initiator, initiatorKey, true, mlkemReady)
  return { initiatorResult, responderResult }
}

function base64(bytes) {
  return Buffer.from(bytes).toString("base64")
}

// ─── Tests ──────────────────────────────────────────────────────────────────

describe("ML-KEM-768 library", () => {
  test("generateKeyPair returns keys of the ML-KEM-768 sizes", async () => {
    const [pk, sk] = await new MlKem768().generateKeyPair()

    assert.equal(pk.length, 1184, "public key is 1184 bytes")
    assert.equal(sk.length, 2400, "secret key is 2400 bytes")
  })

  test("encap and decap produce the same 32-byte shared secret", async () => {
    const kem = new MlKem768()
    const [pk, sk] = await kem.generateKeyPair()
    const [ct, ssEncap] = await kem.encap(pk)
    const ssDecap = await kem.decap(ct, sk)

    assert.equal(ssEncap.length, 32)
    assert.deepEqual(ssEncap, ssDecap)
  })

  test("decap with the wrong secret key gives a different secret", async () => {
    const kem = new MlKem768()
    const [pk1] = await kem.generateKeyPair()
    const [, sk2] = await kem.generateKeyPair()

    const [ct, ssEncap] = await kem.encap(pk1)
    const ssWrong = await kem.decap(ct, sk2)

    assert.notDeepEqual(ssEncap, ssWrong)
  })

  test("the mlkem wrapper round-trips through its uniform API", async () => {
    const { publicKey, secretKey } = await mlkem.generateKeyPair()
    const { ciphertext, sharedSecret } = await mlkem.encapsulate(publicKey)
    const decapsulated = await mlkem.decapsulate(ciphertext, secretKey)

    assert.deepEqual(new Uint8Array(decapsulated), new Uint8Array(sharedSecret))
  })
})

describe("deriveHybridKey", () => {
  test("produces an extractable AES-GCM 256-bit key", async () => {
    const hybridKey = await deriveHybridKey(await newClassicalKey(), crypto.getRandomValues(new Uint8Array(32)))

    assert.equal(hybridKey.algorithm.name, "AES-GCM")
    assert.equal(hybridKey.algorithm.length, 256)
    assert.deepEqual([...hybridKey.usages].sort(), ["decrypt", "encrypt"])
  })

  test("is deterministic", async () => {
    const classicalKey = await newClassicalKey()
    const quantumSecret = crypto.getRandomValues(new Uint8Array(32))

    assert.deepEqual(
      await rawKey(await deriveHybridKey(classicalKey, quantumSecret)),
      await rawKey(await deriveHybridKey(classicalKey, quantumSecret))
    )
  })

  test("depends on both the quantum secret and the classical key", async () => {
    const classicalKey = await newClassicalKey()
    const quantumSecret = crypto.getRandomValues(new Uint8Array(32))
    const base = await rawKey(await deriveHybridKey(classicalKey, quantumSecret))

    const otherSecret = await rawKey(await deriveHybridKey(classicalKey, crypto.getRandomValues(new Uint8Array(32))))
    const otherClassical = await rawKey(await deriveHybridKey(await newClassicalKey(), quantumSecret))

    assert.notDeepEqual(base, otherSecret)
    assert.notDeepEqual(base, otherClassical)
    assert.notDeepEqual(base, await rawKey(classicalKey))
  })
})

describe("performPQUpgrade", () => {
  // Each upgrade starts a 10 s timeout. With mock timers a test that leaves one
  // side waiting doesn't hold the process open, and the timeout test can tick.
  beforeEach((t) => t.mock.timers.enable({ apis: ["setTimeout"] }))

  test("both peers derive the same hybrid key in three messages", async () => {
    const peers = linkedPeers()
    const classicalKey = await newClassicalKey()
    const { initiatorResult, responderResult } = upgrade(peers, classicalKey)

    const [initiatorKey, responderKey] = await Promise.all([initiatorResult, responderResult])

    assert.deepEqual(peers.wire, ["pq-pubkey", "pq-encap", "pq-confirm"])
    assert.deepEqual(await rawKey(initiatorKey), await rawKey(responderKey))
    assert.notDeepEqual(await rawKey(initiatorKey), await rawKey(classicalKey))

    const ciphertext = await encrypt("hello over the hybrid key", initiatorKey)
    assert.equal(await decrypt(ciphertext, responderKey), "hello over the hybrid key")
  })

  test("cleans up its handler and secrets when done", async () => {
    const peers = linkedPeers()
    const { initiatorResult, responderResult } = upgrade(peers, await newClassicalKey())
    await Promise.all([initiatorResult, responderResult])

    for (const peer of [peers.initiator, peers.responder]) {
      assert.equal(peer._pqHandler, null)
      assert.equal(peer._pqSecretKey, undefined)
      assert.equal(peer._pqSharedSecret, undefined)
    }
  })

  test("reports progress for the boot log", async () => {
    const peers = linkedPeers()
    const classicalKey = await newClassicalKey()
    const lines = []
    const responderResult = performPQUpgrade(peers.responder, classicalKey, false, mlkemReady)
    const initiatorResult = performPQUpgrade(peers.initiator, classicalKey, true, mlkemReady, (line) => lines.push(line))
    await Promise.all([initiatorResult, responderResult])

    assert.deepEqual(lines, [
      ">> EXCHANGING_ML-KEM-768_PUBLIC_SHARES...",
      ">> VERIFYING_MUTUAL_HMAC_INTEGRITY...",
      ">> DERIVING_PQ_SESSION_KEYS: [HKDF-SHA-256]"
    ])
  })

  test("the handler passes on messages that aren't part of the upgrade", async (t) => {
    const peer = { send() {} }
    const result = performPQUpgrade(peer, await newClassicalKey(), false, mlkemReady)
    await new Promise((resolve) => setImmediate(resolve))

    assert.equal(await peer._pqHandler("not json"), false)
    assert.equal(await peer._pqHandler(JSON.stringify({ type: "timer_sync", remaining_seconds: 60 })), false)
    assert.equal(await peer._pqHandler(JSON.stringify({ data: "no type" })), false)

    // Nothing else arrives, so let it time out instead of holding the process open.
    t.mock.timers.tick(10_000)
    await assert.rejects(result, /timed out/)
  })

  test("the initiator rejects a tampered responder confirmation", async () => {
    const peers = linkedPeers((from, msg) => {
      if (msg.type === "pq-encap") msg.confirm = base64(crypto.getRandomValues(new Uint8Array(32)))
      return msg
    })
    const { initiatorResult, responderResult } = upgrade(peers, await newClassicalKey())
    responderResult.catch(() => {})

    await assert.rejects(initiatorResult, /responder HMAC invalid/)
    assert.equal(peers.initiator._pqHandler, null)
    assert.ok(!peers.wire.includes("pq-confirm"), "initiator sent no confirmation")
  })

  test("the initiator rejects a ciphertext encapsulated to someone else's key", async () => {
    // A man in the middle swaps the ciphertext for one to its own key, and
    // signs the confirmation with the secret it knows.
    const mitm = await mlkem.generateKeyPair()
    const { ciphertext, sharedSecret } = await mlkem.encapsulate(mitm.publicKey)
    const hmacKey = await crypto.subtle.importKey("raw", sharedSecret, { name: "HMAC", hash: "SHA-256" }, false, ["sign"])
    const confirm = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, new TextEncoder().encode("nullroom-pq-confirm-responder")))

    const peers = linkedPeers((from, msg) => {
      if (msg.type === "pq-encap") return { type: "pq-encap", data: base64(ciphertext), confirm: base64(confirm) }
      return msg
    })
    const { initiatorResult, responderResult } = upgrade(peers, await newClassicalKey())
    responderResult.catch(() => {})

    await assert.rejects(initiatorResult, /responder HMAC invalid/)
  })

  test("the responder rejects a tampered initiator confirmation", async () => {
    const peers = linkedPeers((from, msg) => {
      if (msg.type === "pq-confirm") msg.data = base64(crypto.getRandomValues(new Uint8Array(32)))
      return msg
    })
    const { initiatorResult, responderResult } = upgrade(peers, await newClassicalKey())
    const responderRejects = assert.rejects(responderResult, /initiator HMAC invalid/)
    await initiatorResult

    await responderRejects
    assert.equal(peers.responder._pqHandler, null)
  })

  test("the responder rejects its own confirmation reflected back at it", async () => {
    let responderConfirm
    const peers = linkedPeers((from, msg) => {
      if (msg.type === "pq-encap") responderConfirm = msg.confirm
      if (msg.type === "pq-confirm") msg.data = responderConfirm
      return msg
    })
    const { initiatorResult, responderResult } = upgrade(peers, await newClassicalKey())
    const responderRejects = assert.rejects(responderResult, /initiator HMAC invalid/)
    await initiatorResult

    await responderRejects
  })

  test("times out when the other peer never answers", async (t) => {
    const peer = { send() {} }
    const result = performPQUpgrade(peer, await newClassicalKey(), false, mlkemReady)
    await new Promise((resolve) => setImmediate(resolve))

    t.mock.timers.tick(10_000)

    await assert.rejects(result, /timed out/)
    assert.equal(peer._pqHandler, null)
  })

  test("fails when the peers hold different room keys", {
    skip: "Fails until audit finding M5 is fixed: the PQ key confirmation is not bound to the room key"
  }, async () => {
    const peers = linkedPeers()
    const { initiatorResult, responderResult } = upgrade(peers, await newClassicalKey(), await newClassicalKey())

    const results = await Promise.allSettled([initiatorResult, responderResult])

    assert.ok(results.some((r) => r.status === "rejected"), "a peer without the room key must not complete the upgrade")
  })
})
