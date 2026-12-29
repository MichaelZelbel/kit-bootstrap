#!/usr/bin/env bash
# test-agent-cage-accounts.sh: proves that agent-cage.sh (uninstall and cage-key) never lets
# root touch a file inside an account's home, because an AI agent's account may be hostile and
# can put a link where root expects a key file.
#
# Runs as root on Linux, creates and removes its own throwaway accounts (alice, bob, carol), and
# changes /root/.ssh/authorized_keys, /usr/local/sbin/agent-cage-ssh and cron/systemctl-related
# files. So it only runs where nothing matters: in a container (GitHub Actions does that) or on a
# machine you say is disposable. Locally:
#   docker run --rm -v "$PWD":/src:ro ubuntu:24.04 bash /src/test-agent-cage-accounts.sh
# An optional first argument is another agent-cage.sh to test (to see the old one fail).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
CAGE="${1:-$HERE/agent-cage.sh}"
[ "$(id -u)" = 0 ] || { echo "run as root, in a container" >&2; exit 2; }
if [ ! -e /.dockerenv ] && [ -z "${AGENT_CAGE_TEST_DISPOSABLE:-}" ]; then
  echo "refusing to run: this changes /root/.ssh and system files. Run it in a container, or set AGENT_CAGE_TEST_DISPOSABLE=1 on a machine you can throw away." >&2
  exit 2
fi
[ -f "$CAGE" ] || { echo "no such file: $CAGE" >&2; exit 2; }

W="$(mktemp -d)"
STUB="$W/bin"; mkdir -p "$STUB"
printf '#!/bin/sh\nexit 0\n' >"$STUB/systemctl"; chmod 755 "$STUB/systemctl"
export PATH="$STUB:$PATH"
SSH_BIN=/usr/local/sbin/agent-cage-ssh
ROOTKEYS_BAK="$W/root-authorized_keys.orig"
[ -f /root/.ssh/authorized_keys ] && cp -p /root/.ssh/authorized_keys "$ROOTKEYS_BAK"

PASS=0; FAIL=0
ok() { # name, then a command that must succeed
  local n="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  PASS  %s\n' "$n"; else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$n"; fi
}

cleanup() {
  for u in alice bob carol; do userdel -r "$u" >/dev/null 2>&1; done
  rm -rf /srv/rootonly /srv/rootssh /srv/bobhome /etc/agent-cage-test-keys /tmp/cagetest-world /root/linkedkeys
  rm -f "$SSH_BIN" /root/.ssh/authorized_keys.bak-agent-cage-*
  if [ -f "$ROOTKEYS_BAK" ]; then cp -p "$ROOTKEYS_BAK" /root/.ssh/authorized_keys; else rm -f /root/.ssh/authorized_keys; fi
  rm -rf "$W"
}
trap cleanup EXIT

# --- fake keys (not real keys) -------------------------------------------------------------
K1='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIfakefakefakefakefakefakefake0001 other-key'
K2='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIfakefakefakefakefakefakefake0002 agent-test'
K3='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIfakefakefakefakefakefakefake0003 third'
# gen STATE: a key file with odd lines on purpose (trailing blanks, empty line, a tab, no final newline).
#   caged   both agent-cage lines are in front of their key (what uninstall must clean)
#   clean   the same file with them removed (what uninstall must leave)
#   keyed   what cage-key MATCH=agent-test --max 8h must leave
gen() {
  local l3 l4
  case "$1" in
    caged) l3="command=\"AGENT_CAGE_SSH_MAX=2h $SSH_BIN\",no-pty $K3"; l4="command=\"$SSH_BIN\" $K2" ;;
    clean) l3="no-pty $K3"; l4="$K2" ;;
    keyed) l3="no-pty $K3"; l4="command=\"AGENT_CAGE_SSH_MAX=8h $SSH_BIN\" $K2" ;;
  esac
  printf '%s\n' "# test keys   " "$K1" "" "$l3" "$l4"
  printf 'from="10.0.0.1" ssh-rsa AAAAB3fakefake\ttab-comment'
}

mkstub() { printf '#!/bin/sh\nexit 0\n' >"$SSH_BIN"; chmod 755 "$SSH_BIN"; }

# put USER HOME STATE: a fresh ~/.ssh/authorized_keys (700/600, the account's own)
put() {
  rm -rf "$2/.ssh"
  install -d -o "$1" -g "$1" -m 700 "$2/.ssh"
  gen "$3" >"$2/.ssh/authorized_keys"
  chown "$1:$1" "$2/.ssh/authorized_keys"; chmod 600 "$2/.ssh/authorized_keys"
}
putroot() { install -d -m 700 /root/.ssh; gen "$1" >/root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys; }

