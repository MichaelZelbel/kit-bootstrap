#!/usr/bin/env bash
# =============================================================================
# kit-bootstrap / agent-cage.sh
#
# Keeps an AI agent from taking a Linux server down by accident.
#
# WHY: on 2026-09-21 an AI agent sent this over SSH while debugging:
#     D=$(dirname $(readlink -f $(which hermes))); grep -rln repair-attempts $D/.. ...
# `which hermes` found nothing, so $D was empty and `$D/..` became `/..`: the whole
# filesystem, including /proc, which has no end. The agent's tool gave up after two
# minutes and closed the connection, but closing an SSH connection does not stop what it
# started. The grep held a CPU core for 5.4 days until the hosting company throttled the
# server. Agents will write commands like that again; rules telling them not to do not
# hold. So the SERVER draws the line, for every command an agent runs:
#
#   agent-cage      runs one command in its own cage: at most one CPU core (--cpu), and
#                   ended, with everything it started, after a maximum time (--max, default
#                   1h), whoever is still waiting
#   agent.slice     where every cage lives: all of them together get at most three quarters
#                   of the machine, and the real services win when the CPU is contended
#   agent-cage-ssh  forced command for an agent's SSH key: every remote command goes
#                   through agent-cage. Interactive logins and file copies are untouched.
#   agent-cage-shell  a SHELL= for a crontab whose every job is agent work: each job then
#                   runs through agent-cage (limit AGENT_CAGE_MAX, default 2h)
#   agent-cage-watch  every 10 minutes: stops busy leftovers of closed SSH sessions and
#                   busy children of watched agent services (a process over REAP_PCT of a
#                   core for longer than REAP_MIN_AGE), and warns when the whole machine
#                   stays busy for an hour.
#
# Anything meant to outlive the cage is started deliberately with `systemd-run`.
# The cage protects against accidents, not against an agent that sets out to remove it:
# an agent with root can uninstall anything. It needs systemd (every mainstream VPS image).
#
# Usage (as root):
#   agent-cage.sh install [--notify CMD]    install or refresh; safe to run again
#   agent-cage.sh cage-key FILE MATCH [--max 8h]  route the key(s) in authorized_keys FILE
#                                           whose line contains MATCH through the cage
#                                           (a command's time limit: 1h unless --max)
#   agent-cage.sh watch-unit GLOB           also watch the children of these services
#                                           (e.g. 'hermes-gateway*.service')
#   agent-cage.sh check                     is every piece in place (exit 1 if not)
#   agent-cage.sh selftest                  replay a runaway command, prove it is stopped
#   agent-cage.sh uninstall
#
# Products that install agents on a server: copy this file into the package (pin a tag
# and its SHA-256), run `install`, `cage-key` for each agent key you add, `watch-unit` for
# each agent service, and put `agent-cage --max <time> --` in front of every scheduled
# agent run. Test with `selftest`.
# =============================================================================
set -u

AGENT_CAGE_VERSION="1.0.3"
CONF_DIR=/etc/agent-cage
CONF="$CONF_DIR/config"
BIN=/usr/local/bin/agent-cage
SSH_BIN=/usr/local/sbin/agent-cage-ssh
SHELL_BIN=/usr/local/sbin/agent-cage-shell
WATCH_BIN=/usr/local/sbin/agent-cage-watch
SLICE=/etc/systemd/system/agent.slice
UNIT_DIR=/etc/systemd/system

_say() { printf '[agent-cage] %s\n' "$*"; }
_die() { printf '[agent-cage] stop: %s\n' "$*" >&2; exit 1; }
_need_root() { [ "$(id -u)" -eq 0 ] || _die "run as root"; }
_need_systemd() { [ -d /run/systemd/system ] || _die "this machine does not run systemd"; }

