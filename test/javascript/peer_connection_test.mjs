/**
 * Unit tests for modules/peer_connection.js, run against a fake RTCPeerConnection.
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/peer_connection_test.mjs
 */

import { strict as assert } from "node:assert"
import { test, describe, beforeEach } from "node:test"

import { PeerConnection } from "modules/peer_connection"

// ─── Fake WebRTC ───

class FakeDataChannel {
  constructor(label) {
    this.label = label
    this.readyState = "connecting"
    this.sent = []
    this.closed = false
  }

  send(data) { this.sent.push(data) }
  close() { this.closed = true }
}

class FakeRTCPeerConnection {
  constructor(config) {
    this.config = config
    this.channels = []
    this.addedCandidates = []
    this.remoteDescription = null
    this.localDescription = null
    this.connectionState = "new"
    this.stats = new Map()
    this.closed = false
  }

  createDataChannel(label) {
    const channel = new FakeDataChannel(label)
    this.channels.push(channel)
    return channel
  }

  async createOffer() { return { type: "offer", sdp: "fake-offer" } }
  async createAnswer() { return { type: "answer", sdp: "fake-answer" } }
  async setLocalDescription(description) { this.localDescription = description }
  async setRemoteDescription(description) { this.remoteDescription = description }
  async addIceCandidate(candidate) { this.addedCandidates.push(candidate) }
  async getStats() { return this.stats }
  close() { this.closed = true }
}

globalThis.RTCPeerConnection = FakeRTCPeerConnection
globalThis.RTCSessionDescription = class { constructor(init) { Object.assign(this, init) } }
globalThis.RTCIceCandidate = class { constructor(init) { Object.assign(this, init) } }

function collect(peer, event) {
  const received = []
  peer.on(event, (data) => received.push(data))
  return received
}

// A stats report whose selected candidate pair has these candidate types.
function buildStats({ localType, remoteType }) {
  const map = new Map()
  map.set("transport-0", { type: "transport", selectedCandidatePairId: "pair-0" })
  map.set("pair-0", {
    type: "candidate-pair",
    state: "succeeded",
    nominated: true,
    localCandidateId: "local-0",
    remoteCandidateId: "remote-0"
  })
  map.set("local-0", { type: "local-candidate", candidateType: localType })
  map.set("remote-0", { type: "remote-candidate", candidateType: remoteType })
  return map
}

// ─── Tests ───

describe("detectConnectionType", () => {
  let peer

  beforeEach(() => {
    peer = new PeerConnection({ initiator: true })
  })

  async function typeFor(stats) {
    peer.pc.stats = stats
    return peer.detectConnectionType()
  }

  const cases = [
    ["host", "host", "direct"],
    ["srflx", "srflx", "direct"],
    ["prflx", "host", "direct"],
    ["relay", "host", "relay"],
    // A peer behind TURN can see its own candidate as srflx or host while the
    // remote side is relayed. Either side being relay must count.
    ["host", "relay", "relay"],
    ["srflx", "relay", "relay"],
    ["relay", "relay", "relay"]
  ]

  for (const [localType, remoteType, expected] of cases) {
    test(`local ${localType}, remote ${remoteType} → ${expected}`, async () => {
      assert.equal(await typeFor(buildStats({ localType, remoteType })), expected)
    })
  }

  test("no active pair → conservative relay fallback", async () => {
    assert.equal(await typeFor(new Map()), "relay")
  })

  test("selected pair missing from the report → relay", async () => {
    const stats = new Map([["transport-0", { type: "transport", selectedCandidatePairId: "gone" }]])
    assert.equal(await typeFor(stats), "relay")
  })

  test("falls back to the nominated candidate pair when transport has no selectedCandidatePairId", async () => {
    const stats = new Map()
    stats.set("pair-1", {
      type: "candidate-pair",
      state: "succeeded",
      nominated: true,
      id: "pair-1",
      localCandidateId: "local-1",
      remoteCandidateId: "remote-1"
    })
    stats.set("local-1", { type: "local-candidate", candidateType: "srflx" })
    stats.set("remote-1", { type: "remote-candidate", candidateType: "relay" })
    assert.equal(await typeFor(stats), "relay")
  })
})

