import { execFileSync } from 'node:child_process'
import { generateKeyPairSync, sign } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { appcastItem, buildAppcast, edSignatureMatches, feedItems } from './mac-appcast.mjs'

const release = (version: string, shortVersion = `0.1.${version}`) => ({
  version,
  shortVersion,
  length: 1234,
  edSignature: `sig${version}==`,
  minimumSystemVersion: '26.0',
  url: `https://github.com/o/r/releases/download/mac-v${shortVersion}/Wavi-Preview-${shortVersion}.zip`,
  date: 'Wed, 16 Dec 2026 10:00:00 GMT'
})

const feedOf = (versions: string[], previous = '') =>
  versions.reduce(
    (feed, version) => buildAppcast({ item: appcastItem(release(version)), version, bundleId: 'app.wavi.mac.dev', previous: feed }),
    previous
  )

describe('mac-appcast', () => {
  it('writes one item with the enclosure Sparkle verifies', () => {
    const feed = feedOf(['10'])
    expect(feed).toContain('<sparkle:bundleIdentifier>app.wavi.mac.dev</sparkle:bundleIdentifier>')
    expect(feed).toContain('<sparkle:version>10</sparkle:version>')
    expect(feed).toContain('<sparkle:shortVersionString>0.1.10</sparkle:shortVersionString>')
    expect(feed).toContain('<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>')
    expect(feed).toContain(
      '<enclosure url="https://github.com/o/r/releases/download/mac-v0.1.10/Wavi-Preview-0.1.10.zip" length="1234"' +
        ' type="application/octet-stream" sparkle:edSignature="sig10=="/>'
    )
  })

  it('puts the new release first and keeps the older ones', () => {
    expect(feedItems(feedOf(['10', '11', '12'])).map((item: { version: string }) => item.version)).toEqual(['12', '11', '10'])
  })

  it('replaces an item of the same version instead of listing it twice', () => {
    const first = feedOf(['10', '11'])
    const again = buildAppcast({
      item: appcastItem({ ...release('11'), edSignature: 'rebuilt==' }),
      version: '11',
      bundleId: 'app.wavi.mac.dev',
      previous: first
    })
    const items = feedItems(again)
    expect(items.map((item: { version: string }) => item.version)).toEqual(['11', '10'])
    expect(again).toContain('sparkle:edSignature="rebuilt=="')
    expect(again).not.toContain('sparkle:edSignature="sig11=="')
  })

  it('keeps only the newest items', () => {
    const versions = Array.from({ length: 12 }, (_, i) => String(i + 1))
    expect(feedItems(feedOf(versions)).map((item: { version: string }) => item.version)).toEqual(
      ['12', '11', '10', '9', '8', '7', '6', '5', '4', '3']
    )
  })

  it("drops the previous feed's signature, which no longer matches", () => {
    const signed = `${feedOf(['10'])}<!-- sparkle-signatures:\nedSignature: abc\nlength: 99\n-->\n`
    expect(feedOf(['11'], signed)).not.toContain('sparkle-signatures')
  })

  it('reads a feed as sign_update rewrote it (its warning, its signature, expanded elements)', () => {
    // The shape `sign_update` 2.11.0 leaves (mac/release.sh --dry-run, 2026-12-16).
    const signed = [
      '<?xml version="1.0" encoding="utf-8" standalone="yes"?><!-- sparkle-sign-warning:',
      'IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires re-signing this file with generate_appcast or sign_update! The signed signature will be embedded at the end of this file.',
      '--><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">',
      '  <channel>',
      '    <title>Wavi Preview</title>',
      '    <sparkle:bundleIdentifier>app.wavi.mac.dev</sparkle:bundleIdentifier>',
      '    <item>',
      '      <title>0.1.0</title>',
      '      <sparkle:version>2331</sparkle:version>',
      '      <enclosure url="https://x/Wavi-Preview-0.1.0.zip" length="28076069" type="application/octet-stream" sparkle:edSignature="YA7D=="></enclosure>',
      '    </item>',
      '  </channel>',
      '</rss><!-- sparkle-signatures:',
      'edSignature: QoTg==',
      'length: 1054',
      '-->',
      ''
    ].join('\n')
    const feed = buildAppcast({ item: appcastItem(release('2340')), version: '2340', bundleId: 'app.wavi.mac.dev', previous: signed })
    expect(feedItems(feed).map((item: { version: string }) => item.version)).toEqual(['2340', '2331'])
    expect(feed).toContain('sparkle:edSignature="YA7D=="></enclosure>')
    expect(feed).not.toMatch(/sparkle-sign-warning|sparkle-signatures/)
  })

  it('escapes text and attributes', () => {
    const item = appcastItem({ ...release('10'), url: 'https://x/a?b=1&c="2"', notesUrl: 'https://x/<n>' })
    expect(item).toContain('url="https://x/a?b=1&amp;c=&quot;2&quot;"')
    expect(item).toContain('<sparkle:fullReleaseNotesLink>https://x/&lt;n&gt;</sparkle:fullReleaseNotesLink>')
  })

  it('refuses an item Sparkle could not install', () => {
    expect(() => appcastItem({ ...release('10'), edSignature: '' })).toThrow(/edSignature/)
    expect(() => appcastItem({ ...release('10'), length: 0 })).toThrow(/length/)
    expect(() => appcastItem({ ...release('1.2'), version: '1.2' })).toThrow(/build number/)
  })

  it('checks an EdDSA signature against the raw public key', () => {
    const { publicKey, privateKey } = generateKeyPairSync('ed25519')
    const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x as string, 'base64url').toString('base64')
    const data = Buffer.from('the archive')
    const signature = sign(null, data, privateKey).toString('base64')
    expect(edSignatureMatches(data, signature, raw)).toBe(true)
    expect(edSignatureMatches(Buffer.from('another archive'), signature, raw)).toBe(false)
    const other = generateKeyPairSync('ed25519').publicKey.export({ format: 'jwk' }).x as string
    expect(edSignatureMatches(data, signature, Buffer.from(other, 'base64url').toString('base64'))).toBe(false)
    expect(() => edSignatureMatches(data, signature, 'c2hvcnQ=')).toThrow(/32 bytes/)
  })

  describe('as a script', () => {
    let dir = ''
    afterEach(() => rmSync(dir, { recursive: true, force: true }))

    const run = (...args: string[]) =>
      execFileSync(process.execPath, [join(__dirname, 'mac-appcast.mjs'), ...args], { stdio: 'pipe' }).toString()

    it('writes the new feed from the item json and the previous feed', () => {
      dir = mkdtempSync(join(tmpdir(), 'mac-appcast-'))
      const previous = join(dir, 'previous.xml')
      writeFileSync(previous, feedOf(['10']))
      const { url: _url, date: _date, ...item } = release('11')
      writeFileSync(join(dir, 'item.json'), JSON.stringify({ ...item, bundleIdentifier: 'app.wavi.mac.dev' }))
      const out = join(dir, 'preview.xml')
      run('feed', '--item', join(dir, 'item.json'), '--url', 'https://example.invalid/Wavi-Preview-0.1.11.zip',
        '--previous', previous, '--out', out)
      const feed = readFileSync(out, 'utf8')
      expect(feedItems(feed).map((entry: { version: string }) => entry.version)).toEqual(['11', '10'])
      expect(feed).toContain('url="https://example.invalid/Wavi-Preview-0.1.11.zip"')
      expect(feed).toContain('<sparkle:bundleIdentifier>app.wavi.mac.dev</sparkle:bundleIdentifier>')
    })

    it('verifies the archive against the public key and fails on another key', () => {
      dir = mkdtempSync(join(tmpdir(), 'mac-appcast-'))
      const { publicKey, privateKey } = generateKeyPairSync('ed25519')
      const raw = (key: typeof publicKey) =>
        Buffer.from(key.export({ format: 'jwk' }).x as string, 'base64url').toString('base64')
      const archive = join(dir, 'Wavi-Preview-0.1.11.zip')
      writeFileSync(archive, 'zip bytes')
      const { url: _url, date: _date, ...item } = release('11')
      const edSignature = sign(null, readFileSync(archive), privateKey).toString('base64')
      writeFileSync(join(dir, 'item.json'), JSON.stringify({ ...item, edSignature }))
      expect(run('verify', '--item', join(dir, 'item.json'), '--archive', archive, '--public-key', raw(publicKey)))
        .toContain('matches')
      expect(() => run('verify', '--item', join(dir, 'item.json'), '--archive', archive,
        '--public-key', raw(generateKeyPairSync('ed25519').publicKey))).toThrow(/does not match/)
    })
  })
})
