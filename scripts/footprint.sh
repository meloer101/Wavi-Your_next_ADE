#!/bin/bash
# Sum phys_footprint (what Activity Monitor calls "Memory") over processes and all their descendants.
#
#   scripts/footprint.sh [-x <regex>]... <process-name-or-pid>...
#
# A number is a pid. A name matches the executable's file name exactly; when nothing matches exactly it is
# an extended regex matched against the full command line, so `pty-daemon.js` finds a daemon run as `Wavi …/pty-daemon.js`.
# `-x <regex>` leaves out every process whose command line matches (with its subtree), e.g. `-x '^claude '`
# to count Wavi's own processes and not the agents its daemon runs.
#
# Prints one line per process (pid, ppid, MB, command) and the total in MB. Read-only: it never signals a
# process. `footprint` reads processes of the same user without sudo.
set -euo pipefail

excludes=()
targets=()
while [ $# -gt 0 ]; do
  case "$1" in
    -x)
      excludes+=("$2")
      shift 2
      ;;
    -h | --help)
      sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      targets+=("$1")
      shift
      ;;
  esac
done
if [ ${#targets[@]} -eq 0 ]; then
  echo "usage: $0 [-x <regex>]... <process-name-or-pid>..." >&2
  exit 2
fi

# One snapshot of the process table: pid ppid command.
table=$(ps -axo pid=,ppid=,command=)

# Executable path per pid (ps's comm is the full path on macOS; it can contain spaces).
comms=$(ps -axo pid=,comm=)

# pgrep skips some processes (it missed a daemon whose arguments contain non-ASCII paths), so match here.
roots=()
for t in "${targets[@]}"; do
  if [[ "$t" =~ ^[0-9]+$ ]]; then
    roots+=("$t")
    continue
  fi
  found=$(FP_T="$t" awk '{ p = $1; sub(/^ *[0-9]+ +/, ""); n = $0; sub(/.*\//, "", n); if (n == ENVIRON["FP_T"]) print p }' <<<"$comms")
  [ -z "$found" ] && found=$(FP_T="$t" FP_SELF=$$ awk '{ p = $1; sub(/^ *[0-9]+ +[0-9]+ +/, ""); if (p != ENVIRON["FP_SELF"] && $0 ~ ENVIRON["FP_T"] && $0 !~ /footprint\.sh/) print p }' <<<"$table")
  if [ -z "$found" ]; then
    echo "no process matches: $t" >&2
    continue
  fi
  while read -r p; do roots+=("$p"); done <<<"$found"
done
[ ${#roots[@]} -eq 0 ] && exit 1

# Roots plus all descendants, minus excluded subtrees, without duplicates. Our own shell is never counted.
pids=$(
  FP_ROOTS="${roots[*]}" FP_SELF=$$ FP_EXCL="$(printf '%s\n' "${excludes[@]+"${excludes[@]}"}")" \
    awk '
    BEGIN { n = split(ENVIRON["FP_ROOTS"], r, " "); m = split(ENVIRON["FP_EXCL"], ex, "\n"); self = ENVIRON["FP_SELF"] }
    {
      pid = $1; ppid = $2; $1 = ""; $2 = ""; sub(/^ +/, "")
      parent[pid] = ppid; cmd[pid] = $0; order[++count] = pid
    }
    function excluded(p,   i) {
      for (i = 1; i <= m; i++) if (ex[i] != "" && cmd[p] ~ ex[i]) return 1
      return 0
    }
    END {
      for (i = 1; i <= n; i++) if (r[i] in cmd && !excluded(r[i])) keep[r[i]] = 1
      changed = 1
      while (changed) {
        changed = 0
        for (i = 1; i <= count; i++) {
          p = order[i]
          if (!(p in keep) && (parent[p] in keep) && !excluded(p)) { keep[p] = 1; changed = 1 }
        }
      }
      for (p in keep) if (p != self) print p
    }' <<<"$table" | sort -n
)
[ -z "$pids" ] && exit 1

args=()
while read -r p; do args+=(-p "$p"); done <<<"$pids"
# Processes can exit between ps and footprint; footprint skips them and reports the rest.
raw=$(footprint -f bytes --noCategories "${args[@]}" 2>/dev/null || true)

printf '%s\n' "$raw" | FP_TABLE="$table" awk '
  BEGIN {
    n = split(ENVIRON["FP_TABLE"], lines, "\n")
    for (i = 1; i <= n; i++) {
      l = lines[i]; sub(/^ +/, "", l)
      split(l, f, " "); pid = f[1]; ppid = f[2]
      c = l; sub(/^[0-9]+ +[0-9]+ +/, "", c)
      parent[pid] = ppid; cmd[pid] = substr(c, 1, 110)
    }
    printf "%8s %8s %10s  %s\n", "PID", "PPID", "MB", "COMMAND"
  }
  /^[^ ].*\[[0-9]+\]: / { match($0, /\[[0-9]+\]/); cur = substr($0, RSTART + 1, RLENGTH - 2) }
  /phys_footprint:/ && cur != "" {
    mb = $2 / 1048576; total += mb; count++
    printf "%8s %8s %10.1f  %s\n", cur, parent[cur], mb, cmd[cur]
    cur = ""
  }
  END { printf "%8s %8s %10.1f  %d processes\n", "TOTAL", "", total, count }'
