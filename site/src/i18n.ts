/* Page copy in both languages. English is the default (served at "/"); Chinese lives at "/zh/".
   The page is website v3 (PRD v1.282, Figma S8 2189:2): every user-visible string of the page is here, once per language.
   The drawn Wavi windows keep their own English text in both languages; it lives in src/scripts/home/ with the drawings.
   Agent names are the products' own names, the same in both languages, and live in agent-marks.ts with the marks. */

export type Lang = 'en' | 'zh'

/** The sections that carry a drawing, in page order; also their anchors and the keys of `copy.features`. */
export const FEATURE_IDS = ['dispatch', 'board', 'radar', 'panes', 'modes', 'ship', 'daemon', 'phone'] as const
export type FeatureId = (typeof FEATURE_IDS)[number]

/** One feature section: the heading as lines, the note, the tab names of a pair of drawings, the tag beside the heading. */
export interface Feature {
  title: string[]
  text: string
  /** Names of the tabs when the section shows two drawings (the first drawing's still is what shows without JavaScript). */
  tabs?: [string, string]
  tag?: string
  /** Alt text of the section's still. */
  alt: string
}

export interface Faq {
  q: string
  a: string
}

export interface Copy {
  htmlLang: string
  meta: { title: string; description: string }
  skip: string
  nav: {
    label: string
    /** Label and the id of the section it jumps to. */
    links: [label: string, id: string][]
    other: string
    otherLabel: string
    github: string
    download: string
  }
  hero: { title: string[]; sub: string; download: string; github: string; note: string; alt: string }
  marquee: { label: string[]; terminal: string }
  features: Record<FeatureId, Feature>
  faq: { title: string; items: Faq[] }
  footer: { title: string[]; download: string; github: string; note: string }
}

