#!/usr/bin/env node
// The native app's Sparkle feed (PRD §6.21). mac/release.sh writes appcast-item.json next to the zip it signed:
//   { "version", "shortVersion", "length", "edSignature", "minimumSystemVersion", "bundleIdentifier", "feedUrl",
//     "file" }
//
//   node scripts/mac-appcast.mjs verify --item <json> --archive <zip> --public-key <base64> [--tag mac-v<version>]
//     Checks the item against the zip itself before it reaches a feed: the EdDSA signature against the app's
//     SUPublicEDKey (another key would publish an update no installed copy accepts), the length, the file name, the
//     app's CFBundleVersion / CFBundleShortVersionString / CFBundleIdentifier read out of the zip (unzip and plutil,
//     so macOS), and the tag.
//   node scripts/mac-appcast.mjs feed --item <json> --url <zip url> --out <feed.xml> [--previous <feed.xml>]
//     [--notes-url <url>] [--keep 10] [--date <RFC 2822 date>]
//     The previous feed with this release's item on top. An item of the same sparkle:version is replaced (two items
//     for one version make Sparkle report a bad signature; Ghostty drops them the same way) and only the newest
//     `keep` stay. The feed comes out unsigned: `sign_update` then embeds the signature (SURequireSignedFeed), so the
//     previous feed's signature comment is not carried over.
import { execFileSync } from 'node:child_process'
import { createPublicKey, verify } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { basename, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'

const SPARKLE_NS = 'http://www.andymatuschak.org/xml-namespaces/sparkle'

/** @param {string} text */
const escape = (text) =>
  text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

/**
 * One release's <item>.
 * @param {{ version: string, shortVersion: string, length: number, edSignature: string,
 *   minimumSystemVersion: string, url: string, date: string, notesUrl?: string }} release
 */
export function appcastItem(release) {
  for (const key of ['version', 'shortVersion', 'edSignature', 'minimumSystemVersion', 'url', 'date']) {
    const value = release[/** @type {keyof typeof release} */ (key)]
    if (typeof value !== 'string' || value === '') throw new Error(`appcast item: ${key} is missing`)
  }
  if (!/^\d+$/.test(release.version)) throw new Error(`appcast item: version ${release.version} is not a build number`)
  if (!Number.isInteger(release.length) || release.length <= 0) throw new Error('appcast item: length is missing')
  const lines = [
    '    <item>',
    `      <title>${escape(release.shortVersion)}</title>`,
    `      <pubDate>${escape(release.date)}</pubDate>`,
    `      <sparkle:version>${escape(release.version)}</sparkle:version>`,
    `      <sparkle:shortVersionString>${escape(release.shortVersion)}</sparkle:shortVersionString>`,
    `      <sparkle:minimumSystemVersion>${escape(release.minimumSystemVersion)}</sparkle:minimumSystemVersion>`
  ]
  if (release.notesUrl) {
    lines.push(`      <sparkle:fullReleaseNotesLink>${escape(release.notesUrl)}</sparkle:fullReleaseNotesLink>`)
  }
  lines.push(
    `      <enclosure url="${escape(release.url)}" length="${release.length}" type="application/octet-stream"` +
      ` sparkle:edSignature="${escape(release.edSignature)}"/>`,
    '    </item>'
  )
  return lines.join('\n')
}

/**
 * The <item> blocks of a feed this script wrote, newest first, each with its sparkle:version.
 * @param {string} feed
 * @returns {{ version: string, xml: string }[]}
 */
export function feedItems(feed) {
  return [...feed.matchAll(/^ *<item>[\s\S]*?<\/item>/gm)].map((match) => {
    const version = /<sparkle:version>([^<]*)<\/sparkle:version>/.exec(match[0])?.[1]
    if (!version) throw new Error('previous feed: an item without sparkle:version')
    return { version, xml: match[0] }
  })
}

/**
 * The whole feed: `item` first, then the previous feed's items without its version, at most `keep` in all.
 * @param {{ item: string, version: string, bundleId: string, previous?: string, keep?: number }} options
 */
export function buildAppcast({ item, version, bundleId, previous = '', keep = 10 }) {
  if (!bundleId) throw new Error('appcast: bundle id is missing')
  const older = feedItems(previous).filter((old) => old.version !== version)
  const items = [item, ...older.map((old) => old.xml)].slice(0, keep)
  return [
    '<?xml version="1.0" encoding="utf-8"?>',
    `<rss version="2.0" xmlns:sparkle="${SPARKLE_NS}">`,
    '  <channel>',
    '    <title>Wavi Preview</title>',
    `    <sparkle:bundleIdentifier>${escape(bundleId)}</sparkle:bundleIdentifier>`,
    ...items,
    '  </channel>',
    '</rss>',
    ''
  ].join('\n')
}

/**
 * Whether `signature` (base64, `sign_update`'s sparkle:edSignature) is the Ed25519 signature of `data` by the key
 * whose raw 32 bytes `publicKey` holds in base64 (Info.plist's SUPublicEDKey).
 * @param {Buffer} data @param {string} signature @param {string} publicKey
 */
export function edSignatureMatches(data, signature, publicKey) {
  const raw = Buffer.from(publicKey, 'base64')
  if (raw.length !== 32) throw new Error('public key: not a base64 Ed25519 key (32 bytes)')
  // The DER SubjectPublicKeyInfo of an Ed25519 key is this fixed prefix and the 32 raw bytes.
  const key = createPublicKey({
    key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), raw]),
    format: 'der',
    type: 'spki'
  })
  return verify(null, data, key, Buffer.from(signature, 'base64'))
}

