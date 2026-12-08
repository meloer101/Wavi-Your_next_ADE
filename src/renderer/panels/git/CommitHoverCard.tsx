// The card beside a commit row of the Git graph (PRD F17 v1.303, Figma 134A / 134A′): subject, body, author with the
// agents that co-wrote it, sha with copy and the parents, and the files it changed. The row's own data draws at once;
// body, co-authors and files come from one `git show` (cached by sha) and fill in when it answers.
import { useEffect, useState, type RefObject } from 'react'
import { shortAgentName } from '@shared/agents'
import type { GitCommit, GitCommitDetail } from '@shared/git-graph/log'
import { defineMessages } from '@shared/i18n'
import { CopyButton } from '../../gui/CopyButton'
import { HoverCard } from '../../gui/HoverCard'
import { AgentIcon } from '../../ui/AgentIcon'
import { useMessages } from '../../ui/i18n'
import { agentOfCoAuthor, cardTime } from './graph-model'
import { readCommitDetail } from './store'
import styles from './GitHoverCard.module.css'

const M = defineMessages({
  zh: {
    coAuthored: (name: string) => `${name} 合写`,
    copySha: '复制完整 SHA',
    parent: '父提交',
    files: (n: number) => `改动 ${n} 个文件`,
    binary: '二进制',
    more: (n: number) => `还有 ${n} 个`,
    unreadable: '无法读取改动'
  },
  en: {
    coAuthored: (name: string) => `with ${name}`,
    copySha: 'Copy full SHA',
    parent: 'Parent',
    files: (n: number) => `${n} ${n === 1 ? 'file' : 'files'} changed`,
    binary: 'Binary',
    more: (n: number) => `${n} more`,
    unreadable: "Can't read the changes"
  }
})

/** Files listed on the card; the rest is counted. */
const LISTED_FILES = 5

const short = (hash: string, length: number): string => hash.slice(0, length)

interface Props {
  commit: GitCommit
  root: string
  anchor: RefObject<HTMLElement | null>
  hover: { onPointerEnter(): void; onPointerLeave(): void }
  onClose(): void
}

export function CommitHoverCard({ commit, root, anchor, hover, onClose }: Props) {
  const m = useMessages(M)
  // Read when the card opens (the caller keys it by commit): the year check does not tick while it is open.
  const [now] = useState(Date.now)
  // undefined = reading; null = unreadable.
  const [detail, setDetail] = useState<GitCommitDetail | null | undefined>(undefined)
  useEffect(() => {
    let live = true
    void readCommitDetail(root, commit.hash).then((value) => live && setDetail(value))
    return () => {
      live = false
    }
  }, [root, commit.hash])

  const files = detail?.files ?? []
  return (
    <HoverCard anchor={anchor} besideClosest='[data-region="panel"]' hover={hover} onClose={onClose} className={styles.commit} testId="commit-card">
      <p className={`${styles.text} ${styles.subject}`} data-testid="commit-card-subject">
        {commit.subject}
      </p>
      {detail?.body && <p className={`${styles.text} ${styles.body}`}>{detail.body}</p>}
      <div className={styles.hairline} />
      <div className={styles.row}>
        <span className={`${styles.shrink} ${styles.secondary}`}>{commit.author}</span>
        {detail && detail.coAuthors.length > 0 && (
          <span className={styles.coAuthors} data-testid="commit-card-coauthors">
            {detail.coAuthors.map((person, i) => {
              const agent = agentOfCoAuthor(person.name, person.email)
              return (
                <span key={`${person.name}\0${person.email}`} className={styles.coAuthor}>
                  {i > 0 && <span aria-hidden>·</span>}
                  {agent && <AgentIcon kind={agent} size={14} />}
                  <span>{m.coAuthored(agent ? shortAgentName(agent) : person.name || person.email)}</span>
                </span>
              )
            })}
          </span>
        )}
        <span className={styles.spacer} />
        <span className={`${styles.mono} ${styles.noShrink}`}>{cardTime(commit.time, now)}</span>
      </div>
      <div className={styles.row}>
        <span className={`${styles.mono} ${styles.secondary} ${styles.noShrink}`} data-testid="commit-card-sha">
          {short(commit.hash, 8)}
        </span>
        <CopyButton text={commit.hash} label={m.copySha} />
        <span className={styles.spacer} />
        {commit.parents.length > 0 && (
          <>
            <span className={styles.noShrink}>{m.parent}</span>
            <span className={`${styles.mono} ${styles.noShrink}`}>{commit.parents.map((p) => short(p, 7)).join(' ')}</span>
          </>
        )}
      </div>
      {detail === null && (
        <>
          <div className={styles.hairline} />
          <div className={styles.row}>{m.unreadable}</div>
        </>
      )}
      {detail && files.length > 0 && (
        <div data-testid="commit-card-files">
          <div className={styles.hairline} />
          <div className={styles.row}>
            <span className={styles.secondary}>{m.files(files.length)}</span>
            <span className={styles.spacer} />
            <span className={styles.add}>+{detail.total.added}</span>
            <span className={styles.del}>−{detail.total.removed}</span>
          </div>
          {files.slice(0, LISTED_FILES).map((file) => (
            <div key={file.path} className={`${styles.row} ${styles.fileRow}`}>
              <span className={styles.path} title={file.path}>
                {file.path}
              </span>
              {file.binary ? (
                <span className={styles.fileCount}>{m.binary}</span>
              ) : (
                <>
                  <span className={styles.fileCount}>+{file.added}</span>
                  <span className={styles.fileCount}>−{file.removed}</span>
                </>
              )}
            </div>
          ))}
          {files.length > LISTED_FILES && <div className={`${styles.row} ${styles.fileRow}`}>{m.more(files.length - LISTED_FILES)}</div>}
        </div>
      )}
    </HoverCard>
  )
}
