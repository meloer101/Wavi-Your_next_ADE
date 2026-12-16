import { execFileSync } from 'node:child_process'
import { generateKeyPairSync, sign } from 'node:crypto'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { appcastItem, buildAppcast, edSignatureMatches, feedItems, releaseMismatches } from './mac-appcast.mjs'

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

    // ditto, unzip and plutil: macOS.
    it.skipIf(process.platform !== 'darwin')('verifies an archive and names every mismatch', () => {
      dir = mkdtempSync(join(tmpdir(), 'mac-appcast-'))
      const fixture = releaseFixture(dir)
      const args = ['verify', '--item', fixture.itemPath, '--archive', fixture.archive, '--public-key', fixture.publicKey]
      expect(run(...args, '--tag', 'mac-v0.1.0')).toContain('match')
      writeFileSync(fixture.itemPath, JSON.stringify({ ...fixture.item, version: '2330', length: 1 }))
      expect(() => run(...args)).toThrow(/version: 2330[\s\S]*length: 1|length: 1[\s\S]*version: 2330/)
    })
  })

  // The zip is made the way mac/release.sh makes it (ditto), and read the way the feed workflow reads it.
  describe.skipIf(process.platform !== 'darwin')('the item against its zip', () => {
    let dir = ''
    afterEach(() => rmSync(dir, { recursive: true, force: true }))
    const mismatches = (change: (fixture: ReturnType<typeof releaseFixture>) => Record<string, unknown>) => {
      dir = mkdtempSync(join(tmpdir(), 'mac-appcast-'))
      const fixture = releaseFixture(dir)
      const { item, archive, publicKey, tag } = { ...fixture, tag: 'mac-v0.1.0', ...change(fixture) }
      return releaseMismatches({ item, archive, publicKey, tag }) as string[]
    }

    it('finds nothing when the item describes the zip', () => {
      expect(mismatches(() => ({}))).toEqual([])
    })

    it('finds a signature by another key', () => {
      const other = generateKeyPairSync('ed25519').publicKey.export({ format: 'jwk' }).x as string
      expect(mismatches(() => ({ publicKey: Buffer.from(other, 'base64url').toString('base64') }))).toEqual([
        'edSignature: not the signature of this zip by the public key'
      ])
    })

    it('finds a wrong length', () => {
      expect(mismatches((f) => ({ item: { ...f.item, length: f.item.length + 1 } }))).toEqual([
        expect.stringMatching(/^length: \d+, the zip has \d+ bytes$/)
      ])
    })

    it("finds a build number that is not the app's", () => {
      expect(mismatches((f) => ({ item: { ...f.item, version: '2330' } }))).toEqual([
        "version: 2330, the app's CFBundleVersion is 2331"
      ])
    })

    it("finds a bundle id that is not the app's", () => {
      expect(mismatches((f) => ({ item: { ...f.item, bundleIdentifier: 'app.wavi.mac.dryrun' } }))).toEqual([
        "bundleIdentifier: app.wavi.mac.dryrun, the app's CFBundleIdentifier is app.wavi.mac.dev"
      ])
    })

    it("finds a file name that is not the asset's", () => {
      expect(mismatches((f) => ({ item: { ...f.item, file: 'Wavi-Preview-0.1.1.zip' } }))).toEqual([
        'file: Wavi-Preview-0.1.1.zip, the zip is Wavi-Preview-0.1.0.zip'
      ])
    })

    it('finds a version that is not the tag', () => {
      expect(mismatches(() => ({ tag: 'mac-v0.1.1' }))).toEqual(['shortVersion: 0.1.0, the tag is mac-v0.1.1'])
    })

    it("finds a version that is not the app's", () => {
      expect(mismatches((f) => ({ item: { ...f.item, shortVersion: '0.1.1' }, tag: 'mac-v0.1.1' }))).toEqual([
        "shortVersion: 0.1.1, the app's CFBundleShortVersionString is 0.1.0"
      ])
    })
  })
})

/** A signed zip of "Wavi Preview.app" (build 2331, 0.1.0, app.wavi.mac.dev) and the item that describes it. */
function releaseFixture(dir: string) {
  const contents = join(dir, 'Wavi Preview.app', 'Contents')
  mkdirSync(contents, { recursive: true })
  writeFileSync(
    join(contents, 'Info.plist'),
    [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
      '<plist version="1.0"><dict>',
      '<key>CFBundleIdentifier</key><string>app.wavi.mac.dev</string>',
      '<key>CFBundleShortVersionString</key><string>0.1.0</string>',
      '<key>CFBundleVersion</key><string>2331</string>',
      '</dict></plist>'
    ].join('\n')
  )
  const archive = join(dir, 'Wavi-Preview-0.1.0.zip')
  execFileSync('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', join(dir, 'Wavi Preview.app'), archive])
  const { publicKey, privateKey } = generateKeyPairSync('ed25519')
  const item = {
    version: '2331',
    shortVersion: '0.1.0',
    length: statSync(archive).size,
    edSignature: sign(null, readFileSync(archive), privateKey).toString('base64'),
    minimumSystemVersion: '26.0',
    bundleIdentifier: 'app.wavi.mac.dev',
    feedUrl: 'https://wavi.autos/appcast/preview.xml',
    file: 'Wavi-Preview-0.1.0.zip'
  }
  const itemPath = join(dir, 'appcast-item.json')
  writeFileSync(itemPath, JSON.stringify(item))
  const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x as string, 'base64url').toString('base64')
  return { archive, item, itemPath, publicKey: raw }
}