/**
 * The Info.plist keys of the one app at the top of a zip.
 * @param {string} archive
 * @returns {{ CFBundleVersion: string, CFBundleShortVersionString: string, CFBundleIdentifier: string }}
 */
export function zipAppInfo(archive) {
  const entries = execFileSync('unzip', ['-Z1', archive], { encoding: 'utf8', maxBuffer: 64 << 20 }).split('\n')
  const plists = entries.filter((entry) => /^[^/]+\.app\/Contents\/Info\.plist$/.test(entry))
  if (plists.length !== 1) throw new Error(`${archive}: ${plists.length} apps' Contents/Info.plist, expected one`)
  const plist = execFileSync('unzip', ['-p', archive, /** @type {string} */ (plists[0])], { maxBuffer: 16 << 20 })
  /** @param {string} key */
  const value = (key) => {
    try {
      return execFileSync('plutil', ['-extract', key, 'raw', '-o', '-', '-'], { input: plist, encoding: 'utf8' }).trim()
    } catch {
      return ''
    }
  }
  return {
    CFBundleVersion: value('CFBundleVersion'),
    CFBundleShortVersionString: value('CFBundleShortVersionString'),
    CFBundleIdentifier: value('CFBundleIdentifier')
  }
}

/**
 * What in appcast-item.json does not match the zip it describes (empty when everything does).
 * @param {{ item: { version: string, shortVersion: string, length: number, edSignature: string,
 *   bundleIdentifier: string, file: string }, archive: string, publicKey: string, tag?: string }} release
 */
export function releaseMismatches({ item, archive, publicKey, tag }) {
  const problems = []
  const data = readFileSync(archive)
  if (!edSignatureMatches(data, item.edSignature, publicKey)) {
    problems.push('edSignature: not the signature of this zip by the public key')
  }
  if (item.length !== data.length) problems.push(`length: ${item.length}, the zip has ${data.length} bytes`)
  if (item.file !== basename(archive)) problems.push(`file: ${item.file}, the zip is ${basename(archive)}`)
  if (tag !== undefined && tag !== `mac-v${item.shortVersion}`) {
    problems.push(`shortVersion: ${item.shortVersion}, the tag is ${tag}`)
  }
  const info = zipAppInfo(archive)
  if (item.version !== info.CFBundleVersion) {
    problems.push(`version: ${item.version}, the app's CFBundleVersion is ${info.CFBundleVersion}`)
  }
  if (item.shortVersion !== info.CFBundleShortVersionString) {
    problems.push(`shortVersion: ${item.shortVersion}, the app's CFBundleShortVersionString is ${info.CFBundleShortVersionString}`)
  }
  if (item.bundleIdentifier !== info.CFBundleIdentifier) {
    problems.push(`bundleIdentifier: ${item.bundleIdentifier}, the app's CFBundleIdentifier is ${info.CFBundleIdentifier}`)
  }
  return problems
}

function main() {
  const [command, ...args] = process.argv.slice(2)
  const { values } = parseArgs({
    args,
    options: {
      item: { type: 'string' },
      archive: { type: 'string' },
      'public-key': { type: 'string' },
      tag: { type: 'string' },
      url: { type: 'string' },
      out: { type: 'string' },
      previous: { type: 'string' },
      'notes-url': { type: 'string' },
      keep: { type: 'string', default: '10' },
      date: { type: 'string' }
    }
  })
  if (!values.item) throw new Error('--item <appcast-item.json> is required')
  const release = JSON.parse(readFileSync(values.item, 'utf8'))
  if (command === 'verify') {
    if (!values.archive || !values['public-key']) throw new Error('usage: verify --item --archive --public-key [--tag]')
    const problems = releaseMismatches({
      item: release,
      archive: values.archive,
      publicKey: values['public-key'],
      tag: values.tag
    })
    if (problems.length > 0) {
      throw new Error(`${values.item} does not match ${values.archive}:\n  ${problems.join('\n  ')}`)
    }
    console.log(
      `${values.archive}: signature, length, file name, version ${release.shortVersion} (${release.version}), ` +
        `bundle id ${release.bundleIdentifier}${values.tag ? ` and tag ${values.tag}` : ''} match`
    )
  } else if (command === 'feed') {
    if (!values.url || !values.out) throw new Error('usage: feed --item --url --out')
    const item = appcastItem({
      ...release,
      url: values.url,
      notesUrl: values['notes-url'],
      date: values.date ?? new Date().toUTCString()
    })
    const previous = values.previous ? readFileSync(values.previous, 'utf8') : ''
    const feed = buildAppcast({
      item,
      version: release.version,
      bundleId: release.bundleIdentifier,
      previous,
      keep: Number(values.keep)
    })
    writeFileSync(values.out, feed)
    console.log(`${values.out}: ${feedItems(feed).length} item(s), newest ${release.shortVersion} (${release.version})`)
  } else {
    throw new Error('usage: mac-appcast.mjs verify|feed …')
  }
}

// Run as a script, not imported by its test (the checkout's path is not ASCII, so compare paths, not URLs).
if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  try {
    main()
  } catch (error) {
    console.error(`mac-appcast: ${error instanceof Error ? error.message : error}`)
    process.exit(1)
  }
}