# --- config ------------------------------------------------------------------
_conf_get() { # key default
  local v
  v=$(sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" "$CONF" 2>/dev/null | tail -1)
  printf '%s' "${v:-$2}"
}
_conf_set() { # key value
  mkdir -p "$CONF_DIR"; touch "$CONF"
  local tmp; tmp=$(mktemp)
  grep -v "^$1=" "$CONF" >"$tmp" || true
  printf '%s="%s"\n' "$1" "$2" >>"$tmp"
  cat "$tmp" >"$CONF"; rm -f "$tmp"
}

# --- the pieces --------------------------------------------------------------
_write_slice() {
  local ncpu quota
  ncpu=$(nproc 2>/dev/null || echo 1)
  quota=$(( ncpu * 75 ))
  cat >"$SLICE" <<EOF
# Installed by agent-cage.sh $AGENT_CAGE_VERSION (kit-bootstrap). Every command an AI agent
# runs on this machine lands here. Each one is capped on its own (agent-cage --cpu, one core
# by default); this is only the net under all of them together: three quarters of the CPU
# ($ncpu cores), a lower share than the services when the CPU is contended, and memory is
# reclaimed from them first.
#
# Not half the machine, and not the only cap: on 2026-09-27 a single runaway in a slice
# capped at one core (of two) starved every other agent job in it and cron piled up.
[Unit]
Description=Commands run by AI agents (agent-cage)
Before=slices.target

[Slice]
CPUQuota=${quota}%
CPUWeight=50
MemoryHigh=50%
MemoryMax=75%
TasksMax=4096
EOF
}

_write_cage() {
  cat >"$BIN" <<'EOF'
#!/bin/bash
# agent-cage: run a command the way every AI agent's command on this server runs: in its
# own cage in agent.slice, at most --cpu of the processor (default 100% = one core) and
# ended, with everything it started, after --max (default 1h), even when nobody is waiting.
#   agent-cage [--max 1h] [--cpu 100%] [--] command [args...]
#   agent-cage [--max 1h] [--cpu 100%] -c 'shell command'
# Installed by kit-bootstrap/agent-cage.sh. Something meant to outlive the cage is started
# deliberately with systemd-run.
set -u
max="${AGENT_CAGE_MAX:-1h}"
cpu="${AGENT_CAGE_CPU:-100%}"
while [ $# -gt 0 ]; do
  case "$1" in
    --max) max="${2:?--max needs a time, e.g. 30m}"; shift 2 ;;
    --max=*) max="${1#--max=}"; shift ;;
    --cpu) cpu="${2:?--cpu needs a share, e.g. 50%}"; shift 2 ;;
    --cpu=*) cpu="${1#--cpu=}"; shift ;;
    -c) set -- /bin/bash -c "${2:?-c needs a command}"; break ;;
    --) shift; break ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { echo "usage: agent-cage [--max 1h] [--] command..." >&2; exit 2; }
# Already caged (an agent inside the cage calling it again): keep the first clock, so a caged
# command cannot buy itself more time. AGENT_CAGE_NEW=1 (the selftest) asks for a fresh cage.
case "$(cat /proc/self/cgroup 2>/dev/null)" in
  *"/agent.slice/"*) [ "${AGENT_CAGE_NEW:-}" = 1 ] || exec "$@" ;;
esac
if [ "$(id -u)" -eq 0 ] && [ -d /run/systemd/system ]; then
  exec systemd-run --quiet --scope --collect --slice=agent.slice \
    --unit="agent-$(date +%s)-$$-$RANDOM" -p RuntimeMaxSec="$max" -p CPUQuota="$cpu" -- "$@"
fi
# A normal user cannot join the system slice. The time limit still holds: timeout ends the
# command's whole process group, and nice keeps it behind the real services.
exec timeout --kill-after=30s "$max" nice -n 10 "$@"
EOF
  chmod 755 "$BIN"
}

_write_ssh() {
  cat >"$SSH_BIN" <<'EOF'
#!/bin/sh
# agent-cage-ssh: forced command for an AI agent's SSH key (authorized_keys command=...).
# A remote command runs through agent-cage, so it ends even after the agent has hung up.
# An interactive login and a file copy (sftp) behave exactly as without it.
# Installed by kit-bootstrap/agent-cage.sh.
cmd="${SSH_ORIGINAL_COMMAND:-}"
shell="${SHELL:-/bin/bash}"
case "$cmd" in
  "") exec "$shell" -l ;;
  sftp|internal-sftp|*/sftp-server|*/sftp-server\ *)
    for s in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/ssh/sftp-server; do
      [ -x "$s" ] && exec "$s"
    done
    echo "agent-cage-ssh: no sftp-server found" >&2; exit 1 ;;
esac
exec /usr/local/bin/agent-cage --max "${AGENT_CAGE_SSH_MAX:-1h}" -- "$shell" -c "$cmd"
EOF
  chmod 755 "$SSH_BIN"
}

_write_shell() {
  cat >"$SHELL_BIN" <<'EOF'
#!/bin/sh
# agent-cage-shell: put SHELL=/usr/local/sbin/agent-cage-shell at the top of a crontab whose
# every job is agent work, and each job runs through agent-cage. Cron calls $SHELL -c "job".
# The time limit is AGENT_CAGE_MAX (a crontab line of its own), 2h when unset.
# Installed by kit-bootstrap/agent-cage.sh.
exec /usr/local/bin/agent-cage --max "${AGENT_CAGE_MAX:-2h}" -- /bin/sh "$@"
EOF
  chmod 755 "$SHELL_BIN"
}

