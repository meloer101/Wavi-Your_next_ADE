// The JavaScript the built-in browser runs in its pages (PRD F17 v1.299 / v1.301). WebKit has no DevTools protocol for
// an app, so what Electron asks the page's debugger (src/main/browser/cdp.ts, agent.ts, annotate.ts) is answered by
// scripts: `recorder` (the page's own world, from the document's start: console entries, uncaught errors and requests,
// posted to the `waviPage` handler; the page can post there too, which only adds to its own record, and everything it
// posts is page text), `snapshot` / `box` / `focusAndType` (Wavi's own content world, so the page cannot see or
// change the refs), and `elementAt` (the page's world: React's fiber keys exist only there).
import WebKit

enum BrowserScripts {
  /// The message handler the recorder posts to.
  static let handler = "waviPage"
  /// Wavi's own world: the snapshot's refs live there.
  @MainActor static let world = WKContentWorld.world(name: "wavi")

  /// Console entries, uncaught errors and requests of the main frame, from the document's start. Every entry is
  /// `{k: kind, …}`; strings are cut here so a page cannot post megabytes at a time. Entries go out as
  /// `{k: 'batch', items}` at the end of the page's current task, or every 200: one message each made a page that logs
  /// in a loop about twice as slow and sent the app one message per line (measured 2026-12-18: 20 000 console.log
  /// 165 → 90 ms, 81 000 entries in 405 messages).
  static let recorder = #"""
    (() => {
      if (window.__waviRecorder) return
      Object.defineProperty(window, '__waviRecorder', { value: true })
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.waviPage
      if (!handler) return
      const send = handler.postMessage.bind(handler)
      let queue = []
      const flush = () => { const items = queue; queue = []; if (items.length) send({ k: 'batch', items }) }
      const post = (m) => { if (queue.push(m) === 1) queueMicrotask(flush); else if (queue.length >= 200) flush() }
      const cut = (s) => { s = String(s); return s.length > 2000 ? s.slice(0, 2000) : s }
      const large = {}
      const text = (v) => {
        if (typeof v === 'string') return v
        if (v instanceof Error) return v.stack && v.stack.indexOf(v.message) >= 0 ? `${v.name}: ${v.message}` : String(v)
        // A large object by its first keys: writing all of it out for 2000 characters held up the page that logs it.
        let left = 500
        try {
          const j = JSON.stringify(v, (k, x) => { if (left-- <= 0) throw large; return x })
          if (j !== undefined) return j
        } catch (e) {
          if (e === large) try { return Array.isArray(v) ? `[… ${v.length} items]` : `{${Object.keys(v).slice(0, 20).join(', ')}, …}` } catch (e2) {}
        }
        try { return String(v) } catch (e) { return typeof v }
      }
      // The caller of console.*: the first stack frame with a page address ("fn@http://host/file.js:12:3").
      const caller = () => {
        const stack = String(new Error().stack || '').split('\n')
        for (const line of stack) {
          const m = /(?:@|^)((?:https?|wavi-file):\/\/[^\s]*?):(\d+):\d+$/.exec(line.trim())
          if (m) return { url: m[1], line: Number(m[2]) }
        }
        return { url: '', line: 0 }
      }
      // Reading the stack is most of what an entry costs: only errors and warnings say where they were logged.
      const nowhere = { url: '', line: 0 }
      const levels = { error: 'error', warn: 'warning', info: 'info', log: 'info', debug: 'debug', trace: 'debug' }
      for (const name of Object.keys(levels)) {
        const original = console[name]
        if (typeof original !== 'function') continue
        console[name] = function (...args) {
          try { const at = name === 'error' || name === 'warn' ? caller() : nowhere; post({ k: 'console', level: levels[name], text: cut(args.map(text).join(' ')), url: cut(at.url), line: at.line }) } catch (e) {}
          return original.apply(this, args)
        }
      }
      const assert = console.assert
      console.assert = function (ok, ...args) {
        if (!ok) try { const at = caller(); post({ k: 'console', level: 'error', text: cut(['Assertion failed:', ...args.map(text)].join(' ')), url: cut(at.url), line: at.line }) } catch (e) {}
        return assert.apply(this, [ok, ...args])
      }
      addEventListener('error', (e) => {
        const t = e.target
        if (t && t !== window && (t.src || t.href)) {
          // A script, stylesheet or image that did not load: what the browser's own console says.
          const url = String(t.src || t.href)
          post({ k: 'console', level: 'error', text: cut(`Failed to load resource: ${url}`), url: cut(url), line: 0 })
          post({ k: 'resource', url: cut(url), type: String(t.tagName || '').toLowerCase(), failed: 'failed' })
          return
        }
        const what = e.error !== undefined && e.error !== null ? text(e.error) : String(e.message || 'error')
        post({ k: 'console', level: 'error', text: cut(`Uncaught ${what.replace(/^Uncaught /, '')}`), url: cut(e.filename || ''), line: e.lineno || 0 })
      }, true)
      addEventListener('unhandledrejection', (e) => {
        post({ k: 'console', level: 'error', text: cut(`Uncaught (in promise) ${text(e.reason)}`), url: '', line: 0 })
      })
      let seq = 0
      const abs = (u) => { try { return new URL(u, location.href).href } catch (e) { return String(u) } }
      const fetch0 = window.fetch
      if (typeof fetch0 === 'function') {
        window.fetch = function (input, init) {
          const id = `f${++seq}`
          let method = 'GET'
          let url = ''
          try {
            method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase()
            url = abs(typeof input === 'string' || input instanceof URL ? input : input.url)
            post({ k: 'request', id, method, url: cut(url), type: 'fetch' })
          } catch (e) {}
          return fetch0.apply(this, arguments).then(
            (r) => { post({ k: 'response', id, status: r.status }); return r },
            (err) => { post({ k: 'failed', id, error: err && err.name === 'AbortError' ? 'canceled' : cut(text(err)) }); throw err })
        }
      }
      const open0 = XMLHttpRequest.prototype.open
      const send0 = XMLHttpRequest.prototype.send
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__wavi = { method: String(method || 'GET').toUpperCase(), url: abs(url) }
        return open0.apply(this, arguments)
      }
      XMLHttpRequest.prototype.send = function () {
        const info = this.__wavi
        if (info) {
          const id = `x${++seq}`
          post({ k: 'request', id, method: info.method, url: cut(info.url), type: 'xhr' })
          let aborted = false
          this.addEventListener('abort', () => { aborted = true })
          this.addEventListener('loadend', () => {
            if (this.status) post({ k: 'response', id, status: this.status })
            else post({ k: 'failed', id, error: aborted ? 'canceled' : 'failed' })
          })
        }
        return send0.apply(this, arguments)
      }
      // The viewport meta, for the phone viewport's layout width (BrowserRules.mobileLayoutWidth).
      document.addEventListener('DOMContentLoaded', () => {
        const meta = document.querySelector('meta[name="viewport"]')
        post({ k: 'viewport', content: meta ? cut(meta.getAttribute('content') || '') : null })
      })
      // Everything else the page loads (scripts, styles, images, fonts): finished entries of the resource timeline.
      try {
        new PerformanceObserver((list) => {
          for (const entry of list.getEntries()) {
            if (entry.initiatorType === 'fetch' || entry.initiatorType === 'xmlhttprequest') continue
            post({ k: 'resource', url: cut(entry.name), type: String(entry.initiatorType || ''), status: Number(entry.responseStatus) || 0 })
          }
        }).observe({ type: 'resource', buffered: true })
      } catch (e) {}
    })()
    """#

  /// The accessibility outline's nodes (`Accessibility.getFullAXTree`'s shape, roles and names as a browser computes
  /// them for the common cases), as a JSON string; every element that gets a role keeps a number in Wavi's world
  /// (`__waviRefs`), which the native side turns into `eN` refs. Hidden subtrees are left out.
  static let snapshot = #"""
    const refs = new Map()
    window.__waviRefs = refs
    const nodes = []
    let next = 0
    const MAX = 6000
    const words = (s) => String(s || '').replace(/\s+/g, ' ').trim()
    const implicit = (el) => {
      const tag = el.localName
      switch (tag) {
        case 'a': case 'area': return el.hasAttribute('href') ? 'link' : 'generic'
        case 'button': case 'summary': return 'button'
        case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6': return 'heading'
        case 'input': {
          const type = (el.getAttribute('type') || 'text').toLowerCase()
          if (type === 'hidden') return ''
          if (['button', 'submit', 'reset', 'image'].includes(type)) return 'button'
          if (type === 'checkbox') return 'checkbox'
          if (type === 'radio') return 'radio'
          if (type === 'range') return 'slider'
          if (type === 'number') return 'spinbutton'
          if (type === 'search') return 'searchbox'
          if (el.list) return 'combobox'
          return 'textbox'
        }
        case 'textarea': return 'textbox'
        case 'select': return el.multiple || el.size > 1 ? 'listbox' : 'combobox'
        case 'option': return 'option'
        case 'img': return el.getAttribute('alt') === '' ? 'presentation' : 'img'
        case 'nav': return 'navigation'
        case 'main': return 'main'
        case 'header': return 'banner'
        case 'footer': return 'contentinfo'
        case 'aside': return 'complementary'
        case 'form': return 'form'
        case 'section': return el.hasAttribute('aria-label') || el.hasAttribute('aria-labelledby') ? 'region' : 'generic'
        case 'article': return 'article'
        case 'ul': case 'ol': case 'menu': return 'list'
        case 'li': return 'listitem'
        case 'table': return 'table'
        case 'tr': return 'row'
        case 'td': return 'cell'
        case 'th': return 'columnheader'
        case 'p': return 'paragraph'
        case 'dialog': return 'dialog'
        case 'details': case 'fieldset': return 'group'
        case 'progress': return 'progressbar'
        case 'hr': return 'separator'
        case 'blockquote': return 'blockquote'
        case 'body': return 'RootWebArea'
        default: return 'generic'
      }
    }
    const FROM_CONTENT = new Set(['button', 'link', 'heading', 'option', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'treeitem', 'cell', 'columnheader', 'checkbox', 'radio', 'switch'])
    const nameOf = (el, role) => {
      const by = el.getAttribute('aria-labelledby')
      if (by) {
        const t = words(by.split(/\s+/).map((id) => { const n = document.getElementById(id); return n ? n.textContent : '' }).join(' '))
        if (t) return t
      }
      const aria = words(el.getAttribute('aria-label'))
      if (aria) return aria
      if (el.labels && el.labels.length) {
        const t = words([...el.labels].map((l) => l.textContent).join(' '))
        if (t) return t
      }
      if (el.localName === 'img' || (el.localName === 'input' && el.type === 'image')) {
        const alt = words(el.getAttribute('alt'))
        if (alt) return alt
      }
      if (el.localName === 'input' && ['button', 'submit', 'reset'].includes(el.type)) return words(el.value || (el.type === 'submit' ? 'Submit' : el.type === 'reset' ? 'Reset' : ''))
      if (FROM_CONTENT.has(role)) {
        const t = words(el.innerText !== undefined ? el.innerText : el.textContent)
        if (t) return t
      }
      return words(el.getAttribute('placeholder') || el.getAttribute('title') || '')
    }
    const hidden = (el) => {
      if (el.hidden || el.getAttribute('aria-hidden') === 'true') return true
      const style = getComputedStyle(el)
      return style.display === 'none' || style.visibility === 'hidden'
    }
    const add = (node) => { nodes.push(node); return node }
    const visit = (el) => {
      if (nodes.length >= MAX) return null
      if (el.nodeType === 3) {
        const t = words(el.nodeValue)
        return t ? add({ nodeId: String(next++), role: { value: 'StaticText' }, name: { value: t } }) : null
      }
      if (el.nodeType !== 1) return null
      if (['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'title', 'svg', 'iframe'].includes(el.localName)) return null
      if (hidden(el)) return null
      const explicit = (el.getAttribute('role') || '').trim().split(/\s+/)[0]
      const role = explicit || implicit(el)
      if (role === '') return null
      const node = add({ nodeId: String(next++), role: { value: role }, childIds: [] })
      const name = role === 'generic' || role === 'RootWebArea' ? '' : nameOf(el, role)
      if (name) node.name = { value: name }
      const props = []
      const attr = (n) => el.getAttribute(n)
      if (el.localName === 'input' && (el.type === 'checkbox' || el.type === 'radio')) props.push({ name: 'checked', value: { value: el.indeterminate ? 'mixed' : String(el.checked) } })
      else if (attr('aria-checked') !== null) props.push({ name: 'checked', value: { value: attr('aria-checked') } })
      if (el.disabled === true || attr('aria-disabled') === 'true') props.push({ name: 'disabled', value: { value: true } })
      if (attr('aria-expanded') !== null) props.push({ name: 'expanded', value: { value: attr('aria-expanded') === 'true' } })
      else if (el.localName === 'summary' && el.parentElement && el.parentElement.localName === 'details') props.push({ name: 'expanded', value: { value: el.parentElement.open } })
      if ((el.localName === 'option' && el.selected) || attr('aria-selected') === 'true') props.push({ name: 'selected', value: { value: true } })
      if (document.activeElement === el && el !== document.body) props.push({ name: 'focused', value: { value: true } })
      if (el.required === true || attr('aria-required') === 'true') props.push({ name: 'required', value: { value: true } })
      if (attr('aria-invalid') === 'true') props.push({ name: 'invalid', value: { value: 'true' } })
      const level = role === 'heading' ? Number(attr('aria-level')) || Number(/^h(\d)$/.exec(el.localName)?.[1]) || 0 : 0
      if (level) props.push({ name: 'level', value: { value: level } })
      if (role === 'link' && el.href) props.push({ name: 'url', value: { value: String(el.href) } })
      if (props.length) node.properties = props
      if (el.localName === 'input' || el.localName === 'textarea') {
        const v = el.type === 'password' ? '•'.repeat(String(el.value).length) : String(el.value || '')
        if (v && !['checkbox', 'radio', 'button', 'submit', 'reset', 'image'].includes(el.type)) node.value = { value: v }
      } else if (el.localName === 'select' && el.selectedOptions && el.selectedOptions[0]) {
        node.value = { value: words(el.selectedOptions[0].textContent) }
      }
      if (role !== 'RootWebArea' && role !== 'generic') {
        const id = refs.size + 1
        refs.set(id, el)
        node.backendDOMNodeId = id
      }
      const kids = el.shadowRoot ? [...el.shadowRoot.childNodes, ...el.childNodes] : [...el.childNodes]
      // An option, a button or a link names itself from its text: the text inside is not visited again.
      for (const kid of kids) {
        const child = visit(kid)
        if (child) node.childIds.push(child.nodeId)
      }
      return node
    }
    const root = visit(document.body || document.documentElement)
    if (root && root.role.value !== 'RootWebArea') {
      nodes.unshift({ nodeId: 'root', role: { value: 'RootWebArea' }, childIds: [root.nodeId] })
    }
    return JSON.stringify(nodes)
    """#

  /// The element of a ref, scrolled into view: its centre and size in CSS px of the viewport, or `{missing}`.
  static let box = #"""
    const el = window.__waviRefs && window.__waviRefs.get(id)
    if (!el || !el.isConnected) return { missing: true }
    let r = el.getBoundingClientRect()
    if (r.top < 0 || r.left < 0 || r.bottom > innerHeight || r.right > innerWidth) {
      el.scrollIntoView({ block: 'center', inline: 'center' })
      r = el.getBoundingClientRect()
    }
    const x = r.left + r.width / 2, y = r.top + r.height / 2
    const frameOf = (f) => {
      if (!f || (f.tagName !== 'IFRAME' && f.tagName !== 'FRAME')) return null
      let inner = null
      try { inner = f.contentDocument } catch (e) {}
      let same = !f.src || f.src === 'about:blank'
      try { same = same || new URL(f.src, location.href).origin === location.origin } catch (e) {}
      return { src: f.src || '', inner: same ? inner : null }
    }
    const hit = frameOf(document.elementFromPoint(x, y))
    return { x, y, width: r.width, height: r.height, frame: hit && !hit.inner ? hit.src : null }
    """#

  /// The address of the frame of another origin the keyboard is in (the focused element, followed through
  /// same-origin frames), or null when it is in this page's own documents.
  static let focusedFrame = #"""
    const frameOf = (f) => {
      if (!f || (f.tagName !== 'IFRAME' && f.tagName !== 'FRAME')) return null
      let inner = null
      try { inner = f.contentDocument } catch (e) {}
      let same = !f.src || f.src === 'about:blank'
      try { same = same || new URL(f.src, location.href).origin === location.origin } catch (e) {}
      return { src: f.src || '', inner: same ? inner : null }
    }
    let doc = document
    for (let depth = 0; depth < 20; depth++) {
      const frame = frameOf(doc.activeElement)
      if (!frame) return null
      if (!frame.inner) return frame.src
      doc = frame.inner
    }
    return null
    """#

  /// Focuses the element of a ref and inserts the text at its caret, as typing does (`execCommand('insertText')`
  /// fires trusted input events); `{missing}` or `{typed: false}` when it is gone or takes no text.
  static let focusAndType = #"""
    const el = window.__waviRefs && window.__waviRefs.get(id)
    if (!el || !el.isConnected) return { missing: true }
    el.focus()
    return { typed: document.execCommand('insertText', false, value) }
    """#

  /// `wavi browser scroll` (PRD v1.364 ②): the element `id` into view (id < 0: none), or the page by `to`, at once
  /// (a page's smooth scrolling would still be moving when the answer goes back).
  static let scroll = #"""
    const se = document.scrollingElement || document.documentElement
    if (id >= 0) {
      const el = window.__waviRefs && window.__waviRefs.get(id)
      if (!el || !el.isConnected) return { missing: true }
      el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' })
    } else if (to === 'up' || to === 'down') {
      window.scrollBy({ top: (to === 'up' ? -0.9 : 0.9) * innerHeight, behavior: 'instant' })
    } else {
      window.scrollTo({ top: to === 'top' ? 0 : se.scrollHeight, behavior: 'instant' })
    }
    return { y: Math.round(scrollY), height: Math.round(se.scrollHeight), view: innerHeight }
    """#

  /// `wavi browser hover` (PRD v1.364 ①): the pointer's events at (x, y) on the element `id`, as a pointer moving onto
  /// it sends them (WKWebView takes no mouse moves an app makes, so CSS `:hover` does not apply).
  static let hover = #"""
    const el = window.__waviRefs && window.__waviRefs.get(id)
    if (!el || !el.isConnected) return { missing: true }
    const at = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, view: window }
    const pointer = { ...at, pointerId: 1, pointerType: 'mouse', isPrimary: true }
    el.dispatchEvent(new PointerEvent('pointerover', pointer))
    el.dispatchEvent(new PointerEvent('pointerenter', { ...pointer, bubbles: false, cancelable: false }))
    el.dispatchEvent(new MouseEvent('mouseover', at))
    el.dispatchEvent(new MouseEvent('mouseenter', { ...at, bubbles: false, cancelable: false }))
    el.dispatchEvent(new PointerEvent('pointermove', pointer))
    el.dispatchEvent(new MouseEvent('mousemove', at))
    return { hovered: true }
    """#

  /// `wavi browser select` (PRD v1.364 ③): the options of the select `id`; with `index` >= 0 it chooses that one
  /// and fires input and change as a choice by hand does.
  static let select = #"""
    const el = window.__waviRefs && window.__waviRefs.get(id)
    if (!el || !el.isConnected) return { missing: true }
    if (el.tagName !== 'SELECT') return { notSelect: true }
    if (el.disabled) return { disabled: true }
    const options = Array.from(el.options)
    if (index < 0) return { texts: options.map((o) => o.text), values: options.map((o) => o.value) }
    el.focus()
    el.selectedIndex = index
    el.dispatchEvent(new Event('input', { bubbles: true }))
    el.dispatchEvent(new Event('change', { bubbles: true }))
    return { chosen: String(el.value) }
    """#

  /// `wavi browser wait` (PRD v1.364 ⑤): whether the page's text holds `text`.
  static let hasText = #"""
    return String((document.body && document.body.innerText) || '').includes(text)
    """#

  /// What is under (x, y) of the viewport, for 标注 (annotate.ts PAGE_SCRIPT plus the border box): facts only, cut on
  /// the native side. Null when there is no element. `up`: that many levels out (↑, PRD v1.366), short of the
  /// document's root; `depth` says how many it went.
  static let elementAt = #"""
    let el = document.elementFromPoint(x, y)
    if (!el || el.nodeType !== 1) return null
    let depth = 0
    while (depth < up && el.parentElement && el.parentElement !== document.documentElement) {
      el = el.parentElement
      depth++
    }
    const r = el.getBoundingClientRect()
    const chain = []
    for (let node = el; node && node.nodeType === 1 && chain.length < 4; node = node.parentElement) {
      let nth = 0
      let same = 0
      const parent = node.parentElement
      if (parent) {
        for (const sibling of parent.children) {
          if (sibling.tagName === node.tagName) {
            same++
            if (sibling === node) nth = same
          }
        }
      }
      const raw = typeof node.className === 'string' ? node.className : ''
      chain.push({ tag: String(node.tagName).slice(0, 30), id: typeof node.id === 'string' ? node.id.slice(0, 60) : '', classes: raw.split(/\s+/).filter(Boolean).slice(0, 4).map((c) => c.slice(0, 60)), nth, same })
      if (node.id) break
    }
    let text = ''
    try {
      const small = r.width <= innerWidth && r.height <= innerHeight
      text = String((small ? el.innerText : '') || el.textContent || '').slice(0, 400)
    } catch (e) {}
    let component = ''
    let file = ''
    let line = 0
    try {
      const key = Object.keys(el).find((k) => k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$'))
      if (key) {
        const host = el[key]
        let fiber = host
        while (fiber && !(typeof fiber.type === 'function' || (fiber.type && typeof fiber.type === 'object' && (fiber.type.displayName || fiber.type.render)))) fiber = fiber.return
        if (fiber) {
          const type = fiber.type
          component = String(type.displayName || type.name || (type.render && (type.render.displayName || type.render.name)) || '')
          const source = host._debugSource || fiber._debugSource
          if (source) { file = String(source.fileName || ''); line = Number(source.lineNumber) || 0 }
        }
      }
    } catch (e) {}
    return { chain, text, component, file, line, depth, box: { x: r.left, y: r.top, width: r.width, height: r.height } }
    """#

  /// `wavi browser eval`: the script's completion value (indirect eval, as a REPL gives it), awaited, written as text
  /// in the page (a string as is, anything else as JSON); `{threw}` with the error, `{blocked}` when the page's CSP
  /// refuses eval (then nothing ran).
  static let evaluate = #"""
    const show = (v) => {
      if (v === undefined) return 'undefined'
      if (typeof v === 'string') return v
      if (typeof v === 'function' || typeof v === 'symbol' || typeof v === 'bigint') return String(v)
      try { const j = JSON.stringify(v, null, 2); return j === undefined ? String(v) : j } catch (e) { return String(v) }
    }
    const describe = (e) => (e instanceof Error ? `${e.name}: ${e.message}` : show(e))
    let value
    try {
      value = (0, eval)(js)
    } catch (e) {
      if (e instanceof EvalError || (e && /unsafe-eval|Content Security Policy/i.test(String(e.message)))) return { blocked: true }
      if (e instanceof SyntaxError && /await/.test(js)) {
        try { value = (0, eval)(`(async () => (${js}))()`) } catch (e2) { return { threw: describe(e) } }
      } else return { threw: describe(e) }
    }
    try { return { value: show(await value) } } catch (e) { return { threw: describe(e) } }
    """#
}

/// A page call's answer, kept on the main actor (WebKit's values are not Sendable).
struct PageValue: @unchecked Sendable {
  let value: Any?
}

/// Page calls that answer in time or not at all: a page whose script thread is stuck never answers WebKit's calls, and
/// a command waiting on one would hold its worktree's queue and never reply.
@MainActor
enum PageCall {
  struct TimedOut: Error {
    let ms: Int
  }

  /// `stop` turned true first (the page opened a dialog, PRD v1.364 ⑥).
  struct Stopped: Error {}

  /// `work`'s answer, or `TimedOut` after `ms`, or `Stopped` once `stop` (checked every 100 ms) is true, whichever
  /// comes first; the rest is dropped (a script WebKit is still running cannot be stopped, its answer is ignored).
  static func bounded<T: Sendable>(
    _ ms: Int, stop: (@MainActor @Sendable () -> Bool)? = nil,
    _ work: @escaping @MainActor @Sendable () async throws -> T
  ) async throws -> T {
    let once = Once<T>()
    return try await withCheckedThrowingContinuation { continuation in
      MainActor.assumeIsolated {
        once.continuation = continuation
        once.timer = Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(ms))
          once.finish(.failure(TimedOut(ms: ms)))
        }
        if let stop {
          once.poll = Task { @MainActor in
            while !Task.isCancelled {
              try? await Task.sleep(for: .milliseconds(100))
              if stop() { once.finish(.failure(Stopped())) }
            }
          }
        }
        once.work = Task { @MainActor in
          do { once.finish(.success(try await work())) } catch { once.finish(.failure(error)) }
        }
      }
    }
  }

  /// A script in a frame of the page, bounded by `ms`.
  static func script(
    _ view: WKWebView, _ source: String, _ arguments: [String: Any] = [:], world: WKContentWorld, ms: Int,
    stop: (@MainActor @Sendable () -> Bool)? = nil
  ) async throws -> PageValue {
    let args = PageValue(value: arguments)
    return try await bounded(ms, stop: stop) {
      PageValue(
        value: try await view.callAsyncJavaScript(
          source, arguments: args.value as? [String: Any] ?? [:], in: nil, contentWorld: world))
    }
  }

  @MainActor private final class Once<T: Sendable> {
    var continuation: CheckedContinuation<T, any Error>?
    var timer: Task<Void, Never>?
    var poll: Task<Void, Never>?
    var work: Task<Void, Never>?

    func finish(_ result: Result<T, any Error>) {
      guard let continuation else { return }
      self.continuation = nil
      timer?.cancel()
      poll?.cancel()
      if case .failure(let error) = result, error is TimedOut || error is Stopped { work?.cancel() }
      continuation.resume(with: result)
    }
  }
}
