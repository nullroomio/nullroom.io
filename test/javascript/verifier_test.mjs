/**
 * Unit tests for the integrity verifier (utils/verifier.js), which compares the
 * page's importmap against the Propshaft manifest embedded at render time.
 *
 * Run: node --import ./test/javascript/support/setup.mjs --test test/javascript/verifier_test.mjs
 */

import { strict as assert } from "node:assert"
import { test, describe, afterEach } from "node:test"

import { runIntegrityCheck } from "utils/verifier"

const originalDocument = globalThis.document

// The parts of the page runIntegrityCheck reads: the #integrity-manifest
// script, the importmap script and <html data-commit-sha>.
function renderPage({ manifest, importmap, sha } = {}) {
  globalThis.document = {
    documentElement: { dataset: sha ? { commitSha: sha } : {} },
    getElementById(id) {
      if (id !== "integrity-manifest" || manifest === undefined) return null
      return { textContent: JSON.stringify(manifest) }
    },
    querySelector(selector) {
      if (selector !== 'script[type="importmap"]' || importmap === undefined) return null
      return { textContent: JSON.stringify(importmap) }
    }
  }
}

afterEach(() => {
  globalThis.document = originalDocument
})

// ─── Tests ──────────────────────────────────────────────────────────────────

describe("runIntegrityCheck", () => {
  test("is consistent when every import matches the manifest", () => {
    renderPage({
      sha: "a".repeat(40),
      manifest: {
        "application.js": { digested_path: "application-abc123.js", integrity: null },
        "controllers/room_controller.js": { digested_path: "controllers/room_controller-def456.js", integrity: null },
        "mlkem.js": { digested_path: "mlkem-789abc.js", integrity: null }
      },
      importmap: {
        imports: {
          "application": "/assets/application-abc123.js",
          "controllers/room_controller": "/assets/controllers/room_controller-def456.js",
          "mlkem": "/assets/mlkem-789abc.js"
        }
      }
    })

    assert.deepEqual(runIntegrityCheck(), { isConsistent: true, matches: 3, total: 3, sha: "a".repeat(40) })
  })

  test("detects an import whose digest differs", () => {
    renderPage({
      manifest: { "application.js": { digested_path: "application-abc123.js" } },
      importmap: { imports: { "application": "/assets/application-TAMPERED.js" } }
    })

    const result = runIntegrityCheck()

    assert.equal(result.isConsistent, false)
    assert.equal(result.matches, 0)
    assert.equal(result.total, 1)
  })

  test("detects an import that isn't in the manifest at all", () => {
    renderPage({
      manifest: { "application.js": { digested_path: "application-abc123.js" } },
      importmap: {
        imports: {
          "application": "/assets/application-abc123.js",
          "injected": "https://evil.example/injected.js"
        }
      }
    })

    const result = runIntegrityCheck()

    assert.equal(result.isConsistent, false)
    assert.equal(result.matches, 1)
    assert.equal(result.total, 2)
  })

  test("counts partial matches", () => {
    renderPage({
      manifest: {
        "application.js": { digested_path: "application-abc123.js" },
        "mlkem.js": { digested_path: "mlkem-789abc.js" }
      },
      importmap: {
        imports: {
          "application": "/assets/application-abc123.js",
          "mlkem": "/assets/mlkem-WRONG.js"
        }
      }
    })

    const result = runIntegrityCheck()

    assert.equal(result.isConsistent, false)
    assert.equal(result.matches, 1)
    assert.equal(result.total, 2)
  })

  test("reports missing elements when the manifest is absent", () => {
    renderPage({ importmap: { imports: { "application": "/assets/application-abc123.js" } } })

    assert.deepEqual(runIntegrityCheck(), {
      isConsistent: false, matches: 0, total: 0, sha: "dev", error: "missing-elements"
    })
  })

  test("reports missing elements when the importmap is absent", () => {
    renderPage({ manifest: { "application.js": { digested_path: "application-abc123.js" } } })

    const result = runIntegrityCheck()

    assert.equal(result.isConsistent, false)
    assert.equal(result.error, "missing-elements")
  })

  test("is consistent with an empty manifest and no imports", () => {
    renderPage({ manifest: {}, importmap: { imports: {} } })

    assert.deepEqual(runIntegrityCheck(), { isConsistent: true, matches: 0, total: 0, sha: "dev" })
  })

  test("treats an importmap without imports as empty", () => {
    renderPage({ manifest: {}, importmap: {} })

    assert.equal(runIntegrityCheck().total, 0)
  })

  test("strips the /assets/ prefix for nested paths", () => {
    renderPage({
      manifest: {
        "controllers/landing_controller.js": { digested_path: "controllers/landing_controller-1e9a8ad2.js" }
      },
      importmap: {
        imports: { "controllers/landing_controller": "/assets/controllers/landing_controller-1e9a8ad2.js" }
      }
    })

    const result = runIntegrityCheck()

    assert.equal(result.isConsistent, true)
    assert.equal(result.matches, 1)
  })
})