_write_watch() {
  cat >"$WATCH_BIN" <<'EOF'
#!/bin/bash
# agent-cage-watch: the net under the cage. Runs every 10 minutes (agent-cage-watch.timer).
# 1. Stops a BUSY process (over REAP_PCT of one core since the last run, older than
#    REAP_MIN_AGE) that is a leftover of a closed login session, or a child of a watched
#    agent service (WATCH_UNITS; the service's own main process is never touched).
#    Idle leftovers cost nothing and may be wanted, so they stay.
# 2. Warns through NOTIFY_CMD when the whole machine stays above WARN_PCT for WARN_RUNS
#    runs in a row, naming the three busiest processes. At most once a day.
# Silence is normal. Log: /var/log/agent-cage.log. Config: /etc/agent-cage/config.
# Installed by kit-bootstrap/agent-cage.sh.
set -u
REAP_PCT=50; REAP_MIN_AGE=3600; WARN_PCT=80; WARN_RUNS=6; WATCH_UNITS=""; NOTIFY_CMD=""
[ -r /etc/agent-cage/config ] && . /etc/agent-cage/config
DRY="${DRY_RUN:-0}"
DIR=/var/lib/agent-cage; LOG=/var/log/agent-cage.log
mkdir -p "$DIR"
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
HZ=$(getconf CLK_TCK); t_now=$(date +%s)
up=$(cut -d' ' -f1 /proc/uptime | cut -d. -f1)

prev="$DIR/ticks.prev"; cur="$DIR/ticks.cur"; : >"$cur"
t_prev=$(cat "$DIR/ticks.time" 2>/dev/null || echo 0)
dt=$(( t_now - t_prev )); [ "$dt" -gt 0 ] || dt=1

# Candidates, one line each: WHY GROUP SKIP PID. SKIP=1 marks a service, whose own main
# process (its oldest) is never touched. Everything below reads each process once, in one
# awk, because this runs every ten minutes on the machine it is protecting: 1.0.1 forked a
# few programs per process and spent 10 s of CPU per run on a box with 300 processes.
cands="$DIR/cands"; : >"$cands"; [ -f "$prev" ] || : >"$prev"
# 1a. leftovers of closed login sessions
if command -v loginctl >/dev/null 2>&1; then
  loginctl list-sessions --no-legend 2>/dev/null | while read -r s uid _; do
    [ "$(loginctl show-session "$s" -p State --value 2>/dev/null)" = closing ] || continue
    f="/sys/fs/cgroup/user.slice/user-$uid.slice/session-$s.scope/cgroup.procs"
    [ -r "$f" ] && sed "s#^#closed-session-$s $s 0 #" "$f" >>"$cands"
  done
fi
# 1b. children of watched agent services
for g in $WATCH_UNITS; do
  for d in /sys/fs/cgroup/system.slice/$g /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/*/$g; do
    [ -d "$d" ] || continue
    for f in $(find "$d" -name cgroup.procs); do sed "s#^#${d##*/} $f 1 #" "$f" >>"$cands"; done
  done
done

stops=$(awk -v hz="$HZ" -v up="$up" -v dt="$dt" -v tprev="$t_prev" -v pctmin="$REAP_PCT" \
            -v agemin="$REAP_MIN_AGE" -v cur="$cur" '
  FILENAME == ARGV[1] { old[$1 " " $2] = $3; next }   # ticks.prev: pid start ticks
  {
    why = $1; grp = $2; skip = $3; pid = $4; line = ""
    if ((getline line < ("/proc/" pid "/stat")) <= 0) next
    close("/proc/" pid "/stat")
    sub(/.*\) /, "", line); split(line, f, " ")     # f[1] is field 3 of stat
    ticks = f[12] + f[13]; start = f[20]
    print pid, start, ticks > cur
    n++; P[n] = pid; W[n] = why; G[n] = grp; S[n] = skip; T[n] = ticks; ST[n] = start
    if (skip && (!(grp in first) || start < first[grp])) { first[grp] = start; main[grp] = pid }
  }
  END {
    for (k = 1; k <= n; k++) {
      if (S[k] && main[G[k]] == P[k]) continue
      age = up - int(ST[k] / hz)
      if (age < agemin || tprev <= 0) continue
      key = P[k] " " ST[k]
      if (!(key in old)) continue
      pct = int((T[k] - old[key]) * 100 / hz / dt)
      if (pct >= pctmin) print P[k], W[k], age, pct
    }
  }' "$prev" "$cands" 2>/dev/null)
[ -f "$cur" ] || : >"$cur"
printf '%s\n' "$stops" | while read -r pid why age pct; do
  [ -n "$pid" ] || continue
  cmd=$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | cut -c1-200)
  echo "$(now) stop pid=$pid why=$why age=${age}s cpu=${pct}% cmd=$cmd dry=$DRY" >>"$LOG"
  [ "$DRY" = 1 ] && continue
  kill -TERM "$pid" 2>/dev/null; sleep 5; kill -KILL "$pid" 2>/dev/null
done
mv "$cur" "$prev"; echo "$t_now" >"$DIR/ticks.time"