describe("data channels", () => {
  test("the initiator opens a chat channel and a binary file channel", () => {
    const peer = new PeerConnection({ initiator: true, iceServers: [{ urls: "turn:example" }] })

    assert.deepEqual(peer.pc.config, { iceServers: [{ urls: "turn:example" }] })
    assert.deepEqual(peer.pc.channels.map((c) => c.label), ["nullroom", "nullroom-files"])
    assert.equal(peer.dataChannel.label, "nullroom")
    assert.equal(peer.fileChannel.label, "nullroom-files")
    assert.equal(peer.fileChannel.binaryType, "arraybuffer")
  })

  test("the responder takes the channels the initiator opens, by label", () => {
    const peer = new PeerConnection({ initiator: false })
    assert.equal(peer.pc.channels.length, 0)

    peer.pc.ondatachannel({ channel: new FakeDataChannel("nullroom-files") })
    peer.pc.ondatachannel({ channel: new FakeDataChannel("nullroom") })

    assert.equal(peer.dataChannel.label, "nullroom")
    assert.equal(peer.fileChannel.label, "nullroom-files")
    assert.equal(peer.fileChannel.binaryType, "arraybuffer")
  })

  test("channel events are re-emitted", () => {
    const peer = new PeerConnection({ initiator: true })
    const opened = collect(peer, "datachannel-open")
    const data = collect(peer, "data")
    const fileReady = collect(peer, "file-channel-ready")
    const fileData = collect(peer, "file-data")

    peer.dataChannel.onopen()
    peer.dataChannel.onmessage({ data: "hello" })
    peer.fileChannel.onopen()
    peer.fileChannel.onmessage({ data: new ArrayBuffer(4) })

    assert.equal(opened.length, 1)
    assert.deepEqual(data, ["hello"])
    assert.equal(fileReady.length, 1)
    assert.equal(fileData[0].byteLength, 4)
  })

  test("send and sendFile drop data until their channel is open", (t) => {
    t.mock.method(console, "warn", () => {})
    const peer = new PeerConnection({ initiator: true })

    peer.send("too early")
    peer.sendFile(new ArrayBuffer(1))
    assert.deepEqual(peer.dataChannel.sent, [])
    assert.deepEqual(peer.fileChannel.sent, [])

    peer.dataChannel.readyState = "open"
    peer.fileChannel.readyState = "open"
    peer.send("hello")
    peer.sendFile(new ArrayBuffer(2))
    assert.deepEqual(peer.dataChannel.sent, ["hello"])
    assert.equal(peer.fileChannel.sent[0].byteLength, 2)
  })

  test("destroy closes both channels and the connection", () => {
    const peer = new PeerConnection({ initiator: true })
    const { dataChannel, fileChannel, pc } = peer

    peer.destroy()

    assert.ok(dataChannel.closed)
    assert.ok(fileChannel.closed)
    assert.ok(pc.closed)
    assert.deepEqual(peer.listeners, {})
  })
})

describe("signaling", () => {
  test("createOffer sets the local description and emits it as a signal", async () => {
    const peer = new PeerConnection({ initiator: true })
    const signals = collect(peer, "signal")

    peer.createOffer()
    await new Promise((resolve) => setImmediate(resolve))

    assert.deepEqual(signals, [{ type: "offer", sdp: { type: "offer", sdp: "fake-offer" } }])
  })

  test("an offer is answered", async () => {
    const peer = new PeerConnection({ initiator: false })
    const signals = collect(peer, "signal")

    await peer.signal({ type: "offer", sdp: { type: "offer", sdp: "remote-offer" } })

    assert.equal(peer.pc.remoteDescription.sdp, "remote-offer")
    assert.deepEqual(signals, [{ type: "answer", sdp: { type: "answer", sdp: "fake-answer" } }])
  })

  test("candidates that arrive before the remote description are queued, then added", async () => {
    const peer = new PeerConnection({ initiator: true })

    await peer.signal({ type: "candidate", candidate: { candidate: "c1" } })
    await peer.signal({ type: "candidate", candidate: { candidate: "c2" } })
    assert.equal(peer.pc.addedCandidates.length, 0)

    await peer.signal({ type: "answer", sdp: { type: "answer", sdp: "remote-answer" } })
    assert.deepEqual(peer.pc.addedCandidates.map((c) => c.candidate), ["c1", "c2"])

    await peer.signal({ type: "candidate", candidate: { candidate: "c3" } })
    assert.deepEqual(peer.pc.addedCandidates.map((c) => c.candidate), ["c1", "c2", "c3"])
  })

  test("gathered ICE candidates are emitted as signals and their types tracked", () => {
    const peer = new PeerConnection({ initiator: true })
    const signals = collect(peer, "signal")

    peer.pc.onicecandidate({ candidate: { type: "host", candidate: "h" } })
    peer.pc.onicecandidate({ candidate: { type: "relay", candidate: "r" } })
    peer.pc.onicecandidate({ candidate: null })

    assert.equal(signals.length, 2)
    assert.equal(signals[1].type, "candidate")
    assert.deepEqual([...peer.getCandidateTypes()], ["HOST", "RELAY"])
  })

  test("signaling errors are emitted, not thrown", async (t) => {
    t.mock.method(console, "error", () => {})
    const peer = new PeerConnection({ initiator: false })
    const errors = collect(peer, "error")
    peer.pc.setRemoteDescription = async () => { throw new Error("bad sdp") }

    await peer.signal({ type: "offer", sdp: {} })

    assert.equal(errors[0].message, "bad sdp")
  })
})

describe("connection state", () => {
  test("connect fires only after confirmReady (the PQ upgrade), not when WebRTC connects", () => {
    const peer = new PeerConnection({ initiator: true })
    const connects = collect(peer, "connect")

    peer.pc.connectionState = "connected"
    peer.pc.onconnectionstatechange()
    assert.equal(connects.length, 0)

    peer.confirmReady()
    assert.equal(connects.length, 1)

    // A later reconnect re-emits connect once the peer is confirmed.
    peer.pc.onconnectionstatechange()
    assert.equal(connects.length, 2)
  })

  test("a failed connection emits connection-failed and close", () => {
    const peer = new PeerConnection({ initiator: true })
    const failed = collect(peer, "connection-failed")
    const closed = collect(peer, "close")

    peer.pc.connectionState = "failed"
    peer.pc.onconnectionstatechange()

    assert.equal(failed.length, 1)
    assert.equal(closed.length, 1)
  })

  test("closing the data channel emits close", () => {
    const peer = new PeerConnection({ initiator: true })
    const closed = collect(peer, "close")

    peer.dataChannel.onclose()

    assert.equal(closed.length, 1)
  })
})