const en: Copy = {
  htmlLang: 'en',
  meta: {
    title: 'Wavi — Probably the best ADE for next-generation vibe coding',
    description:
      'Run Claude Code, Codex and 17 more coding agents at once, each in its own worktree. Watch them on one board, ship from one window. Free, open source, for Mac.'
  },
  skip: 'Skip to content',
  nav: {
    label: 'Sections',
    links: [
      ['Agents', 'dispatch'],
      ['Board', 'board'],
      ['Windows', 'panes'],
      ['GitHub', 'ship'],
      ['FAQ', 'faq']
    ],
    other: '中文',
    otherLabel: '切换到中文',
    github: 'GitHub',
    download: 'Download'
  },
  hero: {
    title: ['Hand your tasks to', 'your own agent army.'],
    sub: 'Run Claude Code, Codex and 17 more CLIs at once, each in its own worktree. Watch them all on one board. Ship from one window.',
    download: 'Download for Mac',
    github: 'Star on GitHub',
    note: 'Free and open source · Apple silicon · Also for Intel',
    alt: 'The Wavi window: one task is split into pieces that go to Claude Code, Codex and Gemini, each on its own branch.'
  },
  marquee: { label: ['Runs the agents', 'you already pay for'], terminal: 'Terminal' },
  features: {
    dispatch: {
      title: ['One task,', 'many hands.'],
      text: 'Ask one agent to split the job. Each piece goes to Codex, Gemini or any of the nineteen, on a branch of its own. The reports come back to you.',
      tabs: ['Dispatch', 'Agent teams'],
      alt: 'A Wavi session splits a task into three pieces that are sent to Claude Code, Codex and Gemini CLI; their reports come back to it.'
    },
    board: {
      title: ['Who’s waiting?'],
      text: 'Running, done, stuck: each has its own shape and its own words. Only the session waiting on you lights up. ⌘J takes you there.',
      alt: 'The Wavi board: sessions sorted into Running, Needs you and Done, with the one that needs an answer highlighted.'
    },
    radar: {
      title: ['See the clash', 'before the merge.'],
      text: 'Every session works in its own worktree. While they run, Wavi compares their changes and marks any two that clash. No surprises at merge time.',
      alt: 'The Wavi worktree list: two sessions that changed the same file are marked as a conflict before any merge.'
    },
    panes: {
      title: ['A pane for', 'every task.'],
      text: 'Drag a session into the window to split it. Pull a pane out and it becomes a window of its own.',
      alt: 'One Wavi window split into panes, each showing a different session.'
    },
    modes: {
      title: ['Terminal or chat,', 'per session.'],
      text: 'Show each session as the agent’s own terminal, or as a chat that folds tool calls into one line. Mix both in one window.',
      alt: 'One Wavi window with a session drawn as the agent’s terminal next to a session drawn as a chat.'
    },
    ship: {
      title: ['One button', 'to ship.'],
      text: 'Commit, push, create the PR, merge. The button in the session header takes one step per click, and you can take back a PR after you create it. Or let Wavi pick up GitHub issues for you.',
      tabs: ['One button', 'GitHub'],
      alt: 'A bead walks a rail from Changes to Commit, Push, Create PR and Merge while the branch graph above it follows.'
    },
    daemon: {
      title: ['Quit.', 'They keep going.'],
      text: 'Agents run outside the window, so quitting Wavi stops nothing. Reopen it and each session is as far along as it got. Hit a usage limit? Tell it to carry on when the limit resets.',
      alt: 'Wavi is quit from the Dock while the sessions keep running; reopened, each session is as far along as it got.'
    },
    phone: {
      title: ['Answer from', 'your pocket.'],
      tag: 'Coming soon',
      text: 'Pair your iPhone with Wavi once, by code, over an encrypted link. Your sessions come with you. When one needs an answer, give it on the phone.',
      alt: 'An iPhone paired with Wavi by a code shows the Mac’s sessions, and the one that needs you is answered on the phone.'
    }
  },
  faq: {
    title: 'Questions',
    items: [
      {
        q: 'Which agents does Wavi run?',
        a: 'Claude Code, Codex, Gemini CLI, OpenCode, Qwen Code, Pi, Copilot CLI, Cursor Agent, Grok, Kimi Code, Droid, Amp, Kiro, Crush, Goose, Cline, Antigravity, Auggie and CodeBuddy. Anything else that runs in a terminal runs in a plain terminal session.'
      },
      { q: 'Do I need new subscriptions?', a: 'No. Wavi runs the CLIs you already have, signed in with your own accounts.' },
      {
        q: 'What happens to a session when I quit?',
        a: 'It keeps running. A background process holds every agent. Open Wavi again and each session is as far along as it got.'
      },
      {
        q: 'Does each agent get its own copy of the repo?',
        a: 'Yes, a git worktree on its own branch. Wavi compares the worktrees and shows conflicts before you merge.'
      },
      { q: 'Which Macs does it run on?', a: 'Apple silicon and Intel Macs.' }
    ]
  },
  footer: {
    title: ['Simple words.', 'The right team.'],
    download: 'Download for Mac',
    github: 'Star on GitHub',
    note: 'Free and open source · Apple silicon · Also for Intel'
  }
}