# 2. warn when the whole machine stays busy
read -r _ u n s i w q sq st _ </proc/stat
# Steal is time the hosting company took away (it is ~90% while they throttle us), so it is
# not our load: counting it made 1.0.1 warn "busy" exactly when the box had nothing to run on.
busy=$((u + n + s + q + sq)); total=$((busy + i + w + st))
read -r pb pt 2>/dev/null <"$DIR/stat.prev" || { pb=0; pt=0; }
echo "$busy $total" >"$DIR/stat.prev"
[ "$pt" -gt 0 ] && [ "$total" -gt "$pt" ] || exit 0
load=$(( (busy - pb) * 100 / (total - pt) ))
echo "$(now) cpu=${load}% of $(nproc) cores" >>"$LOG"
if [ "$load" -lt "$WARN_PCT" ]; then echo 0 >"$DIR/streak"; exit 0; fi
streak=$(( $(cat "$DIR/streak" 2>/dev/null || echo 0) + 1 )); echo "$streak" >"$DIR/streak"
[ "$streak" -ge "$WARN_RUNS" ] || exit 0
today=$(date -u +%F)
[ "$(cat "$DIR/warned" 2>/dev/null)" = "$today" ] && exit 0
# A Hermes gateway's command line is a python bootstrap; name it by its profile instead.
top=$(ps -eo pcpu,etimes,user,args --sort=-pcpu --no-headers | awk '$4 != "ps"' | head -3 \
      | sed -E "s#^( *[0-9.]+ +[0-9]+ +[a-z0-9_-]+ ).*'-p', '([^']+)'.*#\1hermes-\2#; s#^( *[0-9.]+ +[0-9]+ +[a-z0-9_-]+ ).*'gateway', 'run'.*#\1hermes-default#" \
      | awk '{c=""; for(i=4;i<=NF&&i<8;i++){a=$i; sub(/.*\//,"",a); c=c (c==""?"":" ") a}; printf "%s (%s%%, user %s, running %dh); ", c, $1, $3, $2/3600}')
msg="This server has been above ${WARN_PCT}% CPU for $(( WARN_RUNS * 10 )) minutes. Hosting companies throttle a server that stays like this. Busiest: ${top%; }."
[ "$DRY" = 1 ] && { echo "$(now) would warn: $msg" >>"$LOG"; exit 0; }
logger -t agent-cage "$msg" 2>/dev/null
if [ -n "$NOTIFY_CMD" ]; then $NOTIFY_CMD "$msg" >>"$LOG" 2>&1 || { echo "$(now) notify failed" >>"$LOG"; exit 0; }; fi
echo "$today" >"$DIR/warned"; echo "$(now) warned (${load}%)" >>"$LOG"
EOF
  chmod 755 "$WATCH_BIN"
  cat >"$UNIT_DIR/agent-cage-watch.service" <<EOF
[Unit]
Description=agent-cage: stop runaway agent leftovers, warn on sustained CPU
[Service]
Type=oneshot
ExecStart=$WATCH_BIN
EOF
  cat >"$UNIT_DIR/agent-cage-watch.timer" <<'EOF'
[Unit]
Description=agent-cage watch every 10 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=10min
AccuracySec=30s
[Install]
WantedBy=timers.target
EOF
}

# --- commands ----------------------------------------------------------------
cmd_install() {
  _need_root; _need_systemd
  local notify=""
  while [ $# -gt 0 ]; do
    case "$1" in --notify) notify="$2"; shift 2 ;; *) _die "unknown option $1" ;; esac
  done
  mkdir -p "$CONF_DIR"; touch "$CONF"
  [ -n "$notify" ] && _conf_set NOTIFY_CMD "$notify"
  grep -q '^WATCH_UNITS=' "$CONF" || _conf_set WATCH_UNITS ""
  _write_slice; _write_cage; _write_ssh; _write_shell; _write_watch
  echo "$AGENT_CAGE_VERSION" >"$CONF_DIR/version"
  systemctl daemon-reload
  systemctl start agent.slice 2>/dev/null || true
  systemctl enable --now agent-cage-watch.timer >/dev/null 2>&1 || _die "could not start agent-cage-watch.timer"
  # One run now, so `check` and `selftest` pass right after a fresh install (1.0.0 needed the
  # timer's first run, up to ten minutes later, and every installer's selftest failed).
  systemctl start agent-cage-watch.service >/dev/null 2>&1 || true
  _say "installed $AGENT_CAGE_VERSION: agent.slice (net $(sed -n 's/^CPUQuota=//p' "$SLICE") CPU, one core per command), agent-cage, agent-cage-ssh, agent-cage-shell, agent-cage-watch (every 10 min)"
}

# --- editing a key file without trusting the account it belongs to --------------------------
# The accounts are where AI agents run, so an account is treated as possibly hostile. It can
# replace ~/.ssh or authorized_keys with a link before root gets here, and make root read or
# rewrite a file somewhere else, or leave a root-owned file behind. So root never opens, reads,
# writes, copies or renames anything inside a home that is not its own: the edit runs as the
# account that owns the home (what it may not change, it cannot change through a link either),
# and root only reads back a short, cleaned-up answer. Which account is decided from /etc/passwd
# and the path as written, never from who owns the file and never by following links.
_AC_PATH=/usr/sbin:/usr/bin:/sbin:/bin

_q() { printf "'%s'" "${1//\'/\'\\\'\'}"; }

