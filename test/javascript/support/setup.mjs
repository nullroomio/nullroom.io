// Loaded with `node --import` before the JS tests, so they can import the real
// app modules. It does two things:
//
// 1. Resolves the importmap's bare specifiers ("modules/encryption", "mlkem",
//    ...) to files, the way the browser does, by reading config/importmap.rb.
// 2. Gives Node the few browser globals the modules touch when they load.

import { existsSync, readFileSync } from "node:fs"
import { registerHooks } from "node:module"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../../..")
// Where importmap-rails finds the app's own files. Pins to files in gems
// (Turbo, Stimulus, ActionCable) aren't here, and nothing under test imports them.
const ASSET_DIRS = ["app/javascript", "vendor/javascript"].map((dir) => join(ROOT, dir))

function findAsset(file) {
  for (const dir of ASSET_DIRS) {
    const path = join(dir, file)
    if (existsSync(path)) return path
  }
  return null
}

function readImportmap() {
  const pins = new Map()
  const prefixes = []
  const source = readFileSync(join(ROOT, "config/importmap.rb"), "utf8")

  for (const line of source.split("\n")) {
    const pin = line.match(/^\s*pin\s+"([^"]+)"(?:.*\bto:\s*"([^"]+)")?/)
    if (pin) {
      const [, name, to] = pin
      const path = findAsset(to || `${name}.js`)
      if (path) pins.set(name, path)
      continue
    }

    const pinAll = line.match(/^\s*pin_all_from\s+"([^"]+)"(?:.*\bunder:\s*"([^"]+)")?/)
    if (pinAll) {
      const [, dir, under] = pinAll
      prefixes.push({ prefix: `${under || dir}/`, dir: join(ROOT, dir) })
    }
  }

  return { pins, prefixes }
}

const { pins, prefixes } = readImportmap()

function lookup(specifier) {
  if (pins.has(specifier)) return pins.get(specifier)

  for (const { prefix, dir } of prefixes) {
    if (specifier.startsWith(prefix)) {
      const path = join(dir, `${specifier.slice(prefix.length)}.js`)
      if (existsSync(path)) return path
    }
  }
  return null
}

registerHooks({
  resolve(specifier, context, nextResolve) {
    const path = lookup(specifier)
    if (path) return { url: pathToFileURL(path).href, format: "module", shortCircuit: true }
    return nextResolve(specifier, context)
  }
})

// modules/dev_logger reads document.documentElement.dataset.env when it loads.
// No env here, so devLog stays quiet. A test that needs a different document
// (utils/verifier) swaps globalThis.document for its own.
globalThis.window ??= globalThis
globalThis.document ??= { documentElement: { dataset: {} } }