# A file that belongs to root, in a folder of root's, that the accounts can read but not change.
rootfiles() {
  rm -rf /srv/rootonly /srv/rootssh /root/linkedkeys
  install -d -m 755 /srv/rootonly /srv/rootssh
  gen "$1" >/srv/rootonly/keys; chmod 644 /srv/rootonly/keys
  gen "$1" >/srv/rootssh/authorized_keys; chmod 644 /srv/rootssh/authorized_keys
  gen "$1" >/root/linkedkeys; chmod 600 /root/linkedkeys
}
snap() { # a fingerprint of a file: content, owner, mode
  printf '%s %s\n' "$(sha256sum <"$1" | cut -c1-64)" "$(stat -c '%U:%G %a' "$1")"
}
listing() { ls -A "$@" | LC_ALL=C sort | tr '\n' ' '; }

same() { cmp -s "$1" "$2"; }
cleaned() { gen clean >"$W/expect"; same "$1" "$W/expect"; }
nobak() { ! ls "$1"/*.bak-agent-cage-* >/dev/null 2>&1; }
ESC="$(printf '\033')"

# --- accounts --------------------------------------------------------------------------------
mkdir -p /srv
useradd -m -s /bin/bash alice
useradd -m -d /srv/bobhome -s /bin/bash bob           # a home outside /home
useradd -m -s /usr/sbin/nologin carol                 # no shell to log in with
AH=/home/alice; BH=/srv/bobhome; CH=/home/carol

run() { "$@" >"$W/out" 2>"$W/err"; RC=$?; }
uninstall() { mkstub; run bash "$CAGE" uninstall; }

echo "== uninstall"

# (1)(5)(6)(7) every kind of account at once: normal, a home outside /home, nologin, root's own
mkstub; put alice "$AH" caged; put bob "$BH" caged; put carol "$CH" caged; putroot caged
uninstall
ok "uninstall succeeds when every key file is the account's own" test "$RC" = 0
ok "(1) a normal account's key lines are cleaned, the rest stays byte for byte" cleaned "$AH/.ssh/authorized_keys"
ok "(1) and its owner and mode are unchanged" test "$(stat -c '%U:%G %a' "$AH/.ssh/authorized_keys")" = "alice:alice 600"
ok "(5) an account with a home outside /home is cleaned" cleaned "$BH/.ssh/authorized_keys"
ok "(6) an account whose shell is nologin is cleaned" cleaned "$CH/.ssh/authorized_keys"
ok "(7) root's own file is still cleaned" cleaned /root/.ssh/authorized_keys
ok "the program is removed" test ! -e "$SSH_BIN"

# (2) authorized_keys is a link to a file of root's with a matching line
for variant in readable hidden; do
  rootfiles caged; put alice "$AH" caged; put bob "$BH" caged; putroot clean
  rm -f "$AH/.ssh/authorized_keys"
  if [ "$variant" = readable ]; then target=/srv/rootonly/keys; else target=/root/linkedkeys; fi
  ln -s "$target" "$AH/.ssh/authorized_keys"
  before="$(snap "$target")"; dirbefore="$(listing /srv/rootonly /srv/rootssh /root)"
  uninstall
  ok "(2,$variant) the root-owned file behind a link is unchanged (content, owner, mode)" test "$(snap "$target")" = "$before"
  ok "(2,$variant) the account's link is still a link, not replaced by a file of root's" test -L "$AH/.ssh/authorized_keys"
  ok "(2,$variant) nothing new in root's folders" test "$(listing /srv/rootonly /srv/rootssh /root)" = "$dirbefore"
  ok "(2,$variant) uninstall went on: the other account is cleaned" cleaned "$BH/.ssh/authorized_keys"
  ok "(2,$variant) and the program is removed" test ! -e "$SSH_BIN"
  if [ "$variant" = readable ]; then
    ok "(2,$variant) it exits with an error" test "$RC" != 0
    ok "(2,$variant) and names the account whose line it could not clean" grep -q 'alice' "$W/err"
  fi
done

# (3) ~/.ssh itself is a link to a folder of root's
rootfiles caged; put alice "$AH" caged; put bob "$BH" caged; putroot clean
rm -rf "$AH/.ssh"; ln -s /srv/rootssh "$AH/.ssh"
before="$(snap /srv/rootssh/authorized_keys)"; dirbefore="$(listing /srv/rootonly /srv/rootssh /root)"
uninstall
ok "(3) a file in root's folder behind a linked ~/.ssh is unchanged" test "$(snap /srv/rootssh/authorized_keys)" = "$before"
ok "(3) nothing new in root's folders" test "$(listing /srv/rootonly /srv/rootssh /root)" = "$dirbefore"
ok "(3) it exits with an error and names the account" bash -c '[ "$1" != 0 ] && grep -q alice "$2"' _ "$RC" "$W/err"
ok "(3) the other account is still cleaned" cleaned "$BH/.ssh/authorized_keys"

echo "== cage-key"
MATCH=agent-test

# normal account, with --max
mkstub; rootfiles clean; put alice "$AH" clean
run bash "$CAGE" cage-key "$AH/.ssh/authorized_keys" "$MATCH" --max 8h
gen keyed >"$W/expect"
ok "(4) cage-key as a normal account succeeds" test "$RC" = 0
ok "(4) the matching key is caged, every other byte stays" same "$AH/.ssh/authorized_keys" "$W/expect"
ok "(4) the message is the same as before" grep -q "^\[agent-cage\] caged 1 key(s) matching 'agent-test' in $AH/.ssh/authorized_keys\$" "$W/out"
ok "(4) the backup is the account's own, next to the file, with the old content" bash -c '
  b=$(ls "$1"/.ssh/authorized_keys.bak-agent-cage-* 2>/dev/null | head -1); [ -n "$b" ] &&
  [ "$(stat -c %U "$b")" = alice ] && cmp -s "$b" "$2"' _ "$AH" <(gen clean)

# a link to a file of root's (content visible to the account and not)
for variant in readable hidden; do
  rootfiles clean; put alice "$AH" clean; rm -f "$AH/.ssh/authorized_keys"
  if [ "$variant" = readable ]; then target=/srv/rootonly/keys; else target=/root/linkedkeys; fi
  ln -s "$target" "$AH/.ssh/authorized_keys"
  before="$(snap "$target")"
  run bash "$CAGE" cage-key "$AH/.ssh/authorized_keys" "$MATCH"
  ok "(4,$variant) cage-key through a link to a root-owned file: it stops with an error" test "$RC" != 0
  ok "(4,$variant) the root-owned file is unchanged" test "$(snap "$target")" = "$before"
  ok "(4,$variant) no backup lands in root's folders" bash -c '! ls /srv/rootonly/*.bak-* /srv/rootssh/*.bak-* /root/*.bak-* >/dev/null 2>&1'
done

# ~/.ssh is a link to a folder of root's
rootfiles clean; put alice "$AH" clean; rm -rf "$AH/.ssh"; ln -s /srv/rootssh "$AH/.ssh"
before="$(snap /srv/rootssh/authorized_keys)"
run bash "$CAGE" cage-key "$AH/.ssh/authorized_keys" "$MATCH"
ok "(4) cage-key through a linked ~/.ssh: it stops with an error" test "$RC" != 0
ok "(4) the file in root's folder is unchanged" test "$(snap /srv/rootssh/authorized_keys)" = "$before"
ok "(4) no backup lands in root's folder" nobak /srv/rootssh

# a file in no account's home: only where every folder on the way is root's
mkdir -p /etc/agent-cage-test-keys; gen clean >/etc/agent-cage-test-keys/authorized_keys
run bash "$CAGE" cage-key /etc/agent-cage-test-keys/authorized_keys "$MATCH"
ok "a file in a folder only root controls is allowed" bash -c '[ "$1" = 0 ] && cmp -s "$2" "$3"' _ "$RC" /etc/agent-cage-test-keys/authorized_keys <(gen keyed | sed 's#AGENT_CAGE_SSH_MAX=8h ##')
mkdir -p /tmp/cagetest-world; chmod 777 /tmp/cagetest-world; gen clean >/tmp/cagetest-world/authorized_keys
before="$(snap /tmp/cagetest-world/authorized_keys)"
run bash "$CAGE" cage-key /tmp/cagetest-world/authorized_keys "$MATCH"
ok "a file in a folder others can write is refused, with an error" test "$RC" != 0
ok "and left unchanged" test "$(snap /tmp/cagetest-world/authorized_keys)" = "$before"

# what the account writes cannot reach root's terminal
put alice "$AH" clean
printf 'command="x%s]0;pwned%s" %s\n' "$ESC" "$(printf '\007')" "$K2" >"$AH/.ssh/authorized_keys"
run bash "$CAGE" cage-key "$AH/.ssh/authorized_keys" "$MATCH"
ok "a control character in a key line never reaches root's output" bash -c '! grep -q "$1" "$2" "$3" && grep -q "left alone" "$2"' _ "$ESC" "$W/out" "$W/err"

# (5)(6) cage-key as the account of a home outside /home, and as a nologin account
put bob "$BH" clean; run bash "$CAGE" cage-key "$BH/.ssh/authorized_keys" "$MATCH" --max 8h
ok "(5) cage-key works for a home outside /home" bash -c '[ "$1" = 0 ] && cmp -s "$2" "$3"' _ "$RC" "$BH/.ssh/authorized_keys" <(gen keyed)
put carol "$CH" clean; run bash "$CAGE" cage-key "$CH/.ssh/authorized_keys" "$MATCH" --max 8h
ok "(6) cage-key works for a nologin account" bash -c '[ "$1" = 0 ] && cmp -s "$2" "$3"' _ "$RC" "$CH/.ssh/authorized_keys" <(gen keyed)

# (7) root's own file, with a backup in /root/.ssh as before
putroot clean; run bash "$CAGE" cage-key /root/.ssh/authorized_keys "$MATCH" --max 8h
ok "(7) cage-key on /root/.ssh/authorized_keys still works" bash -c '[ "$1" = 0 ] && cmp -s /root/.ssh/authorized_keys "$2"' _ "$RC" <(gen keyed)
ok "(7) and the backup is in /root/.ssh" bash -c 'ls /root/.ssh/authorized_keys.bak-agent-cage-* >/dev/null 2>&1'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