# _norm_path PATH: prints it absolute, without // and /./, and fails when it holds .. or a newline.
_norm_path() {
  local p="$1" c out="" parts
  case "$p" in *$'\n'*) return 1 ;; /*) ;; *) p="$PWD/$p" ;; esac
  IFS=/ read -ra parts <<<"$p"
  for c in "${parts[@]}"; do
    case "$c" in ""|.) continue ;; ..) return 1 ;; esac
    out="$out/$c"
  done
  printf '%s' "${out:-/}"
}

# _root_controls PATH: true when nobody but root can change what this path leads to. It takes the
# path component by component from /, looks at each as it is (owner root, not writable by group
# or others, unless it is a link, whose own mode means nothing), and follows a link by putting its
# target in front of what is left, so a link in the middle is judged like the rest. At most 40
# links; an empty target or a missing part refuses. (The same walk as kb_root_controls in lib.sh.)
_root_controls() {
  local rest="${1:-}" cur="/" comp next target owner mode links=0
  case "$rest" in /*) ;; *) return 1 ;; esac
  owner="$(stat -c %u / 2>/dev/null)" && mode="$(stat -c %a / 2>/dev/null)" || return 1
  [ "$owner" = "0" ] && [ $(( 8#$mode & 8#022 )) -eq 0 ] || return 1
  while [ -n "$rest" ]; do
    comp="${rest%%/*}"
    if [ "$rest" = "$comp" ]; then rest=""; else rest="${rest#*/}"; fi
    case "$comp" in
      ""|.) continue ;;
      ..) cur="$(dirname "$cur")"; continue ;;
    esac
    next="${cur%/}/$comp"
    owner="$(stat -c %u "$next" 2>/dev/null)" || return 1
    [ "$owner" = "0" ] || return 1
    if [ -L "$next" ]; then
      links=$((links + 1)); [ "$links" -le 40 ] || return 1
      target="$(readlink "$next" 2>/dev/null)" && [ -n "$target" ] || return 1
      if [ -n "$rest" ]; then rest="$target/$rest"; else rest="$target"; fi
      case "$target" in /*) cur="/" ;; esac
    else
      mode="$(stat -c %a "$next" 2>/dev/null)" || return 1
      [ $(( 8#$mode & 8#022 )) -eq 0 ] || return 1
      cur="$next"
    fi
  done
  return 0
}

# _account_for_path PATH: the account whose home PATH lies in, by comparing the text of the path
# with the homes in /etc/passwd (the longest home wins). Sets T_USER T_UID T_GID T_HOME; fails when
# no home holds it. Follows no link.
_account_for_path() {
  local p="$1" u pw uid gid gc h sh bl=0
  T_USER=""
  while IFS=: read -r u pw uid gid gc h sh; do
    case "$h" in /?*) ;; *) continue ;; esac
    h="${h%/}"; [ -n "$h" ] || continue
    case "$p" in "$h"/*) ;; *) continue ;; esac
    [ "${#h}" -gt "$bl" ] || continue
    bl="${#h}"; T_USER="$u"; T_UID="$uid"; T_GID="$gid"; T_HOME="$h"
  done </etc/passwd
  [ -n "$T_USER" ]
}

# _edit_run USER UID GID HOME SECONDS SCRIPT ARGS...: runs an sh script as that account (as root
# itself for uid 0), in a way that gives it nothing of root's: no environment but a home and a
# short PATH, / as its folder, no terminal (setsid), nothing to read, a time limit, and nothing
# from the account's home is run to start it (no login shell, no rc files; a nologin shell does
# not matter). Sets EDIT_RC and EDIT_OUT: its exit code, and what it printed, cut to 8 KB and
# stripped to plain printable ASCII, so the account cannot send root's terminal anything.
_edit_run() {
  local user="$1" uid="$2" gid="$3" home="$4" secs="$5" script="$6" out rc
  shift 6
  out=$( { _edit_hop "$user" "$uid" "$gid" "$home" "$secs" "$script" "$@" </dev/null 2>&1 \
           | timeout --kill-after=5 $((secs + 10)) head -c 8192; printf '\n%s' "${PIPESTATUS[0]}"; } )
  rc="${out##*$'\n'}"
  case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
  out="${out%$'\n'*}"
  EDIT_RC="$rc"
  EDIT_OUT="$(printf '%s' "$out" | LC_ALL=C tr -cd '\11\12\40-\176')"
}
_edit_hop() {
  local user="$1" uid="$2" gid="$3" home="$4" secs="$5" script="$6" cmd a
  shift 6
  cd / || return 1
  if [ "$uid" = 0 ]; then
    setsid -w timeout --kill-after=5 "$secs" env -i HOME="$home" PATH="$_AC_PATH" LC_ALL=C \
      /bin/sh -c "$script" agent-cage-edit "$@"
  elif command -v runuser >/dev/null 2>&1; then
    setsid -w timeout --kill-after=5 "$secs" runuser -u "$user" -- env -i HOME="$home" USER="$user" \
      LOGNAME="$user" PATH="$_AC_PATH" LC_ALL=C /bin/sh -c "$script" agent-cage-edit "$@"
  elif command -v setpriv >/dev/null 2>&1; then
    setsid -w timeout --kill-after=5 "$secs" setpriv --reuid="$uid" --regid="$gid" --init-groups \
      env -i HOME="$home" USER="$user" LOGNAME="$user" PATH="$_AC_PATH" LC_ALL=C \
      /bin/sh -c "$script" agent-cage-edit "$@"
  elif command -v su >/dev/null 2>&1; then
    cmd="exec env -i HOME=$(_q "$home") USER=$(_q "$user") LOGNAME=$(_q "$user") PATH=$(_q "$_AC_PATH") LC_ALL=C /bin/sh -c $(_q "$script") agent-cage-edit"
    for a in "$@"; do cmd="$cmd $(_q "$a")"; done
    setsid -w timeout --kill-after=5 "$secs" su -s /bin/sh "$user" -c "$cmd"
  else
    echo "no runuser, setpriv or su to work as the account" >&2; return 126
  fi
}

# _target_for FILE: decides which account FILE is edited as, sets T_USER T_UID T_GID T_HOME.
# A file in an account's home is edited as that account. Anything else (root's own home, or a file
# in no home) only when every folder on its way is root's and nobody else can write to it.
# On failure sets T_WHY.
_target_for() {
  local dir; dir="$(dirname "$1")"
  if _account_for_path "$1"; then
    [ "$T_UID" = 0 ] || return 0
  else
    T_USER=root; T_UID=0; T_GID=0; T_HOME=/root
  fi
  _root_controls "$dir" && return 0
  T_WHY="the folder $dir is missing, or it, or a folder above it, can be changed by an account other than root, and the file is in no other account's home (the path is compared with the homes in /etc/passwd as written, links are not followed)"
  return 1
}

# The edits themselves, as the account runs them (POSIX sh). They exit 0 when done, 3 when there
# is no such file, 4 when no key matches, 5 when a backup cannot be made, 6 when there is no
# temporary file, 7 when the file cannot be written, 8 when the edit itself failed. Everything
# they tell the caller goes to standard output, one line each.
_SCRIPT_CAGEKEY=$(cat <<'EOF'
f=$1; m=$2; fc=$3; n=0
[ -f "$f" ] || exit 3
grep -F -- "$m" "$f" >/dev/null 2>&1 || exit 4
[ -w "$f" ] || exit 7
cp -p "$f" "$f.bak-agent-cage-$(date +%Y%m%d%H%M%S)" || exit 5
t=$(mktemp) || exit 6
exec 3>&1
nonl=0
while IFS= read -r line || { [ -n "$line" ] && nonl=1; }; do
  case "$line" in
    *"$m"*)
      case "$line" in
        *agent-cage-ssh*) : ;;
        *'command="'*) printf 'SKIP %.60s\n' "$line" >&3 ;;
        ssh-*|ecdsa-*|sk-*) line="command=\"$fc\" $line"; n=$((n + 1)) ;;
        *) line="command=\"$fc\",$line"; n=$((n + 1)) ;;
      esac ;;
  esac
  if [ "$nonl" = 1 ]; then printf '%s' "$line"; else printf '%s\n' "$line"; fi
done <"$f" >"$t"
cat "$t" >"$f" || { rm -f "$t"; exit 7; }
rm -f "$t"
printf 'DONE %s\n' "$n"
EOF
)
_SCRIPT_UNCAGE=$(cat <<'EOF'
f=$1; b=$2
[ -f "$f" ] || exit 0
grep -q agent-cage-ssh "$f" 2>/dev/null || exit 0
[ -w "$f" ] || exit 7
t=$(mktemp) || exit 6
sed -E "s#command=\"(AGENT_CAGE_SSH_MAX=[^ ]+ )?$b\"(,| )##" <"$f" >"$t" || { rm -f "$t"; exit 8; }
cat "$t" >"$f" || { rm -f "$t"; exit 7; }
rm -f "$t"
EOF
)

cmd_cage_key() {
  _need_root
  local file="${1:-}" match="${2:-}" max="${4:-}" fc="$SSH_BIN" line n=0
  [ "${3:-}" = --max ] && [ -n "$max" ] && fc="AGENT_CAGE_SSH_MAX=$max $SSH_BIN"
  [ -n "$file" ] && [ -n "$match" ] || _die "usage: cage-key AUTHORIZED_KEYS_FILE MATCH [--max 8h]"
  file="$(_norm_path "$file")" || _die "usage: cage-key AUTHORIZED_KEYS_FILE MATCH [--max 8h] (the path must not contain .. or a line break)"
  [ -x "$SSH_BIN" ] || _die "run install first"
  _target_for "$file" || _die "will not edit $file as root: $T_WHY"
  _edit_run "$T_USER" "$T_UID" "$T_GID" "$T_HOME" 30 "$_SCRIPT_CAGEKEY" "$file" "$match" "$fc"
  case "$EDIT_RC" in
    0) ;;
    3) _die "usage: cage-key AUTHORIZED_KEYS_FILE MATCH [--max 8h] (no file $file)" ;;
    4) _die "no key in $file matches '$match'" ;;
    *) _die "could not change $file as its account ($T_USER): the account may not write that file or its folder, so nothing was changed (exit code $EDIT_RC)" ;;
  esac
  while IFS= read -r line; do
    case "$line" in
      "SKIP "*) _say "left alone, it already has its own command=: ${line#SKIP }..." ;;
      "DONE "[0-9]*) n="${line#DONE }" ;;
    esac
  done <<<"$EDIT_OUT"
  _say "caged ${n//[!0-9]/} key(s) matching '$match' in $file"
}

cmd_watch_unit() {
  _need_root
  local g="${1:-}" cur
  [ -n "$g" ] || _die "usage: watch-unit GLOB"
  cur=$(_conf_get WATCH_UNITS "")
  case " $cur " in *" $g "*) _say "already watched: $g"; return 0 ;; esac
  _conf_set WATCH_UNITS "$(echo "$cur $g" | sed 's/^ *//')"
  _say "watching children of $g"
}