const zh: Copy = {
  htmlLang: 'zh-CN',
  meta: {
    title: 'Wavi — 大概是下一代 vibe coding 最好的 ADE',
    description:
      'Claude Code、Codex 和另外 17 家 CLI 同时开工，各在各的 worktree 里。一块看板看全部，一个窗口交付。Wavi 是 Mac 上免费开源的 coding 终端。'
  },
  skip: '跳到正文',
  nav: {
    label: '页面导航',
    links: [
      ['Agent', 'dispatch'],
      ['看板', 'board'],
      ['多窗口', 'panes'],
      ['GitHub', 'ship'],
      ['常见问题', 'faq']
    ],
    other: 'EN',
    otherLabel: 'Switch to English',
    github: 'GitHub',
    download: '下载'
  },
  hero: {
    title: ['把任务交给', '你自己的 agent 军团。'],
    sub: 'Claude Code、Codex 和另外 17 家 CLI 同时开工，各在各的 worktree 里。一块看板看全部，一个窗口交付。',
    download: '下载 Mac 版',
    github: '在 GitHub 上 Star',
    note: '免费开源 · Apple 芯片 · 也有 Intel 版',
    alt: 'Wavi 窗口：一个任务被拆成几块，交给 Claude Code、Codex 和 Gemini，每块在自己的分支上。'
  },
  marquee: { label: ['直接用你已经付费的 agent'], terminal: 'Terminal' },
  features: {
    dispatch: {
      title: ['一个任务，几双手。'],
      text: '让一个 agent 拆活。每块交给 Codex、Gemini 或十九家里的任意一家，各走各的分支。报告回到你这里。',
      tabs: ['派活', 'Agent teams'],
      alt: 'Wavi 会话把一个任务拆成三块，分别交给 Claude Code、Codex 和 Gemini CLI，它们的报告回到这个会话。'
    },
    board: {
      title: ['谁在等你？'],
      text: '运行中、已完成、卡住了：形状和文字都不一样。只有等你的那个会亮，按 ⌘J 直接跳过去。',
      alt: 'Wavi 看板：会话按状态分成运行中、等你和已完成，需要回答的那个高亮。'
    },
    radar: {
      title: ['合并之前，先看见冲突。'],
      text: '每个会话在自己的 worktree 里干活。它们跑的时候，Wavi 一直比对彼此的改动，有冲突当场标出来。合并时没有意外。',
      alt: 'Wavi 的 worktree 列表：改了同一个文件的两个会话，在合并之前就被标为冲突。'
    },
    panes: {
      title: ['一个任务，一格窗口。'],
      text: '把会话拖进窗口就分屏。把一格拖出去，它就成了独立窗口。',
      alt: '一个 Wavi 窗口分成几格，每格显示一个不同的会话。'
    },
    modes: {
      title: ['终端还是聊天，每个会话自己选。'],
      text: '每个会话可以显示成 agent 原本的终端，也可以显示成聊天，工具调用折成一行。一个窗口里可以混着用。',
      alt: '一个 Wavi 窗口里，一个会话显示为 agent 的终端，旁边一个会话显示为聊天。'
    },
    ship: {
      title: ['一个按钮交付。'],
      text: '提交、推送、创建 PR、合并。会话头的按钮点一下走一步，建好的 PR 也能撤回。还可以让 Wavi 自动领 GitHub issue。',
      tabs: ['一个按钮', 'GitHub'],
      alt: '一颗珠子沿轨道从改动走到提交、推送、创建 PR 和合并，上方的分支图随之变化。'
    },
    daemon: {
      title: ['退出了，它们还在跑。'],
      text: 'agent 在窗口之外运行，退出 Wavi 不会打断任何一个。再打开，每个会话的进度都在。额度用完了？让它等重置后接着干。',
      alt: '从 Dock 退出 Wavi，会话继续运行；重新打开后，每个会话的进度都在。'
    },
    phone: {
      title: ['在口袋里回复。'],
      tag: '即将推出',
      text: '用配对码把 iPhone 和 Wavi 配一次，走加密连接。会话跟着你走，等你的那个，在手机上直接回。',
      alt: '用配对码和 Wavi 配好的 iPhone 显示 Mac 上的会话，等你的那个直接在手机上回复。'
    }
  },
  faq: {
    title: '常见问题',
    items: [
      {
        q: 'Wavi 能跑哪些 agent？',
        a: 'Claude Code、Codex、Gemini CLI、OpenCode、Qwen Code、Pi、Copilot CLI、Cursor Agent、Grok、Kimi Code、Droid、Amp、Kiro、Crush、Goose、Cline、Antigravity、Auggie 和 CodeBuddy。其他能在终端里跑的，在普通终端会话里跑。'
      },
      { q: '需要另外订阅吗？', a: '不需要。Wavi 启动的是你已经装好的 CLI，用的是你自己的账号。' },
      { q: '退出之后会话怎么样？', a: '继续跑。所有 agent 由一个后台进程托管。再打开 Wavi，每个会话的进度都在。' },
      {
        q: '每个 agent 都有自己的一份仓库吗？',
        a: '有。每个 agent 一个 git worktree，在自己的分支上。Wavi 比对各个 worktree，合并前显示冲突。'
      },
      { q: '支持哪些 Mac？', a: 'Apple 芯片和 Intel 的 Mac。' }
    ]
  },
  footer: {
    title: ['话不多。', '队伍刚好。'],
    download: '下载 Mac 版',
    github: '在 GitHub 上 Star',
    note: '免费开源 · Apple 芯片 · 也有 Intel 版'
  }
}

export const copy: Record<Lang, Copy> = { en, zh }

/** Path of the same page in the other language, relative to the site base. */
export const otherPath = (lang: Lang): string => (lang === 'en' ? 'zh/' : '')
