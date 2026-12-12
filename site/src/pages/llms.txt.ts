import type { APIRoute } from 'astro'
import { copy, FEATURE_IDS } from '../i18n'
import { absolute, dmg, gh } from '../site'

// https://llmstxt.org: a plain summary of the site for AI search and assistants, written from the page copy so it
// never drifts from what the page says.
export const GET: APIRoute = ({ site }) => {
  const t = copy.en
  const features = FEATURE_IDS.map((id) => {
    const f = t.features[id]
    return `- ${f.title.join(' ')} ${f.text}`
  })
  const faq = t.faq.items.map(({ q, a }) => `### ${q}\n\n${a}`)
  const body = `# Wavi

> ${t.meta.description}

${t.hero.sub}

## Features

${features.join('\n')}

## Questions

${faq.join('\n\n')}

## Links

- [Website](${absolute('', site)})
- [Website in Chinese](${absolute('zh/', site)})
- [Source code on GitHub](${gh()})
- [Download for Apple silicon Macs](${dmg('arm64')})
- [Download for Intel Macs](${dmg('x64')})
- [Releases](${gh('/releases')})
`
  return new Response(body, { headers: { 'Content-Type': 'text/plain; charset=utf-8' } })
}
