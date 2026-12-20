// Inputs and outputs of the main-side part of dispatch.ts (PRD F21) for the native app's Swift port to replay (PRD
// §6.21: the TS implementation is the behaviour reference until N5). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/dispatch.vectors.test.ts` writes the file after a deliberate change; otherwise the test fails when it is
// stale. Replayed by mac/WaviPackage/Tests/WaviKitTests/DispatchTests.swift. Raw inputs are JSON text, so the Swift side
// parses them with its own JSON.parse (OrderedJSON) and compares JSON text back.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { AGENT_SPECS } from './agents'
import {
  canLead,
  canLeadCard,
  leaderBlock,
  leaderLaunchArgs,
  looksLikeReport,
  parseDeliverRequest,
  parseEvery,
  parseWaviArgv,
  parseWaviCommand,
  parseWaviResult,
  reportChannelOf,
  responseMsFor,
  systemPromptArgs,
  titleFor,
  turnEndEstimated,
  WAVI_HELP,
  WAVI_SKILL,
  waviOutput,
  isSessionIdText,
  type DispatchAgent,
  type WaviResult
} from './dispatch'
import { setLang, type Lang } from './i18n'
import { packRuns, swiftStrings, withoutRepeatedCases } from './swift-vectors'
import type { AgentKind, SessionUi } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch.json')

const AGENTS = Object.keys(AGENT_SPECS) as DispatchAgent[]
const KINDS: AgentKind[] = [...AGENTS, 'shell']

const long = (n: number, unit = 'a'): string => unit.repeat(n)