cmd_check() {
  local bad=0
  _c() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; bad=1; fi; }
  _c "agent.slice defined with a CPU net" "grep -q '^CPUQuota=' '$SLICE' 2>/dev/null"
  _c "agent-cage installed" "[ -x '$BIN' ]"
  _c "agent-cage-ssh installed" "[ -x '$SSH_BIN' ]"
  _c "agent-cage-shell installed" "[ -x '$SHELL_BIN' ]"
  _c "agent-cage-watch timer active" "systemctl is-active --quiet agent-cage-watch.timer"
  _c "watch ran in the last 20 minutes" "[ -n \"\$(find /var/lib/agent-cage/ticks.time -mmin -20 2>/dev/null)\" ]"
  return $bad
}

cmd_selftest() {
  _need_root; _need_systemd
  local bad=0 t0 t1 left u1 u2 pct quota ncpu scope cpumax out
  _r() { if [ "$2" = 0 ]; then printf '  PASS  %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; bad=1; fi; }
  cmd_check >/dev/null || { cmd_check; _die "not fully installed"; }
  # Each test needs its own cage with its own short clock, also when the selftest itself was
  # started from inside one (over a caged SSH key, from a caged crontab).
  export AGENT_CAGE_NEW=1

  # Wait up to $2 seconds for no process matching $1 to be left.
  _gone() { local i=0; while pgrep -f "$1" >/dev/null && [ $i -lt "$2" ]; do sleep 1; i=$((i + 1)); done; ! pgrep -f "$1" >/dev/null; }

  # 1. The command of 2026-09-21, verbatim in shape: an empty variable turns a search into
  #    a search of the whole filesystem. The cage must end it at its time limit.
  t0=$(date +%s)
  ( "$BIN" --max 5s -- bash -c 'D=$(dirname "$(readlink -f "$(command -v no-such-program-agent-cage)")" 2>/dev/null); D=${D#.}; grep -rln agent-cage-needle-$RANDOM "$D/.." >/dev/null 2>&1' ) >/dev/null 2>&1
  t1=$(date +%s)
  _gone agent-cage-needle 10; left=$?
  _r "the 2026-09-21 whole-disk search is stopped at its limit (after $((t1 - t0))s)" "$([ $((t1 - t0)) -le 20 ] && [ "$left" -eq 0 ]; echo $?)"

  # 2. A leftover: the command returns at once, the busy child it left behind must still die.
  ( "$BIN" --max 4s --cpu 10% -- bash -c 'nohup sh -c "while :; do :; done # agent-cage-orphan" >/dev/null 2>&1 & exit 0' ) >/dev/null 2>&1
  i=0; until pgrep -f agent-cage-orphan >/dev/null || [ $i -ge 3 ]; do sleep 1; i=$((i + 1)); done
  pgrep -f agent-cage-orphan >/dev/null; _r "a leftover is still running before the limit" "$?"
  _gone agent-cage-orphan 20; _r "the leftover is gone after the limit" "$?"

  # 3. The CPU cap of one command: busy loops on every core, capped at 20%, for 4 seconds.
  #    Short and small on purpose: this runs on live servers.
  ncpu=$(nproc)
  ( "$BIN" --max 4s --cpu 20% -- bash -c "for i in \$(seq $ncpu); do (while :; do :; done # agent-cage-burn
    ) & done; wait" ) >/dev/null 2>&1 &
  sleep 1
  scope=$(grep -l agent-cage-burn /proc/[0-9]*/cmdline 2>/dev/null | head -1 | cut -d/ -f3)
  scope=$(sed -n 's#^0::##p' "/proc/$scope/cgroup" 2>/dev/null)
  u1=$(sed -n 's/^usage_usec //p' "/sys/fs/cgroup$scope/cpu.stat" 2>/dev/null); sleep 2
  u2=$(sed -n 's/^usage_usec //p' "/sys/fs/cgroup$scope/cpu.stat" 2>/dev/null)
  wait 2>/dev/null
  pct=$(( (${u2:-0} - ${u1:-0}) / 20000 ))
  _r "one command stays under its own cap (${pct}% of a core, cap 20%)" "$([ -n "$u1" ] && [ "$pct" -le 25 ]; echo $?)"
  _gone agent-cage-burn 10; _r "and is gone after its limit" "$?"
  quota=$(sed -n 's/^CPUQuota=\([0-9]*\)%/\1/p' "$SLICE")
  cpumax=$(cat /sys/fs/cgroup/agent.slice/cpu.max 2>/dev/null)
  _r "the kernel enforces the net under all of them (agent.slice cpu.max: $cpumax, ${quota}%)" "$(set -- $cpumax; [ "${1:-max}" != max ] && [ $(( $1 * 100 / $2 )) -eq "$quota" ]; echo $?)"

  # 4. An agent's SSH command lands in the cage; a nested agent-cage keeps the first clock.
  out=$(SSH_ORIGINAL_COMMAND='cat /proc/self/cgroup' SHELL=/bin/bash "$SSH_BIN" 2>&1)
  _r "an SSH command from a caged key runs inside agent.slice" "$(case "$out" in *agent.slice*) echo 0 ;; *) echo 1 ;; esac)"
  out=$(SSH_ORIGINAL_COMMAND='exit 7' SHELL=/bin/bash "$SSH_BIN" >/dev/null 2>&1; echo $?)
  _r "its exit code comes back unchanged ($out)" "$([ "$out" = 7 ]; echo $?)"

  out=$(AGENT_CAGE_MAX=30s "$SHELL_BIN" -c 'cat /proc/self/cgroup' 2>&1)
  _r "a cron job run through agent-cage-shell lands in agent.slice" "$(case "$out" in *agent.slice*) echo 0 ;; *) echo 1 ;; esac)"

  [ "$bad" = 0 ] && _say "selftest passed" || _say "selftest FAILED"
  return $bad
}

cmd_uninstall() {
  _need_root
  systemctl disable --now agent-cage-watch.timer >/dev/null 2>&1
  rm -f "$UNIT_DIR/agent-cage-watch.service" "$UNIT_DIR/agent-cage-watch.timer" "$WATCH_BIN"
  # The key lines first, the program after: a key line that still named the removed program
  # would lock that key out. Every account in /etc/passwd whose home has an authorized_keys is
  # cleaned as that account (see _edit_run); root's own as root. One that cannot be cleaned is
  # said so, uninstall goes on with everything else, and ends with an error.
  local bad=0 seen="|" u pw uid gid gc h sh f d
  while IFS=: read -r u pw uid gid gc h sh; do
    case "$h" in /?*) ;; *) continue ;; esac
    h="${h%/}"; [ -n "$h" ] || continue
    case "$seen" in *"|$h|"*) continue ;; esac
    f="$h/.ssh/authorized_keys"
    # Only looks whether it is there; nothing in the home is opened.
    [ -e "$f" ] || [ -L "$f" ] || continue
    seen="$seen$h|"
    if [ "$uid" = 0 ] && ! _root_controls "$h/.ssh"; then
      _say "could not clean the key lines of $u in $f: $h/.ssh can be changed by an account other than root" >&2; bad=$((bad + 1)); continue
    fi
    _edit_run "$u" "$uid" "$gid" "$h" 30 "$_SCRIPT_UNCAGE" "$f" "$SSH_BIN"
    if [ "$EDIT_RC" != 0 ]; then
      _say "could not clean the agent-cage key lines of account $u in $f (that account cannot change the file; exit code $EDIT_RC)" >&2
      bad=$((bad + 1))
    fi
  done </etc/passwd
  for f in /home/*/.ssh/authorized_keys; do
    d="${f%/.ssh/authorized_keys}"
    case "$seen" in *"|$d|"*) continue ;; esac
    { [ -e "$f" ] || [ -L "$f" ]; } && _say "left alone: $f belongs to no account in /etc/passwd, so no key in it can log in"
  done
  local fu
  for fu in $(cut -d: -f1 /etc/passwd); do
    crontab -u "$fu" -l 2>/dev/null | grep -q "^SHELL=$SHELL_BIN" || continue
    crontab -u "$fu" -l | grep -v "^SHELL=$SHELL_BIN" | crontab -u "$fu" -
  done
  rm -f "$SSH_BIN" "$SHELL_BIN" "$BIN" "$SLICE"
  systemctl daemon-reload
  _say "removed (config kept in $CONF_DIR)"
  if [ "$bad" -gt 0 ]; then
    _say "stop: $bad key file(s) could not be cleaned. A key line there that still starts with command=\"$SSH_BIN\" cannot log in any more, because that program is gone: take that part out of the line by hand, as that account or as its owner" >&2
    return 1
  fi
}

case "${1:-}" in
  install) shift; cmd_install "$@" ;;
  cage-key) shift; cmd_cage_key "$@" ;;
  watch-unit) shift; cmd_watch_unit "$@" ;;
  check) cmd_check ;;
  selftest) cmd_selftest ;;
  uninstall) cmd_uninstall; exit $? ;;
  version) echo "$AGENT_CAGE_VERSION" ;;
  *) sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
