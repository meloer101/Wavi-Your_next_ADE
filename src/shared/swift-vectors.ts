// Helpers of the `*.vectors.test.ts` files that write input → output JSON for the native app's Swift port to replay
// (PRD §6.21, mac/WaviPackage/Tests/WaviKitTests/Vectors/). Test-only.

/** Runs of 1000 or more of one UTF-16 unit. */
const RUN = /([^])\1{999,}/g

/**
 * Every string with its runs of 1000 or more of one UTF-16 unit stored as `⟦<count>×<unit>⟧`, so the length-limit cases
 * stay small on disk; the Swift replay expands them before use.
 */
export function packRuns(value: unknown): unknown {
  if (typeof value === 'string') {
    if (value.includes('⟦')) throw new Error(`a vector string contains the run marker ⟦: ${value.slice(0, 80)}`)
    return value.replace(RUN, (run: string, unit: string) => `⟦${run.length}×${unit}⟧`)
  }
  if (Array.isArray(value)) return value.map(packRuns)
  if (typeof value === 'object' && value !== null) return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, packRuns(v)]))
  return value
}

/** A UTF-16 surrogate without its other half. */
const LONE_SURROGATE = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g

/** Whether any string in `value` holds a lone surrogate (a cut that landed inside a pair). */
export function hasLoneSurrogate(value: unknown): boolean {
  if (typeof value === 'string') return new RegExp(LONE_SURROGATE.source).test(value)
  if (Array.isArray(value)) return value.some(hasLoneSurrogate)
  if (typeof value === 'object' && value !== null) return Object.values(value).some(hasLoneSurrogate)
  return false
}

/**
 * `value` as Swift holds it: a Swift String cannot keep a lone surrogate, so each one is U+FFFD there (also what
 * `String.prototype.toWellFormed` gives). The vectors of a cut inside a pair pin this Swift result.
 */
export function swiftStrings(value: unknown): unknown {
  if (typeof value === 'string') return value.replace(LONE_SURROGATE, '�')
  if (Array.isArray(value)) return value.map(swiftStrings)
  if (typeof value === 'object' && value !== null) return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, swiftStrings(v)]))
  return value
}

/** JSON with every object's keys sorted: two cases that differ only in key order give the same text. */
function sortedJson(value: unknown): string {
  return JSON.stringify(value, (_key, v: unknown) =>
    typeof v === 'object' && v !== null && !Array.isArray(v) ? Object.fromEntries(Object.entries(v).sort(([a], [b]) => (a < b ? -1 : 1))) : v
  )
}

/** `value` with repeated cases (the same JSON, key order aside) dropped from each top-level array, first one kept. */
export function withoutRepeatedCases<T extends Record<string, unknown>>(value: T): T {
  const unique = (cases: unknown[]) => {
    const seen = new Set<string>()
    return cases.filter((item) => {
      const key = sortedJson(item)
      if (seen.has(key)) return false
      seen.add(key)
      return true
    })
  }
  return Object.fromEntries(Object.entries(value).map(([key, v]) => [key, Array.isArray(v) ? unique(v) : v])) as T
}