// [name, raw command]: every branch of parseWaviCommand and parseBrowserOp, plus the edges the rules imply.
const COMMANDS: Array<[string, unknown]> = [
  ['not an object', 'ls'],
  ['null', null],
  ['array', [{ name: 'ls' }]],
  ['no name', { all: true }],
  ['name not a string', { name: 3 }],
  ['unknown name', { name: 'dance' }],
  ['unknown name with quotes', { name: 'a"b\\c' }],
  // run
  ['run minimal', { name: 'run', agent: 'codex', task: 'Fix the login bug' }],
  ['run every agent', { name: 'run', agent: 'dsh', task: 't' }],
  ['run full', { name: 'run', agent: 'claude', task: '  Port the parser\nand test it  ', title: '  Parser   port ', model: 'claude-opus-5-5', base: 'snapshot', ui: 'gui', card: 7 }],
  ['run card as #text', { name: 'run', agent: 'pi', task: 't', card: '#12' }],
  ['run card as text', { name: 'run', agent: 'pi', task: 't', card: ' 12 ' }],
  ['run card zero', { name: 'run', agent: 'pi', task: 't', card: 0 }],
  ['run card fraction', { name: 'run', agent: 'pi', task: 't', card: 1.5 }],
  ['run card 10 digits', { name: 'run', agent: 'pi', task: 't', card: '1234567890' }],
  ['run card 9 digits', { name: 'run', agent: 'pi', task: 't', card: '123456789' }],
  ['run card 000', { name: 'run', agent: 'pi', task: 't', card: '000' }],
  ['run card null', { name: 'run', agent: 'pi', task: 't', card: null }],
  ['run card full-width digits', { name: 'run', agent: 'pi', task: 't', card: '１２' }],
  ['run unknown agent', { name: 'run', agent: 'gpt', task: 't' }],
  ['run shell agent', { name: 'run', agent: 'shell', task: 't' }],
  ['run agent missing', { name: 'run', task: 't' }],
  ['run agent number', { name: 'run', agent: 5, task: 't' }],
  ['run agent null', { name: 'run', agent: null, task: 't' }],
  ['run agent object', { name: 'run', agent: { b: 1, a: [true, null] }, task: 't' }],
  ['run task blank', { name: 'run', agent: 'codex', task: ' \n\t ' }],
  ['run task NUL', { name: 'run', agent: 'codex', task: 'a\0b' }],
  ['run task at the limit', { name: 'run', agent: 'codex', task: long(20_000) }],
  ['run task over the limit', { name: 'run', agent: 'codex', task: long(20_001) }],
  ['run task over the limit with spaces trimmed', { name: 'run', agent: 'codex', task: ` ${long(19_999)} ` }],
  ['run task not a string', { name: 'run', agent: 'codex', task: 42 }],
  ['run task is a report', { name: 'run', agent: 'codex', task: '  [Wavi 派活报告] x' }],
  ['run task is a report with NBSP', { name: 'run', agent: 'codex', task: ' [Wavi dispatch]' }],
  ['run task almost a report', { name: 'run', agent: 'codex', task: '[wavi] x' }],
  ['run title number', { name: 'run', agent: 'codex', task: 't', title: 5 }],
  ['run title null', { name: 'run', agent: 'codex', task: 't', title: null }],
  ['run title blank', { name: 'run', agent: 'codex', task: 'first\nsecond', title: '   ' }],
  ['run title long', { name: 'run', agent: 'codex', task: 't', title: long(81, 'x') }],
  ['run title 80', { name: 'run', agent: 'codex', task: 't', title: long(80, 'x') }],
  ['run title CJK long', { name: 'run', agent: 'codex', task: 't', title: long(90, '标') }],
  ['run title emoji long (code points)', { name: 'run', agent: 'codex', task: 't', title: long(85, '😀') }],
  ['run title whitespace kinds', { name: 'run', agent: 'codex', task: 't', title: 'a　b c﻿d' }],
  ['run model ok', { name: 'run', agent: 'codex', task: 't', model: 'gpt-5.1-codex[1m]' }],
  ['run model with slash and @', { name: 'run', agent: 'opencode', task: 't', model: 'anthropic/claude@x:y' }],
  ['run model bad start', { name: 'run', agent: 'codex', task: 't', model: '-x' }],
  ['run model space', { name: 'run', agent: 'codex', task: 't', model: 'a b' }],
  ['run model 80', { name: 'run', agent: 'codex', task: 't', model: long(80, 'm') }],
  ['run model 81', { name: 'run', agent: 'codex', task: 't', model: long(81, 'm') }],
  ['run model number', { name: 'run', agent: 'codex', task: 't', model: 1 }],
  ['run base head', { name: 'run', agent: 'codex', task: 't', base: 'head' }],
  ['run base bad', { name: 'run', agent: 'codex', task: 't', base: 'main' }],
  ['run base null', { name: 'run', agent: 'codex', task: 't', base: null }],
  ['run ui cli', { name: 'run', agent: 'codex', task: 't', ui: 'cli' }],
  ['run ui bad', { name: 'run', agent: 'codex', task: 't', ui: 'tui' }],
  ['run ui null', { name: 'run', agent: 'codex', task: 't', ui: null }],
  ['run task first line from title fallback', { name: 'run', agent: 'codex', task: '\n\n   \n  Real first line  \nmore' }],
  // send / report / tell
  ['send', { name: 'send', id: 'abc-123', text: ' hello ' }],
  ['send bad id', { name: 'send', id: 'a b', text: 'x' }],
  ['send id 128', { name: 'send', id: long(128, 'i'), text: 'x' }],
  ['send id 129', { name: 'send', id: long(129, 'i'), text: 'x' }],
  ['send id with dots and colons', { name: 'send', id: 'a.b:c_d-e', text: 'x' }],
  ['send id empty', { name: 'send', id: '', text: 'x' }],
  ['send no id and no text', { name: 'send' }],
  ['send blank text', { name: 'send', id: 'x', text: '  ' }],
  ['send text over the limit', { name: 'send', id: 'x', text: long(20_001) }],
  ['send CJK text at the limit', { name: 'send', id: 'x', text: long(20_000, '字') }],
  ['send emoji text over the limit in units', { name: 'send', id: 'x', text: long(10_001, '😀') }],
  ['report', { name: 'report', text: 'Done: all checks pass.' }],
  ['report empty', { name: 'report', text: '' }],
  ['report too long', { name: 'report', text: long(20_001) }],
  ['tell', { name: 'tell', text: 'Pick A or B' }],
  ['tell missing', { name: 'tell' }],
  // ls / read / stop / adopt
  ['ls', { name: 'ls' }],
  ['ls all', { name: 'ls', all: true }],
  ['ls all truthy string', { name: 'ls', all: 'yes' }],
  ['read', { name: 'read', id: 'x1' }],
  ['read offset', { name: 'read', id: 'x1', offset: 16000 }],
  ['read offset zero', { name: 'read', id: 'x1', offset: 0 }],
  ['read offset negative', { name: 'read', id: 'x1', offset: -1 }],
  ['read offset fraction', { name: 'read', id: 'x1', offset: 2.5 }],
  ['read offset text', { name: 'read', id: 'x1', offset: '10' }],
  ['read offset null', { name: 'read', id: 'x1', offset: null }],
  ['read offset 1e3', { name: 'read', id: 'x1', offset: 1e3 }],
  ['read bad id', { name: 'read', id: '../x' }],
  ['stop', { name: 'stop', id: 's9' }],
  ['stop no id', { name: 'stop' }],
  ['adopt', { name: 'adopt', id: 's9', task: ' take it ' }],
  ['adopt no id', { name: 'adopt', task: 'x' }],
  ['adopt blank task', { name: 'adopt', id: 's9', task: ' ' }],
  ['adopt report task', { name: 'adopt', id: 's9', task: '[Wavi] x' }],
  // schedule
  ['schedule every text', { name: 'schedule', text: 'Check CI', when: { every: '30m' } }],
  ['schedule every hours', { name: 'schedule', text: 'x', when: { every: ' 2h ' } }],
  ['schedule every number', { name: 'schedule', text: 'x', when: { every: 45 } }],
  ['schedule every number too small', { name: 'schedule', text: 'x', when: { every: 9 } }],
  ['schedule every number too large', { name: 'schedule', text: 'x', when: { every: 10081 } }],
  ['schedule every max', { name: 'schedule', text: 'x', when: { every: '168h' } }],
  ['schedule every too large hours', { name: 'schedule', text: 'x', when: { every: '169h' } }],
  ['schedule every 9m', { name: 'schedule', text: 'x', when: { every: '9m' } }],
  ['schedule every 5 digits', { name: 'schedule', text: 'x', when: { every: '10000m' } }],
  ['schedule every bad unit', { name: 'schedule', text: 'x', when: { every: '30s' } }],
  ['schedule every fraction', { name: 'schedule', text: 'x', when: { every: 10.5 } }],
  ['schedule every null', { name: 'schedule', text: 'x', when: { every: null } }],
  ['schedule daily', { name: 'schedule', text: 'x', when: { daily: '09:00' } }],
  ['schedule daily bad', { name: 'schedule', text: 'x', when: { daily: '9:00' } }],
  ['schedule daily 24:00', { name: 'schedule', text: 'x', when: { daily: '24:00' } }],
  ['schedule daily 23:59', { name: 'schedule', text: 'x', when: { daily: '23:59' } }],
  ['schedule daily 19:60', { name: 'schedule', text: 'x', when: { daily: '19:60' } }],
  ['schedule daily null', { name: 'schedule', text: 'x', when: { daily: null } }],
  ['schedule weekdays', { name: 'schedule', text: 'x', when: { weekdays: '18:30' } }],
  ['schedule weekdays number', { name: 'schedule', text: 'x', when: { weekdays: 1830 } }],
  ['schedule at time', { name: 'schedule', text: 'x', when: { at: '14:30' } }],
  ['schedule at date', { name: 'schedule', text: 'x', when: { at: '2026-11-12T09:00' } }],
  ['schedule at date bad hour', { name: 'schedule', text: 'x', when: { at: '2026-11-12T29:00' } }],
  ['schedule at date with space', { name: 'schedule', text: 'x', when: { at: '2026-11-12 09:00' } }],
  ['schedule at seconds', { name: 'schedule', text: 'x', when: { at: '14:30:00' } }],
  ['schedule two whens', { name: 'schedule', text: 'x', when: { daily: '09:00', every: '30m' } }],
  ['schedule no when', { name: 'schedule', text: 'x' }],
  ['schedule when array', { name: 'schedule', text: 'x', when: ['09:00'] }],
  ['schedule empty text', { name: 'schedule', text: '', when: { daily: '09:00' } }],
  ['schedule title and agent', { name: 'schedule', text: 'Nightly review\nof PRs', when: { daily: '22:00' }, title: ' Nightly ', agent: 'gemini' }],
  ['schedule blank title', { name: 'schedule', text: 'Nightly', when: { daily: '22:00' }, title: ' ' }],
  ['schedule title not text', { name: 'schedule', text: 'x', when: { daily: '22:00' }, title: [] }],
  ['schedule bad agent', { name: 'schedule', text: 'x', when: { daily: '22:00' }, agent: 'nobody' }],
  ['schedule agent null', { name: 'schedule', text: 'x', when: { daily: '22:00' }, agent: null }],
  ['schedules', { name: 'schedules' }],
  ['unschedule', { name: 'unschedule', id: 'Ab_9-x' }],
  ['unschedule bad id', { name: 'unschedule', id: 'a.b' }],
  ['unschedule id 80', { name: 'unschedule', id: long(80, 'u') }],
  ['unschedule id 81', { name: 'unschedule', id: long(81, 'u') }],
  // task board
  ['task-add', { name: 'task-add', title: '  Write   the\ndocs ' }],
  ['task-add parent and body', { name: 'task-add', title: 'Sub', parent: '#3', body: '  Details here  ' }],
  ['task-add blank body', { name: 'task-add', title: 'Sub', body: '   ' }],
  ['task-add body not text', { name: 'task-add', title: 'Sub', body: 3 }],
  ['task-add body too long', { name: 'task-add', title: 'Sub', body: long(8001) }],
  ['task-add body NUL', { name: 'task-add', title: 'Sub', body: 'a\0' }],
  ['task-add title 120 after collapsing', { name: 'task-add', title: `${long(60)}    ${long(59)}` }],
  ['task-add title 121', { name: 'task-add', title: long(121) }],
  ['task-add title NUL', { name: 'task-add', title: 'a\0b' }],
  ['task-add title missing', { name: 'task-add' }],
  ['task-add bad parent', { name: 'task-add', title: 'x', parent: 'abc' }],
  ['task-update done', { name: 'task-update', seq: 4, done: true }],
  ['task-update title and note', { name: 'task-update', seq: '#4', title: ' New\ttitle ', note: '  halfway ' }],
  ['task-update cancel', { name: 'task-update', seq: 4, cancel: true }],
  ['task-update done and cancel', { name: 'task-update', seq: 4, done: true, cancel: true }],
  ['task-update nothing', { name: 'task-update', seq: 4 }],
  ['task-update done not true', { name: 'task-update', seq: 4, done: 'true' }],
  ['task-update blank title', { name: 'task-update', seq: 4, title: '  ' }],
  ['task-update title too long', { name: 'task-update', seq: 4, title: long(121) }],
  ['task-update note too long', { name: 'task-update', seq: 4, note: long(501) }],
  ['task-update empty note', { name: 'task-update', seq: 4, note: '' }],
  ['task-update note not text', { name: 'task-update', seq: 4, note: false }],
  ['task-update bad seq', { name: 'task-update', seq: -2, done: true }],
  ['task-ls', { name: 'task-ls' }],
  ['task-ls all', { name: 'task-ls', all: true }],
  ['task-show', { name: 'task-show', seq: '#9' }],
  ['task-show bad', { name: 'task-show', seq: '#' }],
  // browser
  ['browser no op', { name: 'browser' }],
  ['browser op not object', { name: 'browser', op: 'open' }],
  ['browser unknown op', { name: 'browser', op: { do: 'fly' } }],
  ['browser open port', { name: 'browser', op: { do: 'open', address: ' 5173 ' } }],
  ['browser open blank', { name: 'browser', op: { do: 'open', address: ' ' } }],
  ['browser open too long', { name: 'browser', op: { do: 'open', address: long(8193) } }],
  ['browser reload', { name: 'browser', op: { do: 'reload' } }],
  ['browser snapshot', { name: 'browser', op: { do: 'snapshot', extra: 1 } }],
  ['browser screenshot', { name: 'browser', op: { do: 'screenshot' } }],
  ['browser console', { name: 'browser', op: { do: 'console' } }],
  ['browser network', { name: 'browser', op: { do: 'network' } }],
  ['browser click', { name: 'browser', op: { do: 'click', ref: ' e12 ' } }],
  ['browser click 6 digits', { name: 'browser', op: { do: 'click', ref: 'e123456' } }],
  ['browser click 7 digits', { name: 'browser', op: { do: 'click', ref: 'e1234567' } }],
  ['browser click bad ref', { name: 'browser', op: { do: 'click', ref: 'E12' } }],
  ['browser type', { name: 'browser', op: { do: 'type', ref: 'e3', text: ' hi ' } }],
  ['browser type blank text kept', { name: 'browser', op: { do: 'type', ref: 'e3', text: ' ' } }],
  ['browser type empty', { name: 'browser', op: { do: 'type', ref: 'e3', text: '' } }],
  ['browser type no ref', { name: 'browser', op: { do: 'type', text: 'x' } }],
  ['browser press Enter', { name: 'browser', op: { do: 'press', key: ' Enter ' } }],
  ['browser press Meta+a', { name: 'browser', op: { do: 'press', key: 'Meta+a' } }],
  ['browser press Shift++', { name: 'browser', op: { do: 'press', key: 'Shift++' } }],
  ['browser press plus', { name: 'browser', op: { do: 'press', key: '+' } }],
  ['browser press four modifiers', { name: 'browser', op: { do: 'press', key: 'Meta+Control+Alt+Shift+x' } }],
  ['browser press five modifiers', { name: 'browser', op: { do: 'press', key: 'Meta+Control+Alt+Shift+Option+x' } }],
  ['browser press modifier only', { name: 'browser', op: { do: 'press', key: 'Meta+' } }],
  ['browser press bare modifier word', { name: 'browser', op: { do: 'press', key: 'Shift' } }],
  ['browser press space inside', { name: 'browser', op: { do: 'press', key: 'Page Down' } }],
  ['browser press 20 units', { name: 'browser', op: { do: 'press', key: long(20, 'k') } }],
  ['browser press 21 units', { name: 'browser', op: { do: 'press', key: long(21, 'k') } }],
  ['browser press lowercase modifier', { name: 'browser', op: { do: 'press', key: 'meta+a' } }],
  ['browser press missing', { name: 'browser', op: { do: 'press' } }],
  ['browser eval', { name: 'browser', op: { do: 'eval', js: ' document.title ' } }],
  ['browser eval blank', { name: 'browser', op: { do: 'eval', js: '\n' } }],
  // PRD v1.364
  ['browser hover', { name: 'browser', op: { do: 'hover', ref: ' e4 ' } }],
  ['browser hover no ref', { name: 'browser', op: { do: 'hover' } }],
  ['browser scroll ref', { name: 'browser', op: { do: 'scroll', ref: 'e4', to: 'top' } }],
  ['browser scroll to', { name: 'browser', op: { do: 'scroll', to: 'down' } }],
  ['browser scroll bad', { name: 'browser', op: { do: 'scroll', to: 'left' } }],
  ['browser select', { name: 'browser', op: { do: 'select', ref: 'e5', option: ' Dark ' } }],
  ['browser select blank', { name: 'browser', op: { do: 'select', ref: 'e5', option: ' ' } }],
  ['browser select long', { name: 'browser', op: { do: 'select', ref: 'e5', option: long(1001) } }],
  ['browser upload', { name: 'browser', op: { do: 'upload', ref: 'e6', paths: [' a.png ', 'b/c.pdf'] } }],
  ['browser upload none', { name: 'browser', op: { do: 'upload', ref: 'e6', paths: [] } }],
  ['browser upload not array', { name: 'browser', op: { do: 'upload', ref: 'e6', paths: 'a.png' } }],
  ['browser upload blank path', { name: 'browser', op: { do: 'upload', ref: 'e6', paths: ['a', ' '] } }],
  ['browser upload eleven', { name: 'browser', op: { do: 'upload', ref: 'e6', paths: Array.from({ length: 11 }, (_, i) => `f${i}`) } }],
  ['browser upload long path', { name: 'browser', op: { do: 'upload', ref: 'e6', paths: [long(4097)] } }],
  ['browser wait text', { name: 'browser', op: { do: 'wait', for: 'text', value: ' Saved ' } }],
  ['browser wait gone timeout', { name: 'browser', op: { do: 'wait', for: 'gone', value: 'Loading', timeout: 25 } }],
  ['browser wait url', { name: 'browser', op: { do: 'wait', for: 'url', value: '/done', timeout: 1 } }],
  ['browser wait timeout 0', { name: 'browser', op: { do: 'wait', for: 'text', value: 'x', timeout: 0 } }],
  ['browser wait timeout 26', { name: 'browser', op: { do: 'wait', for: 'text', value: 'x', timeout: 26 } }],
  ['browser wait timeout fraction', { name: 'browser', op: { do: 'wait', for: 'text', value: 'x', timeout: 2.5 } }],
  ['browser wait timeout string', { name: 'browser', op: { do: 'wait', for: 'text', value: 'x', timeout: '5' } }],
  ['browser wait bad for', { name: 'browser', op: { do: 'wait', for: 'title', value: 'x' } }],
  ['browser wait blank', { name: 'browser', op: { do: 'wait', for: 'text', value: ' ' } }],
  ['browser dialog accept', { name: 'browser', op: { do: 'dialog', answer: 'accept' } }],
  ['browser dialog accept text', { name: 'browser', op: { do: 'dialog', answer: 'accept', text: ' me ' } }],
  ['browser dialog accept empty text', { name: 'browser', op: { do: 'dialog', answer: 'accept', text: '' } }],
  ['browser dialog dismiss drops text', { name: 'browser', op: { do: 'dialog', answer: 'dismiss', text: 'x' } }],
  ['browser dialog bad', { name: 'browser', op: { do: 'dialog', answer: 'ok' } }],
  ['browser dialog text not string', { name: 'browser', op: { do: 'dialog', answer: 'accept', text: 3 } }],
  ['browser screenshot full', { name: 'browser', op: { do: 'screenshot', full: true } }],
  ['browser screenshot full not true', { name: 'browser', op: { do: 'screenshot', full: 'yes' } }],
  ['browser appearance', { name: 'browser', op: { do: 'appearance', scheme: 'light' } }],
  ['browser appearance bad', { name: 'browser', op: { do: 'appearance', scheme: 'Dark' } }],
  ['browser device', { name: 'browser', op: { do: 'device', device: 'ipad-mini', landscape: true } }],
  ['browser device desktop landscape', { name: 'browser', op: { do: 'device', device: 'desktop', landscape: true } }],
  ['browser device bad', { name: 'browser', op: { do: 'device', device: 'iphone' } }],
  // PRD v1.365
  ['browser handoff', { name: 'browser', op: { do: 'handoff', text: ' Sign in, then continue ' } }],
  ['browser handoff blank', { name: 'browser', op: { do: 'handoff', text: ' ' } }],
  ['browser handoff 500', { name: 'browser', op: { do: 'handoff', text: long(500) } }],
  ['browser handoff 501', { name: 'browser', op: { do: 'handoff', text: long(501) } }]
]

const RESULTS: Array<[string, unknown]> = [
  ['ok', { ok: true, text: 'done' }],
  ['fail', { ok: false, failure: 'limit', text: 'too many' }],
  ['every failure', { ok: false, failure: 'wavi_unavailable', text: '' }],
  ['unknown failure', { ok: false, failure: 'nope', text: 'x' }],
  ['ok not boolean', { ok: 'yes', text: 'x' }],
  ['no text', { ok: true }],
  ['text not string', { ok: true, text: 5 }],
  ['not an object', 'ok'],
  ['array', [{ ok: true, text: 'x' }]],
  ['long text cut at 200000 units', { ok: true, text: long(200_005) }],
  ['cut inside a surrogate pair', { ok: true, text: `${long(199_999)}😀tail` }],
  ['extra keys dropped', { text: 'x', ok: false, failure: 'failed', extra: 1 }]
]

const DELIVERS: Array<[string, unknown]> = [
  ['ok', { sessionId: 's1', agent: 'claude', text: 'hi' }],
  ['codex thread', { sessionId: 's1', agent: 'codex', text: 'hi', agentSessionId: '019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8' }],
  ['thread too short', { sessionId: 's1', agent: 'codex', text: 'hi', agentSessionId: 'abc' }],
  ['thread with underscore', { sessionId: 's1', agent: 'codex', text: 'hi', agentSessionId: 'abcd_efgh' }],
  ['thread null', { sessionId: 's1', agent: 'codex', text: 'hi', agentSessionId: null }],
  ['shell agent', { sessionId: 's1', agent: 'shell', text: 'hi' }],
  ['bad session id', { sessionId: 's 1', agent: 'claude', text: 'hi' }],
  ['blank text', { sessionId: 's1', agent: 'claude', text: ' \n' }],
  ['text 64000', { sessionId: 's1', agent: 'claude', text: long(64_000) }],
  ['text 64001', { sessionId: 's1', agent: 'claude', text: long(64_001) }],
  ['text NUL', { sessionId: 's1', agent: 'claude', text: 'a\0' }],
  ['not an object', null]
]

const TITLES: Array<[string, string | null]> = [
  ['task\nsecond', null],
  ['  \n\n  first real  \nnext', null],
  ['', null],
  [' \n ', null],
  ['task', '  given   title '],
  ['task', ' \t '],
  ['a\r\nb', null],
  [long(81, 'x'), null],
  [long(80, 'x'), null],
  [long(100, '字'), null],
  [long(90, '😀'), null]
]

// [name, argv]: every branch of parseWaviArgv (the native `wavi`, WaviArgv.swift), plus flag spellings and stdin.
const ARGVS: Array<[string, string[]]> = [
  ['nothing', []],
  ['help word', ['help']],
  ['--help', ['ls', '--help']],
  ['-h', ['-h']],
  ['skill word', ['skill']],
  ['--skill wins', ['run', 'codex', 'x', '--skill']],
  ['run', ['run', 'dsh', 'Fix', 'the', 'bug']],
  ['run every flag', ['run', 'claude', 'Port it', '--model', 'claude-opus-5-5', '--title=Parser port', '--base', 'snapshot', '--ui', 'gui', '--task', '#7', '--json']],
  ['run stdin', ['run', 'codex', '-', '--title', 't']],
  ['run no agent', ['run']],
  ['run flag without value', ['run', 'codex', 'x', '--model']],
  ['run unknown flag', ['run', 'codex', 'x', '--offset', '3']],
  ['run unknown switch', ['run', 'codex', 'x', '--all']],
  ['--=x is a flag named =x', ['run', 'codex', 'x', '--=x']],
  ['empty value', ['run', 'codex', 'x', '--model=']],
  ['send', ['send', 's-1', 'please', 'fix']],
  ['send stdin', ['send', 's-1', '-']],
  ['report', ['report', 'done']],
  ['report stdin', ['report', '-']],
  ['ls', ['ls']],
  ['ls --all --json', ['ls', '--all', '--json']],
  ['adopt', ['adopt', 's-2', 'take', 'it']],
  ['tell', ['tell', 'pick', 'one']],
  ['read', ['read', 's-1']],
  ['read offset', ['read', 's-1', '--offset', '16000']],
  ['read offset blank', ['read', 's-1', '--offset', ' ']],
  ['read offset word', ['read', 's-1', '--offset', 'ten']],
  ['stop', ['stop', 's-1']],
  ['schedule every', ['schedule', 'check', 'CI', '--every', '30m']],
  ['schedule all', ['schedule', '-', '--daily', '09:00', '--weekdays', '10:00', '--at', '14:30', '--title', 'T', '--new', 'codex']],
  ['schedules', ['schedules']],
  ['unschedule', ['unschedule', 'sch-1']],
  ['task alone', ['task']],
  ['task add', ['task', 'add', 'New', 'card', '--parent', '3', '--body', 'b']],
  ['task add stdin title', ['task', 'add', '-']],
  ['task add stdin body', ['task', 'add', 'Title', '--body', '-']],
  ['task add both stdin', ['task', 'add', '-', '--body', '-']],
  ['task update', ['task', 'update', '4', '--note', 'n', '--title', 't', '--done', '--cancel']],
  ['task update unknown flag', ['task', 'update', '4', '--parent', '1']],
  ['task ls', ['task', 'ls', '--all']],
  ['task show', ['task', 'show', '#4']],
  ['task bad', ['task', 'move', '4']],
  ['switch on a command without it', ['task', 'show', '4', '--done', '--all']],
  ['browser open', ['browser', 'open', '5173']],
  ['browser plain ops', ['browser', 'snapshot']],
  ['browser click', ['browser', 'click', 'e12']],
  ['browser press', ['browser', 'press', 'Meta+a']],
  ['browser type', ['browser', 'type', 'e3', 'hello', 'there']],
  ['browser type stdin', ['browser', 'type', 'e3', '-']],
  ['browser eval', ['browser', 'eval', 'document.title']],
  ['browser eval stdin', ['browser', 'eval', '-']],
  ['browser none', ['browser']],
  ['browser bad', ['browser', 'zoom']],
  // PRD v1.364's subcommands, their flags and switches (only after `wavi browser`), and the refusals.
  ['browser screenshot', ['browser', 'screenshot']],
  ['browser screenshot full', ['browser', 'screenshot', '--full']],
  ['browser hover', ['browser', 'hover', 'e4']],
  ['browser scroll ref', ['browser', 'scroll', 'e40']],
  ['browser scroll edge', ['browser', 'scroll', 'bottom']],
  ['browser scroll not a ref', ['browser', 'scroll', 'e1234567']],
  ['browser scroll nothing', ['browser', 'scroll']],
  ['browser select', ['browser', 'select', 'e2', 'Dark', 'blue']],
  ['browser upload', ['browser', 'upload', 'e5', 'fixtures/a.txt', '/tmp/b.txt']],
  ['browser upload no files', ['browser', 'upload', 'e5']],
  ['browser wait text', ['browser', 'wait', 'Saved', 'at', 'noon']],
  ['browser wait gone timeout', ['browser', 'wait', '--gone', 'Loading', '--timeout', '3']],
  ['browser wait url', ['browser', 'wait', '--url=/more', '--timeout', 'x']],
  ['browser wait url and gone', ['browser', 'wait', '--gone', '--url', '/a']],
  ['browser dialog accept text', ['browser', 'dialog', 'accept', 'Wavi', 'here']],
  ['browser dialog dismiss', ['browser', 'dialog', 'dismiss']],
  ['browser appearance', ['browser', 'appearance', 'dark']],
  ['browser device landscape', ['browser', 'device', 'ipad-mini', '--landscape']],
  ['browser device', ['browser', 'device', 'desktop']],
  ['browser handoff', ['browser', 'handoff', 'Sign', 'in']],
  ['browser handoff stdin', ['browser', 'handoff', '-']],
  ['browser flag on the wrong op', ['browser', 'click', 'e1', '--full']],
  ['browser timeout on the wrong op', ['browser', 'click', 'e1', '--timeout', '3']],
  ['browser switch then flag order', ['browser', 'device', 'desktop', '--landscape', '--url', 'x']],
  ['browser flag elsewhere', ['run', 'claude', 't', '--full', 'x']],
  ['browser switch before browser', ['--landscape', 'browser', 'device', 'desktop']],
  // Edges where TS semantics are easy to miss: a flag with no name ends the unknown-flag check, an empty command is help,
  // numbers read as JavaScript's Number().
  ['empty flag name then unknown flag', ['ls', '--=x', '--bogus=1']],
  ['empty flag name then wrong switch', ['ls', '--=x', '--done']],
  ['browser empty flag name', ['browser', 'snapshot', '--=x']],
  ['empty command', ['']],
  ['offset hex', ['read', 's1', '--offset', '0x10']],
  ['timeout binary', ['browser', 'wait', 'x', '--timeout', '0b11']],
  ['offset next-line space', ['read', 's1', '--offset', '\u00855']],
  ['offset BOM', ['read', 's1', '--offset', '\ufeff5']],
  ['repeated flag', ['run', 'claude', 't', '--model', 'a', '--model', 'b']],
  ['unknown', ['dance']],
  ['unknown with quotes', ['a"b']]
]

const EVERY: unknown[] = ['30m', '2h', ' 10m ', '9m', '0h', '10080m', '10081m', '168h', '169h', '1234m', '12345m', 'm', '30', '30 m', '３０m', 30, null]

const REPORTS = ['[Wavi 派活报告]', '  [Wavi dispatch]', '　[Wavi', '[wavi', 'x [Wavi', '', '[Wav']

const SESSION_IDS: string[] = ['s1', 'a.b:c_d-e', '', ' ', 'a/b', '..', long(128, 'x'), long(129, 'x'), 'é']

const PROMPT = 'Line one "quoted" \\ back\nline two'

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

function compute() {
  const uis: SessionUi[] = ['cli', 'gui']
  return withoutRepeatedCases({
    note: 'Generated by src/shared/dispatch.vectors.test.ts from src/shared/dispatch.ts. Raw inputs and outputs are JSON text (JSON.stringify); lengths are UTF-16 units.',
    parseWaviCommand: COMMANDS.map(([name, raw]) => {
      const parsed = parseWaviCommand(raw)
      return {
        name,
        input: JSON.stringify(raw),
        out: JSON.stringify(parsed),
        ...(parsed.ok ? { responseMs: responseMsFor(parsed.command) } : {})
      }
    }),
    parseWaviArgv: ARGVS.map(([name, argv]) => ({ name, argv, out: JSON.stringify(parseWaviArgv(argv)) })),
    waviHelp: WAVI_HELP,
    waviSkill: WAVI_SKILL,
    parseWaviResult: RESULTS.map(([name, raw]) => {
      // A cut inside a surrogate pair leaves a lone half, which a Swift String holds as U+FFFD.
      const result = swiftStrings(parseWaviResult(raw)) as WaviResult | null
      return { name, input: JSON.stringify(raw), out: result ? JSON.stringify(result) : null, output: result ? waviOutput(result) : null }
    }),
    parseDeliverRequest: DELIVERS.map(([name, raw]) => {
      const request = parseDeliverRequest(raw)
      return { name, input: JSON.stringify(raw), out: request ? JSON.stringify(request) : null }
    }),
    agents: AGENTS.map((agent) => ({
      agent,
      reportChannel: reportChannelOf(agent),
      turnEndEstimated: turnEndEstimated(agent),
      systemPromptArgs: systemPromptArgs(agent, PROMPT)
    })),
    kinds: KINDS.flatMap((kind) =>
      uis.map((ui) => ({
        kind,
        ui,
        canLead: canLead(kind, ui),
        canLeadCard: canLeadCard(kind, ui),
        leaderLaunchArgs: leaderLaunchArgs(kind, '/private/tmp/wavi-501-abc/s "1"'),
        leaderLaunchArgsNoDir: leaderLaunchArgs(kind, null),
        leaderBlock: [false, true].map((sandbox) => ({
          codexSandboxMode: sandbox,
          zh: inLang('zh', () => leaderBlock(kind, ui, { codexSandboxMode: sandbox })),
          en: inLang('en', () => leaderBlock(kind, ui, { codexSandboxMode: sandbox }))
        })),
        leaderBlockNoCheck: inLang('en', () => leaderBlock(kind, ui, null))
      }))
    ),
    titleFor: TITLES.map(([task, title]) => ({ task, title, out: titleFor(task, title ?? undefined) })),
    parseEvery: EVERY.map((raw) => ({ input: JSON.stringify(raw), out: parseEvery(raw) })),
    looksLikeReport: REPORTS.map((text) => ({ text, out: looksLikeReport(text) })),
    isSessionIdText: SESSION_IDS.map((text) => ({ text, out: isSessionIdText(text) }))
  })
}

describe('dispatch vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
