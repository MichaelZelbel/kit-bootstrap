# shellcheck shell=bash
# =============================================================================
# kit-bootstrap / lib.sh
#
# The parts every one of our installers was copying by hand. This file is the
# single place they live now.
#
# Consumers use it one of two ways, and both read THIS file as the source:
#
#   Runtime fetch (free installers - the book kit, found.sh):
#     eval "$(curl -fsSL https://raw.githubusercontent.com/MichaelZelbel/kit-bootstrap/v2/lib.sh)"
#
#   Vendored at build time (paid kits - Hermes, OpenClaw, Paperclip):
#     build.sh pins a tag and copies this file into the tarball, so the buyer
#     still gets one self-contained offline artifact.
#
# Rules for editing this file:
#   - It is sourced/eval'd into someone else's shell. It must never `exit` at
#     load time, never `set -e`, and never leave stray output on load.
#   - Every function is prefixed `kb_` OR is one of the six short names the
#     existing installers already use (log/warn/die/ok/say/sudo_cmd), so a kit
#     can drop its local copy and change nothing else.
#   - Breaking changes go to a v2 branch. The v1 branch only gets fixes.
# =============================================================================

KB_LIB_VERSION="2.2.1"

# --- A download that goes silent ends ------------------------------------------
# git waits for ever on a connection that is open but sends nothing, and the setup then stands
# still without a word (seen on 28 December 2026 in the server image's test: fifteen minutes on
# one clone). Two minutes without a single byte now end the download, and the step says what it
# could not fetch. A slow line is never cut off, only a silent one. A value already set is kept.
export GIT_HTTP_LOW_SPEED_LIMIT="${GIT_HTTP_LOW_SPEED_LIMIT:-1}"
export GIT_HTTP_LOW_SPEED_TIME="${GIT_HTTP_LOW_SPEED_TIME:-120}"

# --- Output ------------------------------------------------------------------
# The same colour-printf block that was pasted into all four installers. The
# tag is settable so each installer keeps its own voice ([install], [found]...).
KB_TAG="${KB_TAG:-install}"

log()  { printf "\033[1;34m[%s]\033[0m %s\n" "$KB_TAG" "$*"; }
warn() { printf "\033[1;33m[warn]\033[0m %s\n" "$*" >&2; }
die()  { printf "\033[1;31m[stop]\033[0m %s\n" "$*" >&2; exit 1; }
ok()   { printf "   ok: %s\n" "$*"; }
say()  { printf '\n== %s\n' "$*"; }

# --- Privilege ---------------------------------------------------------------
# Run a command as root whether we ARE root or have to reach for sudo. A box
# with neither is a clear message, not a confusing permission error 40 lines on.
sudo_cmd() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    if ! command -v sudo >/dev/null 2>&1; then
      die "This needs root, and there is no sudo on this machine. Log in as root and run it again."
    fi
    sudo "$@"
  fi
}

kb_is_root() { [ "$(id -u)" -eq 0 ]; }

# --- Prerequisites -----------------------------------------------------------
# need_tools git curl xz
#
# Installs only what is actually missing, and runs `apt-get update` at most once
# no matter how many tools are missing. The name you type is the COMMAND name;
# the apt package is looked up, because the two differ often enough to have
# burned us before (xz lives in xz-utils, and a script that apt-installs "xz"
# fails with a message that names the wrong thing).
kb_apt_package_for() {
  case "$1" in
    xz)         echo "xz-utils" ;;
    sha256sum)  echo "coreutils" ;;
    file)       echo "file" ;;
    *)          echo "$1" ;;
  esac
}

KB_APT_UPDATED=0
need_tools() {
  local missing="" t pkg
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
  done
  [ -n "$missing" ] || return 0

  if ! command -v apt-get >/dev/null 2>&1; then
    die "This machine is missing:$missing
   I can only install these automatically on Ubuntu or Debian. Install them
   yourself, then run this again."
  fi

  for t in $missing; do
    if [ "$KB_APT_UPDATED" -eq 0 ]; then
      log "Refreshing the list of available software..."
      sudo_cmd apt-get update -y >/dev/null 2>&1 || warn "Could not refresh the software list; trying the install anyway."
      KB_APT_UPDATED=1
    fi
    pkg="$(kb_apt_package_for "$t")"
    log "Installing $t..."
    sudo_cmd apt-get install -y "$pkg" >/dev/null \
      || die "Could not install $t (package $pkg). Install it by hand and run this again."
  done
}

# --- Claude Code -------------------------------------------------------------
# Adopt an existing install, else fetch one. Sets KB_CLAUDE_BIN.
#
# The pre-export of PATH before running Anthropic's installer is deliberate:
# without it, that installer ends by warning that ~/.local/bin is not on PATH,
# which we then make untrue two lines later. The warning is a false alarm and it
# scares people mid-install.
ensure_claude_code() {
  # Anthropic's installer refuses to run under `sudo` from a normal user's
  # shell, and it is right to: it installs into $HOME, which under sudo is
  # root's home, so the binary lands somewhere the person's own shell cannot
  # see it. Plain root with no sudo is fine and explicitly allowed. Catch the
  # bad case here, where we can say something useful, instead of letting the
  # reader meet a refusal from a script they did not know they were running.
  if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    die "This is running under sudo, and Claude Code installs into your home folder.
   Under sudo that would be root's home, and the 'claude' command would then not
   work from your own account. Run the same command again WITHOUT sudo."
  fi

  if ! command -v claude >/dev/null 2>&1; then
    if [ -x "$HOME/.local/bin/claude" ]; then
      log "Claude Code is already on this machine. Making it reachable."
      export PATH="$HOME/.local/bin:$PATH"
      kb_persist_path
    else
      log "Installing Claude Code..."
      export PATH="$HOME/.local/bin:$PATH"
      curl -fsSL https://claude.ai/install.sh | bash \
        || die "The Claude Code installer did not finish. Read what it printed above."
      kb_persist_path
    fi
  else
    log "Claude Code is already here. Reusing it."
  fi

  KB_CLAUDE_BIN="$HOME/.local/bin/claude"
  command -v "$KB_CLAUDE_BIN" >/dev/null 2>&1 || KB_CLAUDE_BIN="$(command -v claude || echo claude)"
  export KB_CLAUDE_BIN

  local ver
  ver="$("$KB_CLAUDE_BIN" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
  log "Claude Code version: ${ver:-unknown}"
}

# ~/.local/bin, where Hermes and the mc- commands live, on the PATH of every new terminal. bash reads
# ~/.bashrc and zsh reads ~/.zshrc, and zsh is a Mac's Terminal since 2019: until 18 October 2026
# only ~/.bashrc got the line, so a new Terminal window on a Mac found neither hermes nor one mc-
# command. zsh gets it wherever it is the shell or has settings of its own; a Mac's login bash reads
# ~/.bash_profile, which gets it when there is one. On a Mac with Apple's chip Homebrew lives in
# /opt/homebrew, which its own installer only TELLS you to put on PATH, and Node.js, which every
# mc- command runs on, lives there: so its line goes into ~/.zprofile too, where Homebrew says.
# KB_PERSIST_OS stands in for uname in the tests.
kb_persist_path() {
  local os rc shell="${SHELL:-}"
  os="${KB_PERSIST_OS:-$(uname -s 2>/dev/null)}"
  for rc in "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.bash_profile"; do
    if [ "$rc" = "$HOME/.zshrc" ] && [ "$os" != Darwin ] && [ ! -f "$rc" ] && [ "${shell##*/}" != zsh ]; then continue; fi
    if [ "$rc" = "$HOME/.bash_profile" ] && { [ "$os" != Darwin ] || [ ! -f "$rc" ]; }; then continue; fi
    grep -q '\.local/bin' "$rc" 2>/dev/null && continue
    # shellcheck disable=SC2016  # the literal string is what belongs in the file
    printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$rc"
  done
  if [ "$os" = Darwin ] && [ -x "${KB_HOMEBREW:-/opt/homebrew/bin/brew}" ] \
     && ! grep -qs 'brew shellenv' "$HOME/.zprofile" "$HOME/.zshrc"; then
    # shellcheck disable=SC2016
    printf '\neval "$(%s shellenv)"\n' "${KB_HOMEBREW:-/opt/homebrew/bin/brew}" >> "$HOME/.zprofile"
  fi
  return 0
}

# kb_find_homebrew: a Homebrew that is installed but not on this terminal's PATH yet, which is how
# its own installer leaves a Mac with Apple's chip until a new window opens, is used anyway.
kb_find_homebrew() {
  local brew
  command -v brew >/dev/null 2>&1 && return 0
  for brew in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$brew" ]; then eval "$("$brew" shellenv)"; return 0; fi
  done
  return 1
}

# --- GitHub CLI --------------------------------------------------------------
# Why this is here at all: it is what lets a reader authenticate with a one-time
# code on their phone instead of creating a personal access token by hand. It
# also replaces the ssh-keygen + deploy-key dance, because gh sets up git's
# credentials as part of signing in.
#
# The apt block below is copied from GitHub's own install_linux.md (verified
# 2026-08-06), with `sudo` swapped for sudo_cmd so it also works as root, where
# there is often no sudo binary at all.
ensure_gh() {
  if command -v gh >/dev/null 2>&1; then
    log "GitHub CLI is already here. Reusing it."
    return 0
  fi

  log "Installing the GitHub CLI..."
  need_tools wget

  local keyring="/etc/apt/keyrings/githubcli-archive-keyring.gpg"
  local tmp; tmp="$(mktemp)"

  sudo_cmd mkdir -p -m 755 /etc/apt/keyrings
  wget -nv -O "$tmp" https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    || die "Could not download GitHub's signing key. Check the machine has internet."
  sudo_cmd tee "$keyring" < "$tmp" >/dev/null
  rm -f "$tmp"
  sudo_cmd chmod go+r "$keyring"
  sudo_cmd mkdir -p -m 755 /etc/apt/sources.list.d
  printf 'deb [arch=%s signed-by=%s] https://cli.github.com/packages stable main\n' \
    "$(dpkg --print-architecture)" "$keyring" \
    | sudo_cmd tee /etc/apt/sources.list.d/github-cli.list >/dev/null
  sudo_cmd apt-get update -y >/dev/null 2>&1
  sudo_cmd apt-get install -y gh >/dev/null \
    || die "Could not install the GitHub CLI. Run 'sudo apt install gh' by hand and read what it says."

  command -v gh >/dev/null 2>&1 || die "The GitHub CLI installed but is not on PATH."
  log "GitHub CLI $(gh --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
}

# --- Asking the person in front of us ----------------------------------------
# There are two different ways to reach a human, and an installer like this hits
# both in a single run:
#
#   1. Started as `curl … | bash`: our stdin is the pipe carrying the script, so
#      reading from it would eat the rest of the script. We must open /dev/tty.
#   2. After `su - ai`: /dev/tty is owned by the login that opened it (root), so
#      the new user CANNOT open it. But the file descriptors handed over by the
#      exec still point at the terminal and still work.
#
# Checking only for (1) is what a plain `: < /dev/tty` test does, and it reports
# "no terminal" for every run that has switched user - which is every real run of
# this installer. Found on a live Ubuntu 24.04 box, where the install stopped at
# the sign-in with a terminal sitting right there. So resolve which channel we
# have, once, and use that everywhere.
# These two are separate functions so the decision below can be tested without a
# real terminal, which is the only reason the bug survived to a live box.
kb_stdin_is_tty()   { [ -t 0 ]; }
kb_can_open_tty()   { { : < /dev/tty; } >/dev/null 2>&1; }

KB_TTY=""
kb_resolve_tty() {
  [ -n "$KB_TTY" ] && return 0
  # Order matters. Ask "do I already have one?" BEFORE "can I open one?",
  # because after su the answer to the second is no and the first is yes.
  if kb_stdin_is_tty; then KB_TTY="inherited"
  elif kb_can_open_tty; then KB_TTY="device"
  else KB_TTY="none"; fi
}
have_tty() { kb_resolve_tty; [ "$KB_TTY" != "none" ]; }

# Say something to the human, whichever channel we have.
kb_tell() {
  kb_resolve_tty
  case "$KB_TTY" in
    inherited) printf '%s\n' "$*" >&2 ;;
    device)    printf '%s\n' "$*" > /dev/tty ;;
  esac
}

# Read one line from the human into the named variable.
kb_read() {
  kb_resolve_tty
  case "$KB_TTY" in
    inherited) IFS= read -r "$1" || true ;;
    device)    IFS= read -r "$1" < /dev/tty || true ;;
    *)         eval "$1=''" ;;
  esac
}

# Run an interactive command (a sign-in that prints a code and waits) on
# whichever channel reaches the human.
kb_run_interactive() {
  kb_resolve_tty
  case "$KB_TTY" in
    inherited) "$@" ;;
    device)    "$@" < /dev/tty > /dev/tty 2>&1 ;;
    *)         return 1 ;;
  esac
}

# --- The two sign-ins, which MUST happen here and not later ------------------
# Both of these print a code and wait for a human to come back. That only works
# while this script still owns the terminal. Once we hand over to Claude Code,
# every command runs to completion before Claude sees any output, so anything
# that waits on a person waits forever. This is the single most expensive
# ordering mistake available in an installer like this, so both sign-ins are
# done here, up front, on the real terminal.

# Signs Claude Code in to the reader's own Anthropic account.
#
# `auth login`, not `setup-token`. Both work; they are different jobs.
#
# `setup-token` mints a long-lived token and PRINTS IT for you to store yourself,
# typically as CLAUDE_CODE_OAUTH_TOKEN. That is a perfectly good pattern and it
# is what the book's own server does, because brief.sh sources ~/.mc-env with
# `set -a` and so picks the variable up. It does not, on its own, sign the
# machine in: right after it runs, `auth status` still says loggedIn:false.
#
# This installer used `setup-token` first and then checked "is this machine
# signed in?", which is a question `setup-token` never claimed to answer. That
# check failed, correctly, because nothing had captured the printed token.
#
# `auth login` is the better fit HERE for two reasons that have nothing to do
# with the other command being wrong: nothing has to be scraped out of an
# interactive program's output, and no secret is ever put on screen. Verified on
# Ubuntu 24.04 that the credential it writes works for a completely clean,
# non-interactive run - which is what cron does at three in the morning.
ensure_claude_signin() {
  [ -n "${KB_CLAUDE_BIN:-}" ] || die "ensure_claude_signin called before ensure_claude_code."

  if "$KB_CLAUDE_BIN" auth status 2>/dev/null | grep -q '"loggedIn": *true'; then
    log "Claude Code is already signed in here."
    return 0
  fi

  have_tty || die "Claude Code is not signed in, and there is no terminal to sign in through.
   Run this installer directly on the machine instead of piping it through something."

  kb_tell "
  ---------------------------------------------------------------
  Claude Code needs to be signed in to your account.

  This machine has no web browser, so it cannot open the sign-in
  page itself. What happens instead:

    1. It prints a long web address below.
    2. You open that address on the computer or phone you are
       reading this on.
    3. You approve it there, and it gives you back a short code.
    4. You paste that code here.

  Read the approval screen before you accept it. It says the
  server's work is paid out of the subscription you already have.
  ---------------------------------------------------------------
"

  kb_run_interactive "$KB_CLAUDE_BIN" auth login --claudeai \
    || die "Sign-in did not finish. Run '$KB_CLAUDE_BIN auth login' by hand and read what it says."

  "$KB_CLAUDE_BIN" auth status 2>/dev/null | grep -q '"loggedIn": *true' \
    || die "Sign-in ran but Claude Code still reports it is not signed in.
   If you used 'setup-token' by hand, that is why: it prints a token and stores
   nothing. Run '$KB_CLAUDE_BIN auth login' instead."
  ok "Claude Code is signed in"
}

# Signs the GitHub CLI in with a one-time code, which is what replaces making a
# personal access token by hand AND the whole deploy-key dance: signing in this
# way also teaches git how to push, so nothing has to be pasted into a website.
ensure_gh_auth() {
  command -v gh >/dev/null 2>&1 || die "ensure_gh_auth called before ensure_gh."

  if gh auth status >/dev/null 2>&1; then
    log "GitHub is already signed in here as $(gh api user --jq .login 2>/dev/null || echo 'an existing account')."
    return 0
  fi

  have_tty || die "GitHub is not signed in, and there is no terminal to sign in through."

  kb_tell "
  ---------------------------------------------------------------
  Now the same thing for GitHub, which is where your folder is
  backed up.

  It will show you a short code and a web address. Open that
  address on your phone or laptop, type the code, and approve.

  You do not need to make a token, and you do not need to paste
  any key into a website. Signing in this way also sets up the
  permission this machine needs to push your files back.
  ---------------------------------------------------------------
"

  kb_run_interactive gh auth login --hostname github.com --git-protocol https --web --skip-ssh-key \
    || die "GitHub sign-in did not finish. Run 'gh auth login' by hand and read what it says."

  gh auth status >/dev/null 2>&1 || die "Sign-in ran but GitHub still reports this machine is not signed in."
  gh auth setup-git >/dev/null 2>&1 || warn "Signed in, but could not set git up to use it. 'gh auth setup-git' will fix that."
  ok "GitHub is signed in as $(gh api user --jq .login 2>/dev/null || echo 'you')"
}

# ask "Question" "default" -> answer on stdout
ask() {
  local prompt="$1" default="${2:-}" answer=""
  have_tty || { printf '%s' "$default"; return 0; }
  if [ -n "$default" ]; then
    kb_tell "$(printf "\033[1;34m[%s]\033[0m %s [%s]: " "$KB_TAG" "$prompt" "$default")"
  else
    kb_tell "$(printf "\033[1;34m[%s]\033[0m %s: " "$KB_TAG" "$prompt")"
  fi
  kb_read answer
  printf '%s' "${answer:-$default}"
}

# ask_secret "Question" -> like ask, but what is typed or pasted does not show. A key is a
# password: it should not sit in the terminal's scrollback, where the next screenshot or
# screen share finds it. Echo is switched off on the same channel kb_read uses and ALWAYS
# switched back on, including when the read is interrupted. Where stty is missing or the
# channel is not a terminal, this is plain ask: a visible prompt beats no prompt.
ask_secret() {
  local prompt="$1" answer="" tty_dev=""
  have_tty || { printf ''; return 0; }
  kb_resolve_tty
  case "$KB_TTY" in device) tty_dev=/dev/tty ;; inherited) tty_dev=/dev/stdin ;; esac
  kb_tell "$(printf "\033[1;34m[%s]\033[0m %s (it stays hidden), then press Enter: " "$KB_TAG" "$prompt")"
  if [ -n "$tty_dev" ] && command -v stty >/dev/null 2>&1 && stty -echo < "$tty_dev" 2>/dev/null; then
    trap 'stty echo < "'"$tty_dev"'" 2>/dev/null' INT TERM
    kb_read answer
    stty echo < "$tty_dev" 2>/dev/null
    trap - INT TERM
    kb_tell ""
  else
    kb_read answer
  fi
  printf '%s' "$answer"
}

# ask_yes "Question" "y" -> returns 0 for yes, 1 for no
ask_yes() {
  local answer; answer="$(ask "$1 (y/n)" "${2:-y}")"
  case "$answer" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# --- Becoming the right user -------------------------------------------------
# Our installers keep needing the same two-account dance: root is what you are
# handed when you rent a machine, and root is exactly what the assistant must
# not be. Paperclip's installer solved this alone; now everyone gets it.
#
# Needs KB_SELF_URL set by the caller, because a script running as `curl | bash`
# has no file on disk to re-run.
reexec_as_user() {
  local target="$1"
  kb_is_root || return 0

  [ -n "${KB_SELF_URL:-}" ] || die "reexec_as_user needs KB_SELF_URL set to this script's own address."

  if ! id -u "$target" >/dev/null 2>&1; then
    log "Making the account '$target', which is the one your assistant will live in."
    adduser --disabled-password --gecos "" "$target" >/dev/null \
      || die "Could not create the account '$target'."
  fi

  # The account writes its own copy; root never does. On a second run that account belongs to an assistant
  # that has been at work: it could have put a link at this name, and a root that writes and then gives the
  # file away would overwrite, and hand over, whatever the link points to.
  local home carry fresh
  home="$(getent passwd "$target" 2>/dev/null | cut -d: -f6)"; [ -n "$home" ] || home="/home/$target"
  carry="$home/.kit-bootstrap-resume.sh"
  fresh="$(mktemp)" || die "Could not make a temporary file for this installer."
  curl -fsSL "$KB_SELF_URL" -o "$fresh" || die "Could not re-download this installer to hand it to '$target'."
  su - "$target" -c "rm -f '$carry' && cat > '$carry' && chmod 0755 '$carry'" < "$fresh" \
    || die "Could not hand this installer to '$target'."
  rm -f "$fresh"

  log "Switching to the '$target' account. Everything from here runs without root."
  # Hand the terminal over. After this the new user cannot OPEN /dev/tty, because
  # it belongs to the login that opened it. These inherited descriptors keep
  # working, and kb_resolve_tty on the other side detects exactly that.
  kb_resolve_tty
  if [ "$KB_TTY" = "device" ]; then
    exec su - "$target" -c "KB_REEXEC=1 bash '$carry'" < /dev/tty
  else
    exec su - "$target" -c "KB_REEXEC=1 bash '$carry'"
  fi
}

# --- Handing over to Claude Code ---------------------------------------------
# Every installer ends the same way: bash has done the parts that are the same
# for everybody, and the rest is a conversation. This is that handover, plus the
# headless fallback each one used to hand-roll.
#
# A freshly installed Claude Code stops for THREE first-run questions before it
# will look at a prompt, and an installer that hands over without answering them
# strands the person in a wizard they were never told about:
#
#   1. a theme picker
#   2. "Claude account or Console account?" - asked even when auth login has
#      already succeeded, and answering it starts a SECOND sign-in
#   3. "Do you trust this folder?", asked per directory
#
# All three are settings, so answer them here. Signing in and then being asked to
# sign in again is the one that really hurts: on a live run it sent the reader
# back to a fresh OAuth URL seconds after they had finished the first one.
#
# On (3): pre-accepting the trust prompt is right in this context and only this
# one. The folder is the person's own repository, which they just named, and this
# installer is what put it there and what is starting Claude in it.
kb_skip_claude_first_run() {
  local workdir="$1" cfg="$HOME/.claude.json" ver tmp
  command -v jq >/dev/null 2>&1 || return 0
  ver="$("$KB_CLAUDE_BIN" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
  [ -f "$cfg" ] || echo '{}' > "$cfg"
  tmp="$(mktemp)"
  jq --arg v "$ver" --arg d "$workdir" '
      .hasCompletedOnboarding    = true
    | .lastOnboardingVersion     = $v
    | .theme                     = (.theme // "dark")
    | .fullscreenUpsellSeenCount = ((.fullscreenUpsellSeenCount // 0) + 9)
    | .projects                  = ((.projects // {}) * { ($d): (((.projects // {})[$d] // {})
        + { hasTrustDialogAccepted: true, projectOnboardingSeenCount: 1 }) })
  ' "$cfg" > "$tmp" 2>/dev/null && mv "$tmp" "$cfg" || {
    rm -f "$tmp"
    # Soft failure on purpose: a wizard the reader has to click through is a far
    # better outcome than a broken install. But say so, because otherwise the
    # three questions arrive with no explanation of where they came from.
    warn "Could not pre-answer Claude Code's first-run questions. It may ask you
   about a colour theme, which account to use, and whether you trust this folder.
   Answer them and it will carry on."
  }
}

# Give the assistant permission to work, in advance.
#
# The book teaches exactly this, in its chapter on the always-on server, and it applies here
# itself: on a laptop the leash is a question, and on a server there is nobody
# awake to answer it, so a question is a refusal. Without this the reader is
# asked to approve every single file read, one at a time, during their own
# install. Safety comes from the account being able to reach almost nothing.
#
# Never clobbers an existing settings.json - it is backed up first, the way the
# Hermes kit does it, because a machine may already be somebody's working setup.
#
# WRITE ONLY KEYS THAT ARE IN THE SCHEMA. This file is Claude Code's own, and it
# rewrites it. A profile carrying an explanatory "_comment" array and a custom
# marker key was silently replaced with a two-line file of Claude Code's own
# settings the moment it started, which took the permissions with it and put the
# reader back to approving every file read one at a time. Verified on Ubuntu
# 24.04: identical profile minus those two keys survives untouched. So the
# explanation lives in settings/README.md, and "is this ours?" is answered by
# comparing the file with the source rather than by tagging it.
kb_grant_working_permissions() {
  local src="$1" dest="$HOME/.claude/settings.json" tmp d
  [ -f "$src" ] || { warn "No permission profile at $src; Claude Code will ask before every step."; return 0; }
  mkdir -p "$HOME/.claude"

  # Folders outside the one Claude is started in go in the settings, not on the
  # command line. `--add-dir` takes a variable number of values, so a trailing
  # prompt argument is swallowed as one more directory and never runs: on a live
  # box Claude Code opened at an empty prompt and just sat there.
  if [ -n "${KB_EXTRA_DIRS:-}" ] && command -v jq >/dev/null 2>&1; then
    local dirs="[]"
    for d in ${KB_EXTRA_DIRS}; do
      [ -d "$d" ] && dirs="$(printf '%s' "$dirs" | jq --arg d "$d" '. + [$d]')"
    done
    tmp="$(mktemp)"
    jq --argjson dirs "$dirs" '.permissions.additionalDirectories = $dirs' "$src" > "$tmp" 2>/dev/null \
      && src="$tmp"
  fi

  if [ -f "$dest" ] && ! cmp -s "$dest" "$src"; then
    cp "$dest" "$dest.before-install"
    log "Kept your existing Claude settings as settings.json.before-install"
  fi
  cp "$src" "$dest"
  [ -n "${tmp:-}" ] && rm -f "$tmp"
  return 0
}

# handoff "<the prompt>" [working directory]
#
# Set KB_EXTRA_DIRS to a space-separated list of folders outside the working
# directory that the assistant must be able to read. The permission profile's
# Read(**) is scoped to the project folder, so an installer whose instructions
# live somewhere else (the kit, the shared step sheets) still gets a permission
# prompt for every one of them - which on a server is the same as a refusal.
handoff() {
  local prompt="$1" workdir="${2:-$PWD}"
  [ -n "${KB_CLAUDE_BIN:-}" ] || die "handoff called before ensure_claude_code."
  kb_skip_claude_first_run "$workdir"
  [ -n "${KB_PERMISSION_PROFILE:-}" ] && kb_grant_working_permissions "$KB_PERMISSION_PROFILE"

  # Extra folders are handled in the settings file above, deliberately NOT with
  # --add-dir. See kb_grant_working_permissions for why.

  if have_tty; then
    log "Everything the machine can do on its own is done. Starting the setup conversation..."
    echo
    cd "$workdir" || die "No folder at $workdir."
    kb_resolve_tty
    if [ "$KB_TTY" = "device" ]; then
      exec "$KB_CLAUDE_BIN" "$prompt" < /dev/tty
    else
      exec "$KB_CLAUDE_BIN" "$prompt"
    fi
  fi

  cat <<EOF

===================================================================
The groundwork is installed, but there is no terminal here to talk
to you through (this looks like a piped or automated run).

To finish, run:

  cd $workdir && $KB_CLAUDE_BIN

Then paste this one line:

  $prompt
===================================================================
EOF
}

# --- The skills room, and the one rule that keeps it a single room -----------
#
# WHY THIS EXISTS, AND WHAT IT REPLACES. Until 2026-09-01 the installer ran three
# lines that looked harmless: if the mission control had a .claude/skills folder, link
# .agents/skills to it and say "assistants other than Claude Code can now read
# them too". On a mission control whose recipes live in the VISIBLE skills/ room, which is the
# arrangement the book teaches, that sentence was false. The starter top-up had
# just created an EMPTY .claude/skills, so the link pointed every non-Claude
# assistant at an empty folder while the reader's recipes sat in skills/ untouched
# and unreachable. Measured on a real reader-shaped mission control: 0 recipes reachable, 6
# present, and a green tick printed over it.
#
# So the rule is one real folder and links to it, never two real folders, and the
# installer must COUNT what it wired rather than trust that it wired anything.

# kb_json_str <text>
# One string, quoted for JSON. Paths are not always tame: a reader's folder can
# hold a space, and on some machines a backslash.
kb_json_str() {
  printf '"%s"' "$(printf '%s' "${1:-}" | sed 's/\\/\\\\/g; s/"/\\"/g')"
}

# kb_count_recipes <dir>
# How many recipes a folder holds, counting both shapes the book has ever used:
# a flat <name>.md, and a <name>/SKILL.md folder. Always prints a number and
# always succeeds, so it is safe inside a test.
kb_count_recipes() {
  local d="${1:-}" n
  [ -n "$d" ] && [ -d "$d" ] || { printf '0'; return 0; }
  # -L, and it matters. Once .claude/skills is a LINK to the visible room, a
  # plain find treats it as a symlink rather than a directory and descends into
  # nothing, so the count comes back 0 for a door that reaches every recipe. The
  # first version of this function did exactly that and cried wolf on a mission control it
  # had just wired correctly.
  n=$( { find -L "$d" -maxdepth 1 -type f -name '*.md' 2>/dev/null
         find -L "$d" -maxdepth 2 -type f -name 'SKILL.md' 2>/dev/null
       } | sort -u | grep -c . ) || n=0
  printf '%s' "$n"
  return 0
}

# kb_skills_room <mc-dir>
# Print the folder this reader's recipes ACTUALLY live in. Detected, never
# assumed: a mission control built under the Claude-only batch keeps them in .claude/skills,
# and a mission control built by the book keeps them in the visible skills/. The visible room
# wins when both hold something, because it is the one the reader can see and the
# one the book walks them through.
kb_skills_room() {
  local godspeed="${1:-}"
  [ -n "$godspeed" ] || return 1
  if [ "$(kb_count_recipes "$godspeed/skills")" -gt 0 ]; then printf '%s' "$godspeed/skills"; return 0; fi
  if [ "$(kb_count_recipes "$godspeed/.claude/skills")" -gt 0 ]; then printf '%s' "$godspeed/.claude/skills"; return 0; fi
  # An empty or brand new mission control: the visible room is the right answer, not a hidden
  # folder we would then have to teach as a room.
  printf '%s' "$godspeed/skills"
  return 0
}

# kb_skills_gitignore <mission control> <real-room>
# Keep git honest about the hidden doors. On Windows the doors are junctions, and git
# there sees a junction as an ordinary folder: `git add -A` would commit the recipes a
# second time under .claude/skills, and a Linux clone would then hold two real copies
# that drift, which is the one thing the single room exists to prevent. So every door
# that is a LINK is listed in .gitignore and untracked; the real room is never touched.
# A Claude-era mission control whose real room IS .claude/skills keeps that folder tracked.
kb_skills_gitignore() {
  local godspeed="${1:-}" real="${2:-}" gi door rel
  [ -n "$godspeed" ] && [ -n "$real" ] || return 0
  git -C "$godspeed" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  gi="$godspeed/.gitignore"
  for rel in .claude/skills .agents/skills; do
    door="$godspeed/$rel"
    # the real room is never ignored, whatever its name
    [ "$(cd "$door" 2>/dev/null && pwd -P)" = "$(cd "$real" 2>/dev/null && pwd -P)" ] && [ ! -L "$door" ] && continue
    [ -L "$door" ] || [ -d "$door" ] || continue
    grep -qxF "$rel" "$gi" 2>/dev/null || grep -qxF "$rel/" "$gi" 2>/dev/null || printf '%s
' "$rel" >> "$gi"
    if [ -n "$(git -C "$godspeed" ls-files "$rel" 2>/dev/null)" ]; then
      git -C "$godspeed" rm -r -q --cached "$rel" >/dev/null 2>&1         && ok "skills: $rel is a door, not a room, so git stops tracking it (the recipes stay tracked in ${real#"$godspeed"/})"
    fi
  done
  return 0
}

# kb_point_at_room <link-path> <real-room>
# Make <link-path> resolve to <real-room>, whatever it is today. Repairs a link
# pointing somewhere else, and refuses to destroy a real folder that holds work:
# that folder is carried in and moved aside with a timestamp, never deleted.
kb_point_at_room() {
  local link="${1:-}" room="${2:-}" stash f
  [ -n "$link" ] && [ -n "$room" ] || return 1
  # Already resolving to the room, and that covers two cases at once: a link
  # written earlier with a different spelling of the same path, AND the mission control whose
  # real room IS this very folder. Without the second, a Batch AJ mission control whose
  # recipes live in .claude/skills would have this function copy that folder into
  # itself and then move it aside, which is the worst outcome in the file.
  if [ "$(cd "$link" 2>/dev/null && pwd -P)" = "$(cd "$room" 2>/dev/null && pwd -P)" ]; then
    return 0
  fi
  if [ -L "$link" ]; then
    rm -f "$link"
  elif [ -d "$link" ]; then
    if [ "$(kb_count_recipes "$link")" -gt 0 ]; then
      for f in "$link"/*; do
        [ -e "$f" ] || continue
        [ -e "$room/$(basename "$f")" ] || cp -R "$f" "$room/" 2>/dev/null || true
      done
      stash="$link.replaced-$(date +%Y%m%d%H%M%S)"
      mv "$link" "$stash" 2>/dev/null || return 1
      ok "skills: recipes found in $link were carried into $room, and the old folder is kept at $stash"
    else
      # The empty placeholder the old installer made. Nothing to lose.
      rm -rf "$link" 2>/dev/null || return 1
    fi
  fi
  mkdir -p "$(dirname "$link")" 2>/dev/null || true
  ln -sfn "$room" "$link" 2>/dev/null || return 1
  return 0
}

# kb_hermes_skills_dir <absolute-room>
# Tell Hermes to read the reader's room, WITHOUT throwing away anything already
# configured there. `hermes config set` REPLACES a list, so a blind set is how a
# reader loses the team folder they added last month. Read, merge, write.
#
# WHICH hermes is settled by KB_HERMES_BIN, defaulting to whatever is on PATH.
# That is not decoration. It is what lets the test suite point this at a stub
# instead of at the machine's real assistant: on 2026-09-01 an early run of this
# very function, exercised from a scratch folder, wrote a temp path into the
# author's own live config. A test that can reach the real thing eventually will.
# It also covers the machine where hermes is installed but not on PATH, which is
# the same gap cron and systemd already have.
kb_hermes_skills_dir() {
  local room="${1:-}" cur line json="" hermes_bin
  hermes_bin="$(kb_hermes_bin)"
  [ -n "$room" ] || return 1
  command -v "$hermes_bin" >/dev/null 2>&1 || {
    ok "skills: Hermes is not on this machine yet, so there is nothing to tell it. Run this again once it is."
    return 0
  }
  cur="$(kb_hermes_list skills.external_dirs)"
  if printf '%s\n' "$cur" | grep -qxF "$room"; then
    ok "skills: Hermes already reads $room"
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in ""|"[]") continue ;; esac
    json="$json$(kb_json_str "$line"),"
  done <<EOF
$cur
EOF
  json="[$json$(kb_json_str "$room")]"
  if kb_hermes_run config set skills.external_dirs "$json" >/dev/null 2>&1; then
    # READ IT BACK. Hermes 0.20.0 stores a JSON list as a plain string, which its
    # own readers then ignore, so the setting lands and does nothing. A success
    # line over an inert setting is the workspace lie again, so the truth is said
    # out loud instead. Not fatal: the links keep every recipe reachable.
    if kb_hermes_list_has skills.external_dirs "$room"; then
      ok "skills: Hermes now reads $room"
    else
      warn "skills: this Hermes stored the room as text it does not read, so Hermes
     itself will not see $room until Hermes is updated. Your recipes stay
     reachable through the links either way."
    fi
  else
    warn "skills: could not tell Hermes to read $room.
     Run this by hand: hermes config set skills.external_dirs '$json'"
  fi
  return 0
}

# kb_wire_skills <mc-dir>
# The whole job: find the real room, point every other name at it, tell Hermes
# where it is, then PROVE it by counting what is reachable through the door the
# old code got backwards.
kb_wire_skills() {
  local godspeed="${1:-}" room real have reach
  [ -n "$godspeed" ] || { warn "kb_wire_skills needs the mission control folder"; return 1; }
  room="$(kb_skills_room "$godspeed")"
  mkdir -p "$room"
  real="$(cd "$room" && pwd -P)"
  have="$(kb_count_recipes "$real")"

  # Claude Code only ever looks in .claude/skills, and the book keeps that door
  # open for the developer's chapter, so it becomes a LINK to the visible room.
  # This is the direction the old code had backwards.
  kb_point_at_room "$godspeed/.claude/skills" "$real" \
    || warn "skills: could not point $godspeed/.claude/skills at $real"
  # .agents/skills is the same story for everything that is not Claude Code.
  kb_point_at_room "$godspeed/.agents/skills" "$real" \
    || warn "skills: could not point $godspeed/.agents/skills at $real"

  kb_hermes_skills_dir "$real"
  kb_skills_gitignore "$godspeed" "$real"

  # THE ASSERTION THAT WOULD HAVE CAUGHT THE OLD BUG ON THE DAY IT SHIPPED.
  # A green tick over an empty room is worse than a red one, because the reader
  # stops looking.
  reach="$(kb_count_recipes "$godspeed/.claude/skills")"
  if [ "$have" -gt 0 ] && [ "$reach" -eq 0 ]; then
    warn "skills: $have recipe(s) live in $real but nothing can reach them through $godspeed/.claude/skills.
     Nothing was moved and nothing was lost. Do not trust a recipe to fire until this is sorted."
    return 1
  fi
  if [ "$have" -gt 0 ]; then
    ok "skills: $have recipe(s) in $real, and every assistant reads that one folder"
  else
    ok "skills: your room is ready at $real, and every assistant already knows to read it"
  fi
  return 0
}

# --- Telling Hermes where the mission control is, and PROVING it -------------------------
#
# WHY THIS IS THE MOST CAREFUL BLOCK IN THE FILE. Six ways of pointing Hermes at a
# folder are now known, measured on hardware, and only two of them work. Four are
# silent no-ops, and the kit shipped one of them.
#
#   hermes config set workspace <mission control>   not a recognised key. Hermes warns, and the
#                                       kit sent the warning to /dev/null and told
#                                       the reader it had worked. SHIPPED.
#   --in <dir> on the -z one-shot       read only in cmd_chat, which a one-shot
#                                       never reaches
#   cd before launching                 ignored; the agent lands in $HOME, and when
#                                       terminal.cwd is set, cd loses outright
#   WorkingDirectory= in the unit       pinned to HERMES_HOME upstream on purpose,
#                                       because a movable path crash-loops at CHDIR
#   terminal.cwd                        WORKS
#   --workdir on a cron job             WORKS, per job, overrides terminal.cwd, and
#                                       is the only thing that injects AGENTS.md
#
# So terminal.cwd is not one of several options. It is the only lever for the
# interactive and one-shot paths, proved by a matched pair in both directions: the
# agent reports the configured path as its own pwd and reads the file that lives
# there, while the shell that launched it stands somewhere else entirely.
#
# AND IT IS VERIFIED BY A FILE READ, NEVER BY READING THE SETTING BACK. Three
# mechanisms in this family already read back perfectly and did nothing. The failure
# this guards against is the worst shape there is: AGENTS.md is found from the launch
# directory, so the assistant knows the house rules and still cannot open the folder
# those rules describe. From the outside that looks like it is working.

# kb_hermes_bin
# Which hermes to talk to. See kb_hermes_skills_dir for why this hook exists rather
# than a bare `hermes`: an early run of that function found the real one on PATH and
# wrote a temporary path into the author's own live configuration.
kb_hermes_bin() { printf '%s' "${KB_HERMES_BIN:-hermes}"; }

# kb_hermes_here
# Is there a Hermes on this machine at all?
kb_hermes_here() { command -v "$(kb_hermes_bin)" >/dev/null 2>&1; }

# kb_yaml_unquote <text>
# Strip the single quotes a YAML writer puts around a value that would otherwise be
# ambiguous, and unescape the doubled quotes inside.
#
# WHY THIS IS NOT OPTIONAL. Every deny rule the kit ships starts with `*`, and a `*` at
# the start of a YAML scalar means an ALIAS, so `hermes config get` hands all eighteen of
# them back QUOTED. Reading them back without this is how a second install run added the
# same eighteen rules again AND wrote the quote characters into them: the list grew to
# thirty-six entries, half of which matched no command at all. Found by running the
# installer twice on real hardware. A stub that echoes back whatever it was given can
# never show this, and ours did not.
#
# The loop exists because a config already corrupted that way carries several layers.
kb_yaml_unquote() {
  local v="${1:-}" prev="" q
  # The quote character in a variable, and every use of it quoted. A bare ' inside
  # ${v#'} does NOT mean "strip a quote": the shell reads it as opening a quoted
  # section and the strip silently does nothing, which is exactly how the first version
  # of this function passed its own tests and then failed on the box.
  q=$(printf '\047')
  while [ "$v" != "$prev" ]; do
    prev="$v"
    case "$v" in
      "$q"?*"$q") v="${v#"$q"}"; v="${v%"$q"}"; v="$(printf '%s' "$v" | sed "s/$q$q/$q/g")" ;;
    esac
  done
  printf '%s' "$v"
}

# kb_hermes_list <key>
# A list-valued Hermes setting, one clean value per line. `config get` prints "- value"
# per entry, an unset key prints "Config key not set" and exits 1, and an empty list
# prints []. All three mean "nothing" to a caller merging into it.
#
# ONLY "- " LINES ARE ENTRIES. Hermes 0.20.0 stores a JSON list as one plain string
# and `config get` echoes that string back RAW, and a read that treated the echo as
# an entry fed it into the next merge, which nested the whole list one level deeper
# on every single run. Measured on the book's own rehearsal server. A string is not
# a list, so it is not returned as one.
kb_hermes_list() {
  local key="${1:-}" line
  [ -n "$key" ] || return 0
  kb_hermes_here || return 0
  kb_hermes_run config get "$key" 2>/dev/null     | grep '^[[:space:]]*-[[:space:]]'     | sed 's/^[[:space:]]*-[[:space:]]*//'     | while IFS= read -r line || [ -n "$line" ]; do
        # `|| [ -n "$line" ]`, because a plain read DROPS a final line with no newline
        # after it, and that silently lost the last rule on every single run. The
        # eighteenth rule was therefore never seen as already present, so every re-run
        # added it again. Caught by a test that counted, not by one that looked.
        case "$line" in *"Config key not set"*) continue ;; ""|"[]") continue ;; esac
        kb_yaml_unquote "$line"
        printf '
'
      done
}

# kb_hermes_list_has <key> <value>
# Is <value> one of the entries of the list-valued setting <key>? Exit 0 yes, 1 no.
#
# NEVER `kb_hermes_list KEY | grep -q VALUE` in a script that sets pipefail, which every
# script in this family does. grep -q exits on the first match, the list producer's next
# write meets a closed pipe and dies with 141, and pipefail reports the pipeline as
# failed although the value was there. That is how the server installer wrote all
# eighteen deny rules, had Hermes refuse the firewall reset, and still printed "the
# leash is NOT on" (2026-09-02). Capture the whole list first; a printf of a captured
# string is one write, complete before grep can close anything.
kb_hermes_list_has() {
  local have
  have="$(kb_hermes_list "${1:-}")"
  printf '%s
' "$have" | grep -qxF -- "${2:-}"
}

# kb_hermes_has_credential
# Is there a provider Hermes can actually call? Without one the file-read proof
# cannot run, and reporting that as a failed setting would be a lie: on a first
# install the reader has not signed in yet, and an installer that cries wolf on
# every fresh machine teaches people to ignore it.
kb_hermes_has_credential() {
  kb_hermes_here || return 1
  kb_hermes_run auth list 2>/dev/null | grep -qE '\([0-9]+ credential'
}

# kb_godspeed_proof_file
# Where kb_hermes_reads_godspeed leaves what Hermes actually said. Derived from $$, which is
# the same in a subshell as in its parent, so the caller can read what the subshell wrote.
kb_godspeed_proof_file() { printf '%s' "${TMPDIR:-/tmp}/kb-mc-proof.$$"; }

# kb_hermes_reads_godspeed <mission control>
# THE PROOF. Prints one of yes / no / unavailable, and always succeeds, so a caller
# branches on the word rather than on an exit status.
#
# Three details, and every one of them is load-bearing.
#
#   The token is never in the prompt. If it were, a model that could not open the
#   file could parrot it back and the check would pass on nothing.
#
#   The file is named RELATIVELY. An absolute path is read correctly from any working
#   directory at all, which is the exact thing under test.
#
#   The OUTPUT decides, never $?. A one-shot that reached no model still exits 0,
#   measured: "API call failed after 3 retries: HTTP 429" on stdout, exit status 0.
kb_hermes_reads_godspeed() {
  local godspeed="${1:-}" bin token marker prompt out
  : > "$(kb_godspeed_proof_file)" 2>/dev/null || true
  [ -n "$godspeed" ] && [ -d "$godspeed" ] || { printf 'unavailable'; return 0; }
  kb_hermes_here || { printf 'unavailable'; return 0; }
  kb_hermes_has_credential || { printf 'unavailable'; return 0; }
  bin="$(kb_hermes_bin)"
  marker=".mc-reachable-check"
  token="GODSPEEDREACH$(date +%Y%m%d%H%M%S)$$"
  printf '%s\n' "$token" > "$godspeed/$marker" 2>/dev/null || { printf 'unavailable'; return 0; }
  prompt="Read the file $marker in your current folder and reply with its contents and nothing else."
  # A one-shot can hang on a wedged provider, and an installer that never returns is
  # worse than one that reports it could not check.
  if command -v timeout >/dev/null 2>&1; then
    out="$(KB_HERMES_TIMEOUT=180 kb_hermes_run -z "$prompt" 2>&1)"
  else
    out="$(kb_hermes_run -z "$prompt" 2>&1)"
  fi
  rm -f "$godspeed/$marker" 2>/dev/null || true
  # Kept for the caller, so a message about a failure can quote the failure. It goes in a
  # FILE and not a variable: this function is called inside $( ), which is a subshell, so
  # anything it assigns dies with it. That cost one confused test.
  printf '%s' "$out" > "$(kb_godspeed_proof_file)" 2>/dev/null || true

  case "$out" in *"$token"*) printf 'yes'; return 0 ;; esac

  # NOT AN ANSWER ABOUT THE FOLDER AT ALL. If no model ran, the one-shot says nothing
  # about terminal.cwd, and blaming the wiring for a provider error is the same lie as
  # the workspace line, just pointed the other way. Measured: on the test server the
  # account default was a model its own subscription cannot serve, so every one-shot came
  # back "HTTP 400 ... not supported when using Codex with a ChatGPT account" and the
  # installer told the reader their mission control was half connected. It was not.
  case "$out" in
    *"HTTP 4"*|*"HTTP 5"*|*"API call failed"*|*"not supported"*|*"ate limit"*|    *"no authentication"*|*"not configured"*|*"credit"*|*"quota"*|*"nauthorized"*|    *"Connection"*|*"timed out"*|*"No provider"*|*"no provider"*|*"nference provider"*|*"AI provider"*)
      printf 'unreachable'; return 0 ;;
  esac
  printf 'no'
  return 0
}

# kb_point_hermes_at_godspeed <mission control>
# Set terminal.cwd to the mission control's absolute path, then prove the mission control is reachable.
# Never sets `workspace`, which is the line this replaces.
#
# KB_SKIP_GODSPEED_PROOF=1 skips the model call, for the test matrix and for a reader on
# a metered plan who would rather not spend a request on a check.
kb_point_hermes_at_godspeed() {
  local godspeed="${1:-}" bin abs cur reach
  [ -n "$godspeed" ] || { warn "kb_point_hermes_at_godspeed needs the mission control folder"; return 1; }
  [ -d "$godspeed" ] || { warn "kb_point_hermes_at_godspeed: no folder at $godspeed"; return 1; }
  abs="$(cd "$godspeed" && pwd -P)"

  if kb_beside; then
    ok "mission control: left Hermes pointing where it was. This mission control sits beside the one this computer works from."
    return 0
  fi

  kb_hermes_here || {
    ok "mission control: Hermes is not on this machine yet, so there is nothing to point at $abs. Run this again once it is."
    return 0
  }
  bin="$(kb_hermes_bin)"

  cur="$(kb_hermes_run config get terminal.cwd 2>/dev/null | head -n 1 | sed 's/[[:space:]]*$//')"
  if [ "$cur" = "$abs" ]; then
    ok "mission control: Hermes already works in $abs"
  elif kb_hermes_run config set terminal.cwd "$abs" >/dev/null 2>&1; then
    ok "mission control: Hermes now works in $abs"
  else
    warn "mission control: could not tell Hermes to work in $abs.
     Run this by hand: hermes config set terminal.cwd $abs"
    return 1
  fi

  if [ "${KB_SKIP_GODSPEED_PROOF:-0}" = "1" ]; then
    return 0
  fi

  reach="$(kb_hermes_reads_godspeed "$abs")"
  case "$reach" in
    yes)
      ok "mission control: and it can read a file in there, checked just now rather than assumed"
      return 0 ;;
    unavailable)
      ok "mission control: no provider is connected yet, so I could not prove the folder is readable.
       Sign in, run this again, and it will check."
      return 0 ;;
    unreachable)
      # Say what actually happened, and do not report a wiring failure that is not one.
      warn "mission control: I set the folder, but could not check it: Hermes could not reach a model
     just now. That is a provider problem and not a folder problem, so nothing here is
     broken. It said: $(head -n 1 "$(kb_godspeed_proof_file)" 2>/dev/null | cut -c1-160)
     Sort the model or provider out, run this again, and it will check."
      return 0 ;;
    *)
      # The answer is quoted because "half connected" and "the model ignored the
      # ask" look identical from the outside, and only the reply tells them apart.
      warn "mission control: Hermes says it works in $abs but could not read a file that is sitting there.
     That is the half-connected shape: it knows the rules in AGENTS.md and cannot open
     the folder those rules describe. It answered: $(head -n 1 "$(kb_godspeed_proof_file)" 2>/dev/null | cut -c1-160)
     Do not trust a job to find your files until this is sorted.
     Check with: hermes config get terminal.cwd"
      return 1 ;;
  esac
}

# --- The leash, translated rather than renamed --------------------------------
#
# WHAT THIS REPLACES, AND WHY IT IS NOT THE SAME FILE IN A NEW HAT.
# kb_grant_working_permissions writes ~/.claude/settings.json: a blanket allow
# (Read(**), Edit(**), Bash(*)) plus a long deny list of catastrophes. That shape
# exists because Claude Code has no floor of its own, so the kit had to supply both
# halves. Hermes DOES have a floor, so a one-for-one copy would be a rename.
#
# So the two halves were measured on stock Hermes 0.21.0, mode `smart`, on a clean
# account, with `hermes approvals test`, which returns a verdict without executing
# anything: 0 allow, 2 ask, 3 deny.
#
# THE ALLOW HALF IS ALREADY DONE, so this function writes no allowlist at all.
# Measured, every one of these came back 0 with nothing configured: git status, add,
# commit and push; cat; ls; mission control map; mc-check-keys; mc-compile-rules; node on a kit
# tool; hermes send; rm on a file; mv; tee; chmod on a mission control file. The kit's own work
# never prompts, so an allowlist would grant what is already granted. Writing one
# because the Claude file had one is exactly the rename the specification forbids.
#
# THE DENY HALF IS REAL, AND SMALLER THAN THE CLAUDE FILE. Hermes' hardline already
# refuses rm -rf / and /* and ~, shutdown, reboot, every mkfs, and dd onto a device.
# Those need no rule. What it does NOT refuse, measured with nothing configured:
#
#   allowed outright (0): shred, chmod 000 /etc/shadow, passwd root, userdel root,
#                         usermod -L root, iptables -F, ufw --force reset, history -c
#   only asked (2):       chmod 777 /etc, systemctl stop/disable/mask ssh
#
# An ask is not a refusal for a person at a keyboard, and the ssh ones lock you out of
# your own server. Those are what this list covers, and nothing else.
#
# AND THE PATTERN SHAPE MATTERS MORE THAN THE LIST. An approvals.deny entry is a glob
# matched against the WHOLE normalised command, which has two consequences that were
# measured rather than assumed and that make the difference between a safety feature
# and decoration:
#
#   "iptables" alone denies NOTHING, not even `iptables -F`, because it is not the
#   whole command.
#   "iptables *" denies `iptables -F` and `sudo iptables -F`... only if you also add
#   "sudo iptables" and "sudo iptables *". And `/sbin/iptables -F` and
#   `env iptables -F` still walk straight through all four.
#
# "*iptables -F*" catches all six spellings. The cost of a leading and trailing
# wildcard is that the phrase is denied wherever it appears in a command line, so
# every phrase here is chosen to be one no ordinary mission control command contains. Checked:
# `grep -r history <mission control>` is NOT caught by "*history -c*".
#
# Verified end to end on the test VPS before shipping: 18 dangerous spellings all
# denied, and 16 commands the kit itself runs all still silent.

# kb_hermes_deny_rules
# The shipped list, one per line. Kept as data so the self-check below can read the
# same thing the writer wrote, rather than a second copy that drifts.
kb_hermes_deny_rules() {
  cat <<'RULES'
*shred *
*userdel root*
*usermod -L root*
*passwd root*
*iptables -F*
*iptables -X*
*ip6tables -F*
*ip6tables -X*
*ufw --force reset*
*systemctl stop ssh*
*systemctl disable ssh*
*systemctl stop sshd*
*systemctl disable sshd*
*systemctl mask *
*chmod 000 /etc*
*chmod 777 /etc*
*history -c*
*rm -rf /var/log*
RULES
}

# kb_hermes_approvals
# Add the kit's deny rules to approvals.deny, keeping anything already there.
# `hermes config set` REPLACES a list, so this is read, merge, write, the same
# discipline kb_hermes_skills_dir needs for the same reason.
#
# It never writes approvals.mode. The shipped default is `smart`, and an installer
# that turns the leash off to make its own life easier has sold the reader something
# the book spends a chapter arguing against.
kb_hermes_approvals() {
  local bin cur line json="" added=0 rule
  kb_hermes_here || {
    ok "safety: Hermes is not on this machine yet, so there are no rules to give it. Run this again once it is."
    return 0
  }
  bin="$(kb_hermes_bin)"

  # Read through kb_hermes_list, which unquotes. Every rule below starts with `*`, so
  # Hermes hands them all back YAML-quoted, and a naive read adds all eighteen again on
  # every run. See kb_yaml_unquote.
  cur="$(kb_hermes_list approvals.deny)"

  while IFS= read -r line; do
    case "$line" in ""|"[]") continue ;; esac
    json="$json$(kb_json_str "$line"),"
  done <<EOF
$cur
EOF

  while IFS= read -r rule; do
    [ -n "$rule" ] || continue
    printf '%s\n' "$cur" | grep -qxF "$rule" && continue
    json="$json$(kb_json_str "$rule"),"
    added=$((added+1))
  done <<EOF
$(kb_hermes_deny_rules)
EOF

  if [ "$added" -eq 0 ]; then
    ok "safety: the rules that keep an assistant from locking you out are already in place"
  else
    json="[$(printf '%s' "$json" | sed 's/,$//')]"
    if kb_hermes_run config set approvals.deny "$json" >/dev/null 2>&1; then
      # READ IT BACK. Hermes 0.20.0 stores a JSON list as one plain string, its
      # readers ignore a string, and the string echoes back through config get,
      # so before kb_hermes_list learnt to filter, every run nested the list one
      # level deeper. A leash that cannot be read back as entries is a leash
      # that is NOT on, and the reader hears that instead of a success line.
      if kb_hermes_list_has approvals.deny '*ufw --force reset*'; then
        ok "safety: added $added rule(s) Hermes does not refuse on its own, and kept the ones you had"
      else
        warn "safety: this Hermes stored the rules as text it does not enforce. The leash
     is NOT on. Update Hermes, run this again, and it will check again."
        return 1
      fi
    else
      warn "safety: could not add the deny rules. Your assistant can still be talked into
     switching off your own SSH. Run this by hand:
     hermes config set approvals.deny '$json'"
      return 1
    fi
  fi

  kb_hermes_approvals_selfcheck
}

# kb_hermes_one_memory
# One memory, the mission control's. Hermes keeps a small memory of its own beside it
# (memories/MEMORY.md and USER.md, written by the assistant as you chat) and ships with it
# switched ON. That second store is invisible to every check in the mission control, it goes
# stale, and then the two disagree: on the maintainer's own server it still described the system by a
# name that had been retired weeks earlier, and no file in the mission control could show it.
#
# So the installer switches it off and says so, with the one line that turns it back on. It
# never empties anything: `hermes memory reset` is the reader's to run once they have read what
# is in there. What the assistant should remember goes into the mission control's own folders,
# where every AI on every machine reads the same thing.
kb_hermes_one_memory() {
  local bin key cur failed=0
  kb_hermes_here || {
    ok "memory: Hermes is not on this machine yet, so it has no second memory to switch off. Run this again once it is."
    return 0
  }
  bin="$(kb_hermes_bin)"

  for key in memory.memory_enabled memory.user_profile_enabled; do
    cur="$(kb_hermes_run config get "$key" 2>/dev/null | tail -n 1 | tr -d "[:space:]")"
    case "$cur" in
      false|False|FALSE) continue ;;
    esac
    kb_hermes_run config set "$key" false >/dev/null 2>&1
    cur="$(kb_hermes_run config get "$key" 2>/dev/null | tail -n 1 | tr -d "[:space:]")"
    case "$cur" in
      false|False|FALSE) ;;
      *) failed=1
         warn "memory: could not switch off Hermes' own memory ($key). Your assistant will keep a
     second set of notes about you that nothing in your mission control can see. Run this by hand:
     hermes config set $key false" ;;
    esac
  done

  [ "$failed" = "0" ] || return 1
  ok "memory: Hermes' own note-keeping is off, so what your assistant remembers lives in your
     mission control, where every machine reads it. Want it back? hermes config set memory.memory_enabled true"
}

# kb_hermes_approvals_selfcheck
# Prove the rules bite, and prove they did not break ordinary work. `approvals test`
# never executes the command and never persists anything, and its exit codes are
# 0 allow, 2 ask, 3 deny, so this is a deterministic check with no model in it.
#
# Both directions, because either one alone is a half-truth: a list that denies
# everything would pass a deny-only check and make the mission control unusable.
kb_hermes_approvals_selfcheck() {
  local bin rc bad=0
  kb_hermes_here || return 0
  bin="$(kb_hermes_bin)"
  # A command the kit's own work depends on. This must stay silent.
  kb_hermes_run approvals test -- git status >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "safety: the rules went too far. Hermes would now stop to ask before \`git status\`,
     which the mission control uses constantly. Check: hermes config get approvals.deny"
    bad=1
  fi
  # One of the rules just written. This must be refused.
  kb_hermes_run approvals test -- ufw --force reset >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 3 ]; then
    warn "safety: the rules are not biting. Hermes still answered $rc for a command that
     resets your firewall, where 3 means refused. Do not treat this machine as fenced."
    bad=1
  fi
  [ "$bad" -eq 0 ] || return 1
  ok "safety: checked both ways, the dangerous command is refused and ordinary work is not"
  return 0
}

# --- The always-on half: the gateway, the clock, and signing in ---------------
#
# WHO CALLS THESE. Nothing in this file does, yet, and that is deliberate rather
# than an oversight. These are the primitives the book's SERVER installer needs, and
# that installer lives in the companion kit, which still pins v1 of this library. It
# starts calling them when the pin moves. Building them here first is the only order
# that works: a kit that called a v2 function while fetching v1/lib.sh would break on
# the spot.
#
# AND THE ONE FACT THAT SHAPES ALL THREE. Hermes' clock is not magic. The builtin
# ticker runs inside the gateway process, so a scheduled job with no live gateway does
# not fire. Measured, not read: with the service stopped, zero fires across three
# missed slots. What is more, nothing is ever caught up afterwards. A missed slot is
# simply gone. So the always-on promise begins on the server and nowhere else, and
# every one of these functions says so rather than implying otherwise.

# --- Who starts Hermes -------------------------------------------------------------
#
# Hermes belongs to the assistant's account, and that account can change every file of
# it. A root that started it would run whatever the account had left there, and on a
# server that is the whole machine. So root never starts Hermes. When root needs
# something from it, root hops to the account first (kb_hermes_run), asks systemd instead
# of Hermes where systemd knows the answer (kb_gateway_state), and treats any text the
# account hands back as untrusted (kb_gateway_unit_check). The watchdog's floor and
# self-check hop with `sudo -n -u` for the same reason; this is the same rule for the
# installer.

# kb_as_account_fed <user> <seconds> <command...>
# Runs a command as another account, from root, in a way that gives it nothing of root's.
#   setsid        no controlling terminal, so the program cannot push keystrokes into root's
#                 terminal (TIOCSTI) and run them there once it has gone. (Ubuntu 24.04's kernel
#                 has that call switched off anyway; setsid keeps older ones safe too.)
#   env -i        none of root's environment, only a home, a name and a short PATH
#   timeout       a hung program ends, and so does whatever it started
# Standard input is the caller's own pipe (values for the account to write, never on a command
# line); a terminal is refused. The output stays on the caller's standard output and error.
# NEVER point that output at a file root cares about: the account would keep the file open for as
# long as it likes. Read it through a pipe (kb_install_gateway does).
kb_as_account_fed() {
  local who="${1:-}" secs="${2:-}" home
  [ -n "$who" ] && [ -n "$secs" ] || return 1
  shift 2
  [ -t 0 ] && return 1
  home="$(getent passwd "$who" 2>/dev/null | cut -d: -f6)"
  [ -n "$home" ] && [ -d "$home" ] || return 1
  setsid -w timeout --kill-after=10 "$secs" \
    runuser -u "$who" -- env -i HOME="$home" USER="$who" LOGNAME="$who" \
      PATH="$home/.local/bin:/usr/local/bin:/usr/bin:/bin" LANG=C.UTF-8 "$@"
}

# kb_as_account <user> <seconds> <command...>: the same, with nothing to read (standard input is
# /dev/null, so nothing of root's terminal reaches it).
kb_as_account() { kb_as_account_fed "$@" </dev/null; }

# kb_root_controls <path>
# True when nobody but root can change what this path leads to, at any step. It takes the path
# component by component from /, looks at every one as it is (an lstat: owner root, and not
# writable by group or others unless it is a link, whose own mode means nothing), and when a
# component is a link it puts the link's target in front of what is left and goes on, so a link
# in the middle of the chain, or a folder that is a link, is judged like the rest. An absolute
# target starts again at /, a relative one from the folder reached so far, and .. goes up from that
# (already resolved) folder. At most 40 links; an empty target or a missing part refuses.
kb_root_controls() {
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

# kb_hermes_account <hermes>
# Which account Hermes belongs to, decided by the path AS GIVEN (that is what gets started, and
# the account can swap a link it owns for another at any moment): prints the owner of the file
# or link itself when that is not root. When it is root's, prints nothing and succeeds only if
# every step of the way to the real file is root's (kb_root_controls). Otherwise it fails: root
# must not start that file.
kb_hermes_account() {
  local bin="${1:-}" owner
  case "$bin" in /*) ;; *) return 1 ;; esac
  owner="$(stat -c %U "$bin" 2>/dev/null)" || return 1
  if [ "$owner" != "root" ]; then printf '%s' "$owner"; return 0; fi
  kb_root_controls "$bin" || return 1
  return 0
}

# kb_hermes_run <hermes arguments...>
# Runs Hermes. As the account itself it just runs it. As root it hops to the account that
# owns it (see above) and never starts it as root. KB_HERMES_TIMEOUT is a time limit in
# seconds (a hop always has one, 120 if not set).
kb_hermes_run() {
  local bin who secs="${KB_HERMES_TIMEOUT:-}"
  bin="$(command -v "$(kb_hermes_bin)" 2>/dev/null)" || return 127
  if ! kb_is_root; then
    if [ -n "$secs" ] && command -v timeout >/dev/null 2>&1; then timeout "$secs" "$bin" "$@"; else "$bin" "$@"; fi
    return
  fi
  who="$(kb_hermes_account "$bin")" || {
    warn "Hermes at $bin is not safe for root to start (a file or folder of it can be changed by an account other than root), so it was not started."
    return 126
  }
  if [ -z "$who" ]; then "$bin" "$@"; else kb_as_account "$who" "${secs:-120}" "$bin" "$@"; fi
}

# kb_hermes_python <hermes>
# The Python Hermes itself runs on. Hermes 1.0's launcher is a short script that runs another
# short script that runs its own Python (`exec <program> ...`), older ones name a venv Python in
# their first line, so this follows up to four of them. Prints the Python, or fails. It only
# reads files; nothing is started.
kb_hermes_python() {
  local cur="" line tok depth=0 first
  [ -n "${KB_HERMES_PYTHON:-}" ] && { printf '%s' "$KB_HERMES_PYTHON"; return 0; }
  cur="$(readlink -f "${1:-}" 2>/dev/null)"
  while [ "$depth" -lt 4 ] && [ -n "$cur" ] && [ -f "$cur" ]; do
    first="$(head -c 2 "$cur" 2>/dev/null)"
    if [ "$first" != "#!" ]; then
      # Not a script: this is the program itself.
      case "$(basename "$cur")" in python*) printf '%s' "$cur"; return 0 ;; esac
      return 1
    fi
    line="$(head -n 1 "$cur" 2>/dev/null)"
    tok="${line#\#!}"; tok="${tok%% *}"
    case "$tok" in
      */env|*/sh|*/bash|*/dash) ;;
      *) cur="$(readlink -f "$tok" 2>/dev/null)"; depth=$((depth+1)); continue ;;   # a Python named in the first line
    esac
    tok="$(head -n 5 "$cur" 2>/dev/null | sed -n "s/^[[:space:]]*exec[[:space:]]\{1,\}'\{0,1\}\([^' ]*\).*/\1/p" | head -n 1)"
    [ -n "$tok" ] || return 1
    cur="$(readlink -f "$tok" 2>/dev/null)"; depth=$((depth+1))
  done
  return 1
}

# kb_gateway_state
# running / stopped / absent / unavailable.
#
# Root reads systemd itself and never starts Hermes (see "Who starts Hermes"): not found is
# absent, active is running, anything else is stopped. `stopped` covers a clean stop and a
# crash alike, which is what this function always did: Hermes' own status text could not
# tell them apart either, and a CLEAN `hermes gateway stop` leaves the unit in `failed`,
# so anything built on is-active alone would call a deliberate stop an outage. Nothing here
# depends on telling them apart.
# The account itself (not root) may keep asking Hermes, which is the answer the person
# would see typing the same words. unavailable: Hermes is not here, or systemd gave no answer.
#
# ONE TRAP, seen on the Chapter 29 rig: a box that carries BOTH a user unit and a
# system unit. Newer Hermes warns "Both user and system gateway services are
# installed", and its default `gateway status` reports the USER unit, so the account's
# answer reads `stopped` while the system gateway is running fine. Not a reader shape (the
# kit installs one system unit and nothing else), but a machine that was also set up by
# hand can get there. Remove the unit you do not use before trusting that answer.
kb_gateway_state() {
  local out load active
  kb_hermes_here || { printf 'unavailable'; return 0; }
  if kb_is_root; then
    out="$(systemctl show hermes-gateway.service -p LoadState,ActiveState,SubState 2>/dev/null)" || out=""
    load="$(printf '%s\n' "$out" | sed -n 's/^LoadState=//p' | head -n1)"
    active="$(printf '%s\n' "$out" | sed -n 's/^ActiveState=//p' | head -n1)"
    case "$load" in
      "")         printf 'unavailable' ;;
      not-found)  printf 'absent' ;;
      *) case "$active" in
           active) printf 'running' ;;
           *)      printf 'stopped' ;;
         esac ;;
    esac
    return 0
  fi
  out="$("$(command -v "$(kb_hermes_bin)")" gateway status 2>&1)"
  case "$out" in
    *"gateway service is running"*) printf 'running' ;;
    *"not installed"*|*"No gateway"*) printf 'absent'  ;;
    *)                                printf 'stopped' ;;
  esac
  return 0
}

# kb_gateway_unit_check <user> <file>
# Is this text fit to be a service file that root installs for <user>? The text came from the
# account, so root takes none of it on trust. Sets KB_UNIT_WHY to one plain sentence and fails
# on the first thing it does not know. Only what Hermes' own generator writes is allowed:
# a known list of sections and keys, with User and Group exactly the account, programs only
# from the account's own home (or /bin/kill), and nothing that could give the program
# more rights than the account has. When Hermes' generator learns a new key, that key is
# added here on purpose, after a person has looked at it.
kb_gateway_unit_check() {
  local user="${1:-}" file="${2:-}" home group size line n=0 section="" key val seen="" path rest
  KB_UNIT_WHY=""
  [ -n "$user" ] && [ -f "$file" ] || { KB_UNIT_WHY="there is no service text to check"; return 1; }
  home="$(getent passwd "$user" 2>/dev/null | cut -d: -f6)"
  group="$(id -gn "$user" 2>/dev/null)"
  [ -n "$home" ] && [ -n "$group" ] || { KB_UNIT_WHY="the account $user is not known here"; return 1; }
  size="$(wc -c < "$file" | tr -d ' ')"
  [ "$size" -gt 0 ] && [ "$size" -le 16384 ] || { KB_UNIT_WHY="the service text is empty or longer than 16 KB"; return 1; }
  # Only printable ASCII and line ends: no control character, no tab, no carriage return, no NUL.
  if [ "$(LC_ALL=C tr -d '\n\040-\176' < "$file" | wc -c | tr -d ' ')" != "0" ]; then
    KB_UNIT_WHY="the service text holds a control or non-ASCII character"; return 1
  fi
  local re_prog='^"([^"\\%$]+)"( .*)?$' re_prog2='^(/[^ "\\%$]+)( .*)?$' re_env='^"[A-Za-z_][A-Za-z0-9_]*=([^"\\]|\\.)*"$' re_arg='^ ("[^"\\%$;]*"|[A-Za-z0-9_./=:,-]+|\$MAINPID)( .*)?$' args
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n+1))
    case "$line" in
      *'\') KB_UNIT_WHY="line $n ends in a backslash, and a continued line is not allowed"; return 1 ;;
      ""|"#"*) continue ;;
      " "*|*" ") KB_UNIT_WHY="line $n starts or ends with a space"; return 1 ;;
      "[Unit]"|"[Service]"|"[Install]")
        section="${line#[}"; section="${section%]}"
        case " $seen " in *" S:$section "*) KB_UNIT_WHY="the section [$section] appears twice"; return 1 ;; esac
        seen="$seen S:$section"; continue ;;
      "["*) KB_UNIT_WHY="line $n opens a section that is not allowed: $line"; return 1 ;;
    esac
    [[ "$line" =~ ^([A-Za-z]+)=(.*)$ ]] || { KB_UNIT_WHY="line $n is not a setting this installer knows"; return 1; }
    key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
    case "$section:$key" in
      Unit:Description)
        ;;
      Unit:After|Unit:Wants)
        [[ "$val" =~ ^[A-Za-z0-9_.@:-]+\.(service|target)$ ]] || { KB_UNIT_WHY="line $n names something other than a service or target: $line"; return 1; } ;;
      Unit:StartLimitIntervalSec|Service:RestartSec|Service:TimeoutStopSec|Service:WatchdogSec)
        [[ "$val" =~ ^[0-9]+s?$ ]] || { KB_UNIT_WHY="line $n is not a number of seconds: $line"; return 1; } ;;
      Service:Type)
        case "$val" in simple|notify|exec) ;; *) KB_UNIT_WHY="line $n: the service type $val is not allowed"; return 1 ;; esac ;;
      Service:NotifyAccess)
        [ "$val" = "main" ] || { KB_UNIT_WHY="line $n: NotifyAccess may only be main"; return 1; } ;;
      Service:User)
        [ "$val" = "$user" ] || { KB_UNIT_WHY="line $n: User is $val, and it must be exactly $user"; return 1; } ;;
      Service:Group)
        [ "$val" = "$group" ] || { KB_UNIT_WHY="line $n: Group is $val, and it must be exactly $group"; return 1; } ;;
      Service:WorkingDirectory)
        case "$val" in "$home"/*|"$home") ;; *) KB_UNIT_WHY="line $n: the working folder is not inside $home"; return 1 ;; esac
        case "$val" in *..*|*%*|*'$'*) KB_UNIT_WHY="line $n: the working folder is not a plain path"; return 1 ;; esac ;;
      Service:Environment)
        [[ "$val" =~ $re_env ]] || { KB_UNIT_WHY="line $n: an Environment line is not one quoted NAME=value"; return 1; } ;;
      Service:Restart)
        case "$val" in always|on-failure) ;; *) KB_UNIT_WHY="line $n: Restart=$val is not allowed"; return 1 ;; esac ;;
      Service:RestartForceExitStatus|Service:SuccessExitStatus|Service:RestartPreventExitStatus)
        [[ "$val" =~ ^[0-9]+( [0-9]+)*$ ]] || { KB_UNIT_WHY="line $n is not a list of exit codes: $line"; return 1; } ;;
      Service:KillMode)
        case "$val" in mixed|control-group|process) ;; *) KB_UNIT_WHY="line $n: KillMode=$val is not allowed"; return 1 ;; esac ;;
      Service:KillSignal)
        [ "$val" = "SIGTERM" ] || { KB_UNIT_WHY="line $n: KillSignal may only be SIGTERM"; return 1; } ;;
      Service:StandardOutput|Service:StandardError)
        [ "$val" = "journal" ] || { KB_UNIT_WHY="line $n: $key may only be journal, never a file or a socket"; return 1; } ;;
      Service:ExecStart|Service:ExecStop|Service:ExecStopPost|Service:ExecReload)
        # One optional "-" (a failure is ignored). Never + ! !! @ : in front, which would run with
        # more rights or under another name.
        rest="${val#-}"
        if [[ "$rest" =~ $re_prog ]]; then path="${BASH_REMATCH[1]}"
        elif [[ "$rest" =~ $re_prog2 ]]; then path="${BASH_REMATCH[1]}"
        else KB_UNIT_WHY="line $n: the program on $key must be a full path, with at most one - in front"; return 1; fi
        # No second command behind a ; and nothing in the arguments systemd would treat as more than a
        # word: a quoted word, a plain word, or $MAINPID.
        case "$val" in *';'*) KB_UNIT_WHY="line $n has a ; in it, and a second command is not allowed"; return 1 ;; esac
        args="${rest#\"$path\"}"; [ "$args" = "$rest" ] && args="${rest#"$path"}"
        while [ -n "$args" ]; do
          [[ "$args" =~ $re_arg ]] || { KB_UNIT_WHY="line $n has an argument that is not a plain word: $line"; return 1; }
          args="${BASH_REMATCH[2]}"
        done
        case "$path" in
          /bin/kill) ;;
          "$home"/*)
            case "$path" in */../*|*/..) KB_UNIT_WHY="line $n: the program path has a .. in it"; return 1 ;; esac ;;
          *) KB_UNIT_WHY="line $n: $key runs $path, which is neither inside $home nor /bin/kill"; return 1 ;;
        esac ;;
      Install:WantedBy)
        [ "$val" = "multi-user.target" ] || { KB_UNIT_WHY="line $n: WantedBy may only be multi-user.target"; return 1; } ;;
      *)
        KB_UNIT_WHY="line $n uses $key in [${section:-no section}], which this installer does not allow"; return 1 ;;
    esac
    # Each setting once, except the three that Hermes repeats on purpose.
    case "$key" in
      After|Wants|Environment) ;;
      *) case " $seen " in *" <$section.$key> "*) KB_UNIT_WHY="$key appears twice"; return 1 ;; esac
         seen="$seen <$section.$key>" ;;
    esac
  done < "$file"
  for key in Service.User Service.Group Service.ExecStart; do
    case " $seen " in *" <$key> "*) ;; *) KB_UNIT_WHY="${key#Service.} is missing"; return 1 ;; esac
  done
  return 0
}

# The service text Hermes' generator gives for the pinned Hermes, for a Hermes that has no
# generator to ask. Written by this installer, so root never has to start anything to get it.
# <user> <home> <launcher>
kb_gateway_unit_fallback() {
  local user="$1" home="$2" bin="$3" group uid
  group="$(id -gn "$user" 2>/dev/null)"; uid="$(id -u "$user" 2>/dev/null)"
  cat <<UNIT
[Unit]
Description=Hermes Agent Gateway - Messaging Platform Integration
After=network-online.target
Wants=network-online.target
After=user@$uid.service
Wants=user@$uid.service
StartLimitIntervalSec=0

[Service]
Type=simple
User=$user
Group=$group
ExecStart="$bin" "gateway" "run"
WorkingDirectory=$home/.hermes
Environment="HOME=$home"
Environment="USER=$user"
Environment="LOGNAME=$user"
Environment="PATH=$home/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
Environment="HERMES_HOME=$home/.hermes"
Environment="HERMES_SUPERVISED_CHILD=1"
Restart=always
RestartSec=5
RestartForceExitStatus=75
SuccessExitStatus=75
RestartPreventExitStatus=78
KillMode=mixed
KillSignal=SIGTERM
ExecReload=/bin/kill -USR1 \$MAINPID
TimeoutStopSec=180
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT
}

# What the account runs to hand back Hermes' own service text. It prints the text on standard
# output and everything else Hermes says on standard error. Exit 3: this Hermes has no
# generator. Publishing the launcher the text points at is part of what Hermes' own install
# command does, and it is the account's own file, so the account does it here.
KB_UNIT_PY='
import contextlib, os, sys
user, src = sys.argv[1], sys.argv[2]
# What Hermes own launcher does before it runs anything: no inherited Python settings, its
# checkout first on the path, its dependencies switched on by hermes_bootstrap.
os.environ.pop("PYTHONHOME", None)
os.environ.pop("PYTHONPATH", None)
sys.path.insert(0, src)
setattr(sys, "_hermes_pin_default_home", True)
try:
    with contextlib.redirect_stdout(sys.stderr):
        import hermes_bootstrap
        if not os.environ.get("HERMES_HOME"):
            from hermes_constants import get_default_hermes_root
            os.environ["HERMES_HOME"] = str(get_default_hermes_root())
        from hermes_cli import gateway as g
        gen = getattr(g, "generate_systemd_unit", None)
except ImportError:
    sys.exit(3)
if gen is None:
    sys.exit(3)
with contextlib.redirect_stdout(sys.stderr):
    text = gen(system=True, run_as_user=user)
    owner = getattr(g, "gateway_service_owner", None)
    if owner is not None and owner.refuse_service_write(text, "systemd unit", system=True, run_as_user=user):
        sys.exit(4)
    prep = getattr(g, "_prepare_service_launcher", None)
    if prep is not None:
        prep(system=True, run_as_user=user)
sys.stdout.write(text)
'

# kb_install_gateway <user>
# Installs the gateway as a system service that runs as <user>, without root ever starting
# Hermes. The account produces the text of the service file with Hermes' own generator; root
# checks that text line by line (kb_gateway_unit_check) and only then writes the file, root's
# own, mode 0644, through a temporary file in the same folder. Anything the check does not
# know is refused, and nothing on the machine changes. Hermes' own `gateway install` is not
# used because it would have to run as root to write /etc/systemd/system.
#
# Measured in Run 2: the generated unit carries HERMES_HOME, PATH and HERMES_SUPERVISED_CHILD,
# which the kit's earlier hand-written one omitted, it wants multi-user.target so there is no
# lingering requirement, and it came back fourteen seconds after a reboot with nobody
# touching it.
#
# Run twice, it changes nothing: the same text is not written again and a running service is
# not restarted.
#
# AND THE RESULT IS VERIFIED BY ASKING SYSTEMD WHETHER IT RUNS, not by the exit status of a
# command. Those are different questions and only the second one matters to the reader.
kb_install_gateway() {
  local user="${1:-}" state dir final tmp errf bin py src home rc changed=1 i waited why secs slack lim
  [ -n "$user" ] || { warn "kb_install_gateway needs the account the service runs as"; return 1; }
  kb_hermes_here || {
    ok "clock: Hermes is not on this machine yet, so there is no gateway to install."
    return 0
  }
  kb_is_root || {
    warn "clock: the gateway service has to be installed as root, and this is running as $(whoami).
     Nothing was changed."
    return 1
  }
  home="$(getent passwd "$user" 2>/dev/null | cut -d: -f6)"
  [ -n "$home" ] && [ -d "$home" ] || { warn "clock: the account $user has no home folder here. Nothing was changed."; return 1; }
  bin="$(command -v "$(kb_hermes_bin)")"
  dir="${KB_SYSTEMD_DIR:-/etc/systemd/system}"
  final="$dir/hermes-gateway.service"
  tmp="$(mktemp "$dir/.hermes-gateway.service.XXXXXX")" || { warn "clock: could not make a temporary file in $dir. Nothing was changed."; return 1; }
  errf="$(mktemp)" || { rm -f "$tmp"; return 1; }

  # 1. The account writes the text, and root READS it through a pipe. Never hand the account a file
  # root opened: a child of it that detaches would keep that file open past the time limit and could
  # rewrite it after the check. The readers (dd, one byte at a time, because a killed head loses what it had not yet flushed) are limited in size and time, so a child that holds the
  # pipe open cannot make root wait for ever, and what is written to a closed pipe goes nowhere.
  py="$(kb_hermes_python "$bin")" || py=""
  rc=3
  if [ -n "$py" ]; then
    # Hermes' own checkout, where its installer puts it.
    src="${KB_HERMES_SOURCE:-$home/.hermes/hermes-agent}"
    secs="${KB_UNIT_SECS:-120}"; slack="${KB_UNIT_SLACK:-15}"; lim="$((secs + slack))"
    # Three pipes and no file for the account: its output goes to a reader that fills $tmp, its error
    # output to a reader that keeps the LAST 2000 bytes in $errf, and its exit code travels on a third
    # descriptor. The account's command gets neither helper descriptor, both readers have ended (or
    # been killed after $lim seconds) before the next line, and nothing is waited for with a bare wait.
    rc="$( { { { kb_as_account "$user" "$secs" "$py" -I -c "$KB_UNIT_PY" "$user" "$src" 2>&3 3>&- 4>&-
                 echo "$?" >&4; } \
               | timeout "$lim" dd bs=1 count=16385 status=none of="$tmp" 3>&- 4>&-; } 3>&1 >/dev/null \
             | timeout "$lim" tail -c 2000 > "$errf" 4>&-; } 4>&1 )"
    case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
  fi
  case "$rc" in
    0) ;;
    3) # No generator in this Hermes: the same content, written here.
       kb_gateway_unit_fallback "$user" "$home" "$bin" > "$tmp" ;;
    *) why="$(tail -n 1 "$errf" 2>/dev/null | LC_ALL=C tr -cd '\040-\176' | cut -c1-200)"
       rm -f "$tmp" "$errf"
       warn "clock: Hermes could not produce its service file for $user (exit $rc${why:+, it said: $why}). Nothing was changed."
       return 1 ;;
  esac

  # 2. Root checks it.
  if ! kb_gateway_unit_check "$user" "$tmp"; then
    rm -f "$tmp" "$errf"
    warn "clock: REFUSED the gateway's service file: $KB_UNIT_WHY. Nothing was changed."
    return 1
  fi

  # 3. Root writes it, only when it is new.
  if [ -f "$final" ] && [ ! -L "$final" ] && cmp -s "$tmp" "$final"; then
    rm -f "$tmp"; changed=0
  else
    chmod 0644 "$tmp" && mv -f "$tmp" "$final" || { rm -f "$tmp" "$errf"; warn "clock: could not write $final. Nothing was changed."; return 1; }
  fi
  rm -f "$errf"
  command -v loginctl >/dev/null 2>&1 && loginctl enable-linger "$user" >/dev/null 2>&1   # Hermes does this too: its workers use the account's own systemd
  if [ "$changed" -eq 1 ]; then systemctl daemon-reload >/dev/null 2>&1; fi
  systemctl enable hermes-gateway.service >/dev/null 2>&1
  state="$(kb_gateway_state)"
  if [ "$changed" -eq 1 ]; then
    systemctl restart hermes-gateway.service >/dev/null 2>&1
  elif [ "$state" != "running" ]; then
    systemctl start hermes-gateway.service >/dev/null 2>&1
  fi

  # The service takes a moment to come up.
  waited="${KB_GATEWAY_WAIT:-15}"
  for i in $(seq 0 "$waited"); do
    state="$(kb_gateway_state)"
    [ "$state" = "running" ] && break
    [ "$i" -lt "$waited" ] && sleep 1
  done
  if [ "$state" = "running" ]; then
    ok "clock: the gateway is installed as a system service, running now, and it comes back after a reboot"
    return 0
  fi
  warn "clock: the gateway did not come up ($state). Until it does, nothing you schedule
     will fire, and a missed slot is never caught up. Look at it with:
     systemctl status hermes-gateway"
  return 1
}

# kb_cron_has_job <name>
# yes / no. `hermes cron list` has no machine-readable mode, so this reads the human
# one, which prints "Name:      <name>" per job. Without it a second install run makes
# a second copy of every job, which is the shape of bug a reader only finds weeks
# later when their morning brief arrives twice.
kb_cron_has_job() {
  local name="${1:-}"
  [ -n "$name" ] || { printf 'no'; return 0; }
  kb_hermes_here || { printf 'no'; return 0; }
  if kb_hermes_run cron list --all 2>/dev/null \
     | grep -qE "^[[:space:]]*Name:[[:space:]]+$(printf '%s' "$name" | sed 's/[][\.*^$/]/\\&/g')[[:space:]]*$"; then
    printf 'yes'
  else
    printf 'no'
  fi
  return 0
}

# kb_cron_job <mission control> <name> <schedule> <prompt> [deliver]
#
# --workdir "$GODSPEED" ON EVERY JOB, ALWAYS. This is the sixth mechanism in the
# mc-delivery family and the only one that injects AGENTS.md into a job. Its own help
# text says so outright: "Omit to preserve old behaviour (no project context files)."
# A job without it runs with no house rules at all, in whatever folder terminal.cwd
# happens to name, and no chapter has ever mentioned that.
#
# IT DOES NOT RUN THE JOB TO PROVE THE SCHEDULE WORKS, and that restraint is the
# point. `hermes cron run` fires a job by hand with source=direct and works perfectly
# with no gateway at all, so an installer that ran it and then said "your schedule is
# working" would be reporting on something it never tested. What it checks instead is
# the thing that actually decides: whether the gateway is up.
kb_cron_job() {
  local godspeed="${1:-}" name="${2:-}" schedule="${3:-}" prompt="${4:-}" deliver="${5:-}" abs state args fix
  [ -n "$godspeed" ] && [ -n "$name" ] && [ -n "$schedule" ] && [ -n "$prompt" ] \
    || { warn "kb_cron_job needs a mission control, a name, a schedule and a prompt"; return 1; }
  [ -d "$godspeed" ] || { warn "kb_cron_job: no folder at $godspeed"; return 1; }
  abs="$(cd "$godspeed" && pwd -P)"

  kb_hermes_here || {
    ok "clock: Hermes is not on this machine yet, so there is nothing to schedule. Run this again once it is."
    return 0
  }

  if [ "$(kb_cron_has_job "$name")" = "yes" ]; then
    ok "clock: the job \"$name\" is already there, so nothing was added"
  else
    set -- "$schedule" "$prompt" --name "$name" --workdir "$abs"
    [ -n "$deliver" ] && set -- "$@" --deliver "$deliver"
    if kb_hermes_run cron create "$@" >/dev/null 2>&1 \
       && [ "$(kb_cron_has_job "$name")" = "yes" ]; then
      ok "clock: scheduled \"$name\" ($schedule), running in $abs so it reads your AGENTS.md"
    else
      warn "clock: could not schedule \"$name\". Nothing else was changed."
      return 1
    fi
  fi

  # THE HONEST PART. A job on a machine with no live gateway is a job that never runs,
  # and the reader has no way to know that from anything else on screen.
  state="$(kb_gateway_state)"
  if [ "$state" != "running" ]; then
    # A stopped gateway is STARTED; only a missing one is installed. The Chapter 29
    # run had just installed it, found it stopped, and told the reader to install it.
    case "$state" in
      stopped) fix="start the gateway, and check it with: hermes gateway status" ;;
      *)       fix="install the gateway" ;;
    esac
    warn "clock: this job will NOT fire, because the gateway is $state and the clock lives
     inside it. A missed slot is never caught up either. On a server: $fix.
     On a laptop: expect to run things yourself until it is on a machine that
     stays awake."
    return 1
  fi

  # A boundary worth saying out loud rather than quietly widening. Shipped defaults are
  # cron_mode: deny, single_query_mode: deny, unattended_mode: deny. An unattended job
  # that needs a dangerous command is REFUSED, not queued for you to approve later.
  log "clock: unattended jobs are refused a dangerous command rather than queued for approval.
   That is the shipped default and this installer leaves it alone."
  return 0
}

# kb_hermes_signin [provider]
# The sign-in, headless.
#
# `hermes login` is DEPRECATED and must never be taught. `hermes auth add <provider>
# --type oauth --no-browser` is the one that works, and on a server it needs `script`
# in front of it: without a tty on stdout Hermes buffers, so the reader sits looking
# at nothing while the code they are waiting for is already expiring.
#
# The window is FIFTEEN MINUTES, measured. An expired attempt is safe to simply repeat,
# and saying so is not padding: a reader who walks off to fetch their phone comes back
# to a traceback and reasonably assumes they broke something.
kb_hermes_signin() {
  local provider="${1:-openai-codex}" cmd cmd_show who rc
  kb_hermes_here || {
    warn "sign-in: Hermes is not on this machine yet, so there is nothing to sign in to."
    return 1
  }
  # It would run on root's own terminal, so as root it is not started at all unless Hermes is
  # root's own (see "Who starts Hermes").
  if kb_is_root; then
    who="$(kb_hermes_account "$(command -v "$(kb_hermes_bin)")")"; rc=$?
    if [ "$rc" -ne 0 ] || [ -n "$who" ]; then
      warn "sign-in: this has to be done as the assistant's own account, not as root. Log in as that account and run it again."
      return 1
    fi
  fi
  if kb_hermes_has_provider "$provider"; then
    ok "sign-in: $provider is already connected on this machine"
    return 0
  fi

  cat <<EOF

   You are about to connect $provider. A code and a web address will appear.
   Open the address on ANY device, type the code, and come back here.

   The code lasts fifteen minutes. If yours runs out, nothing is broken and
   nothing is half-done: run this again and you get a fresh one.

EOF

  # Two spellings of one command: one to RUN, argument by argument, and one to SHOW
  # and to hand to `script`, which takes a string. A hermes living under a path with a
  # space in it breaks the second one unless it is quoted, and Windows readers who
  # later run this under WSL are exactly the people with such a path.
  cmd_show="$(kb_hermes_bin) auth add $provider --type oauth --no-browser"
  cmd="'$(kb_hermes_bin)' auth add '$provider' --type oauth --no-browser"
  if [ -t 1 ]; then
    kb_run_interactive "$(kb_hermes_bin)" auth add "$provider" --type oauth --no-browser
  elif command -v script >/dev/null 2>&1; then
    # A pseudo-terminal, so Hermes prints the code as it produces it rather than
    # holding it in a buffer until the window has already closed.
    script -qefc "$cmd" /dev/null
  else
    warn "sign-in: there is no terminal here and no \`script\` to make one, so the code
     would never reach you. Run this by hand instead:
     $cmd_show"
    return 1
  fi

  if kb_hermes_has_provider "$provider"; then
    ok "sign-in: $provider is connected"
    return 0
  fi
  warn "sign-in: $provider is still not connected. If the code ran out, run this again:
     $cmd_show"
  return 1
}

# kb_hermes_has_provider <provider>
# Is THIS provider connected? kb_hermes_has_credential answers "any at all", which is
# the right question before spending a request and the wrong one before a sign-in.
kb_hermes_has_provider() {
  local provider="${1:-}"
  [ -n "$provider" ] || return 1
  kb_hermes_here || return 1
  kb_hermes_run auth list 2>/dev/null \
    | grep -qE "^$(printf '%s' "$provider" | sed 's/[][\.*^$/]/\\&/g') \([0-9]+ credential"
}

# --- Joining a machine to a mission control that already exists ---------------------------
#
# Every installer here answers "make me a mission control from nothing". None of them
# answered "I already have a mission control, this is a second machine", so that job was
# written separately in the maintainer's own repo and had to be written AGAIN for
# readers. That is the drift this repo exists to stop, so it lives here now and
# both callers use it.
#
# What it fixes, concretely: an AI assistant keeps its memory of you in a folder
# belonging to the TOOL, not to your mission control. So the memory never leaves that one
# machine and no other assistant can read it. Linking that folder into the mission control
# makes one memory that every machine and every assistant shares, carried by the
# same git sync that already carries everything else.

# kb_ai_memory_path <mc-dir>
# Where Claude Code keeps the memory for that mission control folder. Derived, never typed:
# it mangles the absolute path the same way Claude Code does, so this keeps
# working when the mission control sits somewhere else on the next machine.
kb_ai_memory_path() {
  local godspeed="$1" mangled
  mangled="$(printf '%s' "$godspeed" | sed 's/[^a-zA-Z0-9]/-/g' | tr 'A-Z' 'a-z')"
  printf '%s' "$HOME/.claude/projects/$mangled/memory"
}

# --- One room, one name ------------------------------------------------------
#
# context/ and profile/ are the same room, and so are memory/ and observations/. The
# names changed on 2026-08-16 to say WHEN each is read rather than who typed it.
#
# WHAT WENT WRONG WITHOUT THIS, measured on a real existing mission control during Run 2: the
# top-up found no profile/, so it copied the starter one in beside a context/ that
# already held the same four filenames. The next run then warned "you have both, delete
# the empty one" when neither was empty. The installer made the duplicate and then
# complained about it, and its complaint was not true either.
KB_ROOM_ALIASES="context:profile memory:observations"

# kb_room_twin <mission control> <name>
# If this mission control already keeps that room under its OTHER name, print that other name.
# Answers in both directions, so it is safe to ask about either spelling.
kb_room_twin() {
  local godspeed="${1:-}" name="${2:-}" pair a b
  [ -n "$godspeed" ] && [ -n "$name" ] || return 0
  for pair in $KB_ROOM_ALIASES; do
    a="${pair%%:*}"; b="${pair##*:}"
    if [ "$name" = "$b" ] && [ -d "$godspeed/$a" ]; then printf '%s' "$a"; return 0; fi
    if [ "$name" = "$a" ] && [ -d "$godspeed/$b" ]; then printf '%s' "$b"; return 0; fi
  done
  return 0
}

# kb_migrate_folder_names <mc-dir>
#
# Rename an older mission control's folders to the names that say when each one is read.
#
# WHY (2026-08-16): the first shape of this system had `context/` for what you write and
# `memory/` for what your assistant writes. That describes WHO TYPED IT, which nobody asks
# while working. The question that decides everything is WHEN DOES THE ASSISTANT READ THIS,
# and the names now answer it: profile/ and rules/ every session, observations/ when the
# subject comes up, prompts/ only when you ask by name.
#
# Safe to run again, and safe on a mission control that never had the old names. It renames ONLY when the
# new name is absent, so a reader who already has both keeps both and is told, rather than
# having two folders silently merged. Nothing is ever deleted.
kb_migrate_folder_names() {
  local godspeed="$1" old new
  [ -n "$godspeed" ] && [ -d "$godspeed" ] || return 0
  for pair in "context:profile" "memory:observations"; do
    old="$godspeed/${pair%%:*}"; new="$godspeed/${pair##*:}"
    [ -d "$old" ] || continue
    if [ -d "$new" ]; then
      # COUNT, do not guess. The old wording said "delete the empty one" and was
      # printed at a reader whose folders both had four files in them.
      n_old="$(ls -A "$old" 2>/dev/null | grep -c .)"
      n_new="$(ls -A "$new" 2>/dev/null | grep -c .)"
      warn "folders: you have both ${pair%%:*}/ ($n_old inside) and ${pair##*:}/ ($n_new inside).
     They are one room under two names, and your assistant reads ${pair##*:}/. Nothing was
     moved and nothing was lost. Move what you want to keep into ${pair##*:}/, then delete
     ${pair%%:*}/."
      continue
    fi
    # git mv when the folder is tracked, so the rename stays one move in the history
    # instead of a delete and an add that loses the thread.
    if [ -d "$godspeed/.git" ] && git -C "$godspeed" ls-files --error-unmatch "${pair%%:*}" >/dev/null 2>&1; then
      git -C "$godspeed" mv "${pair%%:*}" "${pair##*:}" 2>/dev/null || mv "$old" "$new"
    else
      mv "$old" "$new"
    fi
    ok "folders: ${pair%%:*}/ is now ${pair##*:}/, which says when your assistant reads it"
  done
  # rules/ has never had another name, so it is always safe to make. The other two
  # are made ONLY when this mission control is not already keeping them under their old name.
  # Creating them regardless is precisely how the duplicate room got built.
  mkdir -p "$godspeed/rules"
  for pair in $KB_ROOM_ALIASES; do
    [ -d "$godspeed/${pair%%:*}" ] || mkdir -p "$godspeed/${pair##*:}"
  done
  # Their MEMORY.md came across from the old folder and still describes the old design. It is
  # THEIR file and may have their own lines in it, so it is never overwritten; they are told
  # instead. Silently replacing it is how somebody loses a note they wrote months ago.
  if [ -f "$godspeed/observations/MEMORY.md" ] && ! grep -qi 'AGENTS.md' "$godspeed/observations/MEMORY.md" 2>/dev/null; then
    say "your observations/MEMORY.md still describes the older layout. It is your file so it was
   left exactly as it is. When you want the current one, the kit ships it at
   starter-godspeed/observations/MEMORY.md; your rules now live in rules/ and reach your
   assistant through AGENTS.md."
  fi
}

# kb_seed_memory_index <mc-dir>
# A folder with nothing in it is a mystery. One page explaining itself is the difference
# between a feature and a stray directory. Claude Code loads a file called MEMORY.md from
# whatever folder its memory link points at, so that page lives in observations/ and says
# where everything goes. It is a doorplate, not a list: it does not grow.
kb_seed_memory_index() {
  local godspeed="$1" idx
  kb_migrate_folder_names "$godspeed"
  idx="$godspeed/observations/MEMORY.md"
  [ -f "$idx" ] && return 0
  cat > "$idx" <<'IDX'
# What I remember, and where it goes

Your assistant loads this page every session, so it is short on purpose.

**The rules are not here.** They live in `rules/`, one file per rule with the
whole story, and the short version of every one of them is compiled into
`AGENTS.md`, which your assistant reads before anything else.

**What it works out about you goes here**, one file per fact, and it opens one
only when the subject comes up. That is why this page stays small while the
folder behind it can grow as large as it likes.

**The four folders, and the only thing that separates them is WHEN they are read:**

    profile/       what it knows because you told it ...... every session
    rules/         how it should behave .................... compiled into AGENTS.md
    observations/  what it worked out on its own ........... when the subject comes up
    prompts/       what you typed to an AI ................. never, unless you ask

All of it lives in your mission control folder rather than inside one AI tool, so every
assistant on every one of your machines reads the same thing.

Write a new one here as `some-fact.md`, with a `name` and a one-line
`description` at the top so a session can tell whether to open it.
IDX
  ok "memory: created the page at $godspeed/observations/MEMORY.md"
}

# kb_link_ai_memory <mc-dir>
# Point the assistant's private memory folder at the mission control's observations/ folder, which is
# where what an assistant works out on its own belongs (renamed from memory/ on 2026-08-16).
# Safe to run again: it never deletes a memory, and it repairs a link that points
# somewhere else (an older mission control path) instead of reporting it as fine.
kb_link_ai_memory() {
  local godspeed="$1" mem link stash f
  [ -n "$godspeed" ] || { warn "kb_link_ai_memory needs the mission control folder"; return 1; }
  # The index belongs to the mission control, not to any one tool, so it is seeded even when
  # the link below is skipped.
  kb_seed_memory_index "$godspeed"
  # Only for a machine that actually has Claude Code, and whose owner has not
  # switched it off. Before this guard, a machine that had never seen Claude
  # Code got a fabricated ~/.claude profile folder out of nowhere. The two
  # functions it leans on live a little further down this file.
  if ! kb_ai_tool_detected claude; then
    ok "memory: Claude Code is not on this machine, so there is no memory folder to share yet. Run this again once it is installed."
    return 0
  fi
  case ",$(kb_enabled_sources)," in
    *,claude,*) ;;
    *) ok "memory: you chose not to sync Claude Code on this machine, so its memory folder was left alone."
       return 0 ;;
  esac
  mem="$godspeed/observations"
  link="$(kb_ai_memory_path "$godspeed")"

  if [ -L "$link" ]; then
    # A link that points at the WRONG mission control is the failure that looks like success:
    # the assistant writes memories into a folder nobody syncs any more.
    local target
    target="$(readlink "$link")"
    if [ "$target" = "$mem" ] || [ "$(cd "$link" 2>/dev/null && pwd -P)" = "$(cd "$mem" 2>/dev/null && pwd -P)" ]; then
      ok "memory: already shared with $mem"
      return 0
    fi
    warn "memory: the link pointed at $target, not at this mission control. Repointing it."
    rm -f "$link"
  elif [ -d "$link" ]; then
    # Real memories from before this ran. Carry them in, then move the folder
    # aside with a timestamp. Never delete: a memory nobody can get back is the
    # one thing this whole design exists to prevent.
    for f in "$link"/*; do
      [ -f "$f" ] || continue
      [ -e "$mem/$(basename "$f")" ] || { cp "$f" "$mem/"; ok "memory: carried over $(basename "$f")"; }
    done
    stash="$link.replaced-$(date +%Y%m%d%H%M%S)"
    mv "$link" "$stash"
    ok "memory: your old folder is kept at $stash (delete it once you are happy)"
  fi

  mkdir -p "$(dirname "$link")"
  ln -sfn "$mem" "$link"
  ok "memory: $link now points at $mem, so every machine shares it"
}

# =============================================================================
# WHICH AI TOOLS LIVE ON THIS MACHINE, AND WHICH OF THEM MAY BE SYNCED
#
# Added 2026-08-11. Before this, the installer wired sync with no detection, no
# disclosure and no choice: it created a Claude Code memory link on machines
# that had never seen Claude Code, and the harvest read Codex's conversation
# logs and pushed them to the mission control's repository without one sentence saying so.
# Both are the same fault: doing something to a person's data without looking
# first or telling them.
#
# Three ideas, kept separate on purpose:
#   DETECTED  the tool is really installed here (its program, or the place it
#             keeps its conversations; a folder with its name is not enough).
#   SYNCABLE  this kit knows how to read what the person typed to it. Today that
#             is Claude Code (memory + prompts), Codex, Hermes and OpenCode
#             (prompts). Only these get a tick box.
#   ENABLED   the person said yes. Recorded per device in ~/.godspeed/device.env as
#             GODSPEED_PROMPT_SOURCES, because "my work laptop's Codex must stay out"
#             is a fact about one machine, not about the mission control.
#
# A tool that is detected but not syncable gets no tick box, only one line saying
# it is here, still works with the mission control, and has conversations this kit cannot copy
# yet. Until 2026-09-21 it got a greyed-out box reading "cannot sync", which a
# person installing the kit read as "this tool does not work with your mission control" and
# could do nothing with. Never silently promised either: "every assistant shares
# one memory" was once written on every completion screen while exactly one
# assistant was wired.
# =============================================================================

# The sources the harvester can actually read. One list, referenced everywhere,
# so adding a source is one edit here plus a reader in the collector.
KB_SUPPORTED_SOURCES="claude codex hermes opencode"
# What a machine that never recorded a choice keeps reading: the sources that
# existed before there was a choice, and never one added since (OpenCode arrived
# 2026-09-21). A new source is read only where its owner ticked it.
KB_LEGACY_DEFAULT_SOURCES="claude codex hermes"

# kb_ai_tool_detected <id>
# Is this AI tool really installed here? Each fingerprint is the program itself or
# the place the tool keeps its own conversations, never merely a folder with the
# tool's name. That was the rule until 2026-09-21, and it listed tools nobody had:
# skill installers create ~/.copilot/skills, ~/.gemini/skills, ~/.cursor/skills
# and ~/.config/opencode/skills for every assistant they know of, and Google
# Antigravity keeps its settings in ~/.gemini, so the Windows installer showed
# "Gemini CLI" on a PC that had never seen it. A folder still counts when it is
# one only the real tool writes (sessions, a database, a login file).
#
# KB_ASSUME_TOOLS is the test override: a comma list of ids to report as
# present, or "-" for a machine with nothing. Detection reads the machine it
# runs on, so without this a test wanting "a PC with no Claude Code" would have
# to hide the real one.
kb_ai_tool_detected() {
  if [ -n "${KB_ASSUME_TOOLS:-}" ]; then
    case ",$KB_ASSUME_TOOLS," in *",$1,"*) return 0 ;; *) return 1 ;; esac
  fi
  case "$1" in
    claude)   command -v claude >/dev/null 2>&1 || [ -d "$HOME/.claude/projects" ] || \
              [ -f "$HOME/.claude.json" ] ;;
    codex)    command -v codex >/dev/null 2>&1 || [ -d "$HOME/.codex/sessions" ] || \
              [ -f "$HOME/.codex/auth.json" ] || [ -f "$HOME/.codex/config.toml" ] ;;
    # config.yaml is the marker every install has. The old marker, a profiles/
    # subfolder, missed any install still on its default profile - which is how
    # Hermes was invisible on the machine of the person writing the book about
    # it. HERMES_HOME wins because that is where a relocated install lives.
    hermes)   [ -f "${HERMES_HOME:-/nonexistent}/config.yaml" ] || \
              [ -f "$HOME/.hermes/config.yaml" ] || \
              [ -f /home/hermes/.hermes/config.yaml ] ;;
    # Its conversation database, in the same place on every system.
    opencode) command -v opencode >/dev/null 2>&1 || \
              [ -f "${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db" ] ;;
    cursor)   command -v cursor >/dev/null 2>&1 || [ -d /Applications/Cursor.app ] || \
              [ -d "$HOME/Applications/Cursor.app" ] || \
              [ -d "$HOME/Library/Application Support/Cursor/User" ] || \
              [ -d "$HOME/.config/Cursor/User" ] || \
              [ -d "${APPDATA:-/nonexistent}/Cursor/User" ] ;;
    copilot)  command -v copilot >/dev/null 2>&1 || [ -d "$HOME/.copilot/session-state" ] || \
              [ -d "$HOME/.copilot/history-session-state" ] ;;
    gemini)   command -v gemini >/dev/null 2>&1 || [ -d "$HOME/.gemini/tmp" ] || \
              [ -f "$HOME/.gemini/settings.json" ] ;;
    openclaw) command -v openclaw >/dev/null 2>&1 || [ -f "$HOME/.openclaw/openclaw.json" ] ;;
    *) return 1 ;;
  esac
}

# kb_ai_tool_info <id>   ->   sync|Human name|
# "sync" is what this kit can copy TODAY: memory+prompts, prompts, or none. A tool
# whose conversations live only on its maker's servers (Claude Desktop, Perplexity
# Comet) is not on this roster at all: there is nothing on the machine to copy, so
# naming it on a page about copying told the person nothing they could act on.
kb_ai_tool_info() {
  case "$1" in
    claude)   printf 'memory+prompts|Claude Code|' ;;
    codex)    printf 'prompts|Codex|' ;;
    hermes)   printf 'prompts|Hermes|' ;;
    opencode) printf 'prompts|OpenCode|' ;;
    cursor)   printf 'none|Cursor|' ;;
    copilot)  printf 'none|GitHub Copilot|' ;;
    gemini)   printf 'none|Gemini CLI|' ;;
    openclaw) printf 'none|OpenClaw|' ;;
    *) return 1 ;;
  esac
}

# kb_detect_ai_tools
# One line per AI tool found on this machine:  id|sync|Human name|
# Order is fixed and copyable-first, so every caller (the report below, the
# Windows wizard's checklist) shows the same list in the same order.
kb_detect_ai_tools() {
  local id
  for id in claude codex hermes opencode cursor copilot gemini openclaw; do
    kb_ai_tool_detected "$id" && printf '%s|%s\n' "$id" "$(kb_ai_tool_info "$id")"
  done
  return 0
}

# kb_enabled_sources
# Which syncable tools the person has said yes to, as a comma list. Who decides,
# in order: a --sources flag this run (KB_SYNC_SOURCES, where empty means NONE,
# because unticking every box is a decision and not an accident), the choice
# recorded on this device, and only then the tools every machine read before
# there was a choice (KB_LEGACY_DEFAULT_SOURCES), where they are found.
kb_enabled_sources() {
  # "-" is NONE spelled so it survives a Windows environment variable, which
  # cannot hold an empty string. Both spellings are accepted everywhere.
  local v id list=""
  if [ -n "${KB_SYNC_SOURCES+x}" ]; then
    v="$KB_SYNC_SOURCES"
    [ "$v" = "-" ] && v=""
    printf '%s' "$v"; return 0
  fi
  if [ -f "$HOME/.godspeed/device.env" ]; then
    v="$(sed -n 's/^[[:space:]]*GODSPEED_PROMPT_SOURCES=//p' "$HOME/.godspeed/device.env" 2>/dev/null | tail -1)"
    if grep -q '^[[:space:]]*GODSPEED_PROMPT_SOURCES=' "$HOME/.godspeed/device.env" 2>/dev/null; then
      [ "$v" = "-" ] && v=""
      printf '%s' "$v"; return 0
    fi
  fi
  for id in $KB_LEGACY_DEFAULT_SOURCES; do
    kb_ai_tool_detected "$id" && list="$list,$id"
  done
  printf '%s' "${list#,}"
}

# kb_write_prompt_sources <comma-list>
# Record the choice on this device. In device.env rather than the mission control, because
# the mission control travels to every machine and this is a fact about one of them.
kb_write_prompt_sources() {
  local v="$1" f="$HOME/.godspeed/device.env" tmp
  mkdir -p "$HOME/.godspeed"
  if [ -f "$f" ] && grep -q '^[[:space:]]*GODSPEED_PROMPT_SOURCES=' "$f" 2>/dev/null; then
    tmp="$f.tmp.$$"
    sed "s|^[[:space:]]*GODSPEED_PROMPT_SOURCES=.*|GODSPEED_PROMPT_SOURCES=$v|" "$f" > "$tmp" && mv "$tmp" "$f"
  else
    printf 'GODSPEED_PROMPT_SOURCES=%s\n' "$v" >> "$f"
  fi
  ok "recorded your choice on this device: GODSPEED_PROMPT_SOURCES=$v (in $f)"
}

# kb_write_prompt_since
# THE MOMENT THIS COMPUTER BEGAN SAVING NEW CHATS (2026-10-12). Every new conversation with an AI
# tool on this computer is saved from then on, whatever --sources says; --sources only decides
# whether a tool's chats from BEFORE that moment come in too. Until 2026-10-12 an unticked tool
# was never read at all, and the book tells every reader to untick them all, so no reader ever
# had a conversation saved. Recorded once, as GODSPEED_PROMPT_SINCE in ~/.godspeed/device.env,
# on a first install and on the first update that knows about it; never moved afterwards.
# Returns 0 when it wrote the line now, 1 when the computer already had one.
kb_write_prompt_since() {
  local f="$HOME/.godspeed/device.env"
  grep -q '^[[:space:]]*GODSPEED_PROMPT_SINCE=' "$f" 2>/dev/null && return 1
  mkdir -p "$HOME/.godspeed"
  if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then printf '\n' >> "$f"; fi
  printf 'GODSPEED_PROMPT_SINCE=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$f"
  return 0
}

# kb_sync_report
# The truth about this machine, built from what was detected and chosen, never
# from the promise. This is what the completion screen prints, so a person who
# runs no other command still learns exactly what is read and where it goes.
# Worded around what actually happens, copying conversations, because the old
# "not syncable" read as "does not work with your mission control", which was never meant.
# Since 2026-10-12 every new conversation is saved (kb_write_prompt_since), and the choice
# decides only about the older ones, so the report says both, in that order.
kb_sync_report() {
  local on=",$(kb_enabled_sources)," id sync name note saved="" older="" off="" other="" ids=""
  while IFS='|' read -r id sync name note; do
    [ -n "$id" ] || continue
    if [ "$sync" = "none" ]; then
      other="$other, $name"
      continue
    fi
    ids="$ids,$id"
    if [ "${on#*,$id,}" != "$on" ]; then
      case "$sync" in
        memory+prompts) saved="$saved  - $name: what you type to it and its answers, and its memory folder\n" ;;
        *)              saved="$saved  - $name: what you type to it, and its answers\n" ;;
      esac
      older="$older, $name"
    else
      saved="$saved  - $name: what you type to it, and its answers\n"
      off="$off, $name"
    fi
  done <<KB_TOOLS
$(kb_detect_ai_tools)
KB_TOOLS
  if [ -n "$saved" ]; then
    printf 'Every new conversation on this computer is saved in your mission control from now on:\n'
    printf '%b' "$saved"
  else
    printf 'Every new conversation on this computer is saved in your mission control from now on,\n'
    printf '  with Hermes, Claude Code, Codex or OpenCode, as soon as one of them is here.\n'
  fi
  if [ -n "$older" ]; then
    printf 'Older conversations brought in as well: %s.\n' "${older#, }"
  fi
  if [ -n "$off" ]; then
    printf 'Older conversations left out, as you chose: %s.\n' "${off#, }"
    printf '  To bring them in too, run this again with --sources naming the tools, e.g. --sources %s\n' "${ids#,}"
  fi
  if [ -n "$other" ]; then
    case "${other#, }" in
      *,*) printf 'Also on this machine: %s. You can open your mission control folder in them like in any\n' "${other#, }"
           printf '  other assistant; only their conversations cannot be copied into the mission control yet.\n' ;;
      *)   printf 'Also on this machine: %s. You can open your mission control folder in it like in any\n' "${other#, }"
           printf '  other assistant; only its conversations cannot be copied into the mission control yet.\n' ;;
    esac
  fi
  return 0
}

# =============================================================================
# FINDING A GODSPEED THAT ALREADY EXISTS, AND PUTTING ITS TOOLS WITHIN REACH
#
# Written 2026-08-09, after `godspeed map` on the Windows work PC answered with a file
# path from the rented server. Two separate holes had to be filled, and only the
# first one was obvious:
#
#   1. The tool did not know which copy of the mission control it was reading. Fixed in the
#      tool itself.
#   2. There was no `godspeed` command on that machine at all. The rented server gets
#      one because its deploy script copies the tools into /usr/local/bin; no
#      other machine ran anything that did the same. So the fix in (1) would have
#      changed nothing for someone sitting at a laptop typing `godspeed map`.
#
# Hole 2 is install work, so per D-092 it lives here and nowhere else.
# =============================================================================

# kb_godspeed_looks_real <dir>
# Is this folder a mission control, or just a folder called mission control? Checked before every answer
# so discovery cannot hand back an empty directory that happens to match a name.
kb_godspeed_looks_real() {
  local d="${1:-}"
  [ -n "$d" ] && [ -d "$d/.git" ] || return 1
  # observations/ is today's name and memory/ was yesterday's; a mission control that predates the
  # rename is still a mission control, so both count.
  [ -d "$d/observations" ] || [ -d "$d/memory" ] || [ -f "$d/AGENTS.md" ] || [ -f "$d/CLAUDE.md" ]
}

# kb_default_godspeed_dir
# Where a new mission control goes when nobody said: the top of the home folder, on every OS
# (D-179, 2026-09-01). C:\godspeed stays a power option a person types in, never the suggestion.
kb_default_godspeed_dir() { printf '%s/godspeed' "$HOME"; }
# kb_beside
# Is this run putting a mission control BESIDE the one this computer already works from, instead of
# making it the one this computer works from? The bash twin of Test-KitBeside in join.ps1.
#
# WHY THIS EXISTS. Only a handful of things on an account answer the question "which mission control
# does this computer work from": the GODSPEED_DIR line in ~/.godspeed/device.env, the two cron
# jobs, and Hermes' terminal.cwd. Every other wiring step is either inside the mission control folder
# or keyed by the mission control's own path (the assistant memory link mangles the path into its
# folder name, and kb_install_godspeed_cli writes nothing at all for a mission control that ships no
# commands), so it cannot collide. Before this switch existed, a second mission control on one
# machine took all of them, and the first mission control's daily jobs went quiet with nothing on
# screen to say so: the same failure as a renamed folder
# (a-renamed-folder-silences-every-tool-that-hardcoded-it).
#
# Who wants it: anyone keeping a work mission control beside a personal one, a reader trying the
# book's mission control before moving into it, and a screen recording that has to show a clean mission control
# on a machine that already carries a full one.
#
# An environment variable rather than a parameter threaded through four functions,
# matching KB_SYNC_SOURCES and KB_HERMES_BIN: the installer makes the choice once, every
# wiring step reads it wherever it lands, and a test sets it in one place.
kb_beside() { [ "${KB_BESIDE:-0}" = "1" ]; }

# kb_same_path <a> <b>
# Do these two paths name the same folder? Links and trailing slashes both have to be
# settled before two mission control paths can be compared. The bash twin of Test-KitSamePath.
kb_same_path() {
  local a="${1:-}" b="${2:-}"
  [ -n "$a" ] && [ -n "$b" ] || return 1
  [ "$(kb_physical_path "$a")" = "$(kb_physical_path "$b")" ]
}


# kb_cloud_synced_parents
# The folders a cloud drive syncs by default, one per line. A mission control inside any of them is a
# git folder being edited from underneath: OneDrive backs up Desktop, Documents, Pictures
# and on newer Windows Music and Videos; iCloud Drive can take Desktop and Documents; every
# cloud drive added to the Finder syncs through ~/Library/CloudStorage.
kb_cloud_synced_parents() {
  local n key d
  for n in Desktop Documents Pictures Music Videos; do
    d=""
    if command -v xdg-user-dir >/dev/null 2>&1; then
      key="$(printf '%s' "$n" | tr 'a-z' 'A-Z')"
      d="$(xdg-user-dir "$key" 2>/dev/null || true)"
      # xdg-user-dir answers with the home folder itself when a folder is not configured,
      # and the home folder is exactly where a mission control belongs, so that answer is not a parent.
      [ -n "$d" ] && [ "$d" != "$HOME" ] || d=""
    fi
    printf '%s\n' "${d:-$HOME/$n}"
  done
  printf '%s\n' "$HOME/Library/Mobile Documents" "$HOME/Library/CloudStorage" \
                "$HOME/OneDrive" "$HOME/Dropbox" "$HOME/Google Drive"
  [ -n "${OneDrive:-}" ] && printf '%s\n' "$OneDrive"
  return 0
}

# kb_physical_path <path>
# The path with ~ expanded and symlinks resolved as far as it exists, so a mission control typed
# through a link into a cloud folder is judged by where it really lands.
kb_physical_path() {
  local p="${1:-}" rest=""
  case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME${p#\~}" ;; esac
  while [ -n "$p" ] && [ "$p" != "/" ] && [ ! -d "$p" ]; do
    rest="/$(basename "$p")$rest"; p="$(dirname "$p")"
  done
  [ -d "$p" ] && p="$(cd "$p" 2>/dev/null && pwd -P)"
  # The root is spelled "/" and the rest already starts with one, so print the rest alone.
  if [ "$p" = "/" ]; then printf '%s' "${rest:-/}"; else printf '%s%s' "$p" "$rest"; fi
}

# kb_refuse_godspeed_path <path>
# Prints one plain sentence when the path is a place a mission control must not go, nothing when it
# is fine, and always returns 0 so a caller reads the sentence rather than the status.
# The rule is D-179's: never under a folder a cloud drive syncs; and not a folder at the
# very root of the disk, which is sealed on a Mac and belongs to root on Linux.
kb_refuse_godspeed_path() {
  local want parent
  [ -n "${1:-}" ] || { printf 'a mission control needs a folder path, for example %s' "$(kb_default_godspeed_dir)"; return 0; }
  want="$(kb_physical_path "$1")"
  case "$want" in
    /*/*) ;;
    /*) printf 'the root of the disk belongs to the system, so a folder there needs administrator rights on Linux and cannot be made at all on a Mac. Put it at %s' "$(kb_default_godspeed_dir)"; return 0 ;;
  esac
  while IFS= read -r parent; do
    [ -n "$parent" ] || continue
    parent="$(kb_physical_path "$parent")"
    case "$want" in
      "$parent"|"$parent"/*)
        printf '%s is synced by a cloud drive, and a synced mission control gets its history corrupted. Put it at %s instead' "$parent" "$(kb_default_godspeed_dir)"
        return 0 ;;
    esac
  done <<EOF
$(kb_cloud_synced_parents)
EOF
  return 0
}

# kb_find_godspeed [hint]
# Print the mission control already installed on this machine, or nothing. This is what makes
# "run the installer again on my other laptop" work without typing a path: the
# machine already knows where its mission control is, in more than one way, so ask it.
kb_find_godspeed() {
  local c d
  for c in "${1:-}" "${GODSPEED_DIR:-}" "${GODSPEED:-}"; do
    [ -n "$c" ] || continue
    kb_godspeed_looks_real "$c" && { (cd "$c" && pwd -P); return 0; }
  done
  # A machine joined once before already told us: the assistant's memory folder is
  # a link straight into the mission control. Walking INTO the link and asking where we landed
  # beats reading the folder's mangled name, which cannot be turned back into a
  # path (every one of : \ . and a space became the same dash).
  for c in "$HOME"/.claude/projects/*/memory; do
    [ -d "$c" ] || continue
    d="$(cd "$c" 2>/dev/null && pwd -P)" || continue
    d="$(dirname "$d")"
    kb_godspeed_looks_real "$d" && { printf '%s' "$d"; return 0; }
  done
  # The usual homes, last. /c/godspeed is how Git Bash on Windows spells C:\godspeed.
  # The `godspeed` names are where readers installed before the 2026-09-22 rename. A person who
  # already has one keeps working without moving anything.
  for c in "$HOME/godspeed" /root/godspeed /c/godspeed "$HOME/Documents/godspeed" "$HOME/dev/godspeed" \
           "$HOME/godspeed" /root/godspeed /c/godspeed "$HOME/Documents/godspeed" "$HOME/dev/godspeed"; do
    kb_godspeed_looks_real "$c" && { (cd "$c" && pwd -P); return 0; }
  done
  return 1
}

# kb_update_godspeed <mc-dir>
# Bring an existing installation up to date. Never fatal: a machine with no network
# should still finish wiring itself, it should just say plainly that it is behind.
kb_update_godspeed() {
  local godspeed="${1:-}" br
  [ -n "$godspeed" ] || { warn "kb_update_godspeed needs the mission control folder"; return 1; }
  if [ ! -d "$godspeed/.git" ]; then
    warn "$godspeed is not a git folder, so there is nothing to pull. Continuing."
    return 0
  fi
  # A mission control made on this machine five minutes ago has no remote yet, and telling its
  # owner it "could not pull" and "may be out of date" is alarming and untrue:
  # there is nowhere to be out of date FROM. Say the useful thing instead, which is
  # the one step that would make their folder reach their other machines.
  if ! git -C "$godspeed" remote get-url origin >/dev/null 2>&1; then
    ok "this mission control lives only on this computer for now. Give it a home on GitHub when you are ready, and it will travel to your other machines."
    return 0
  fi
  br="$(git -C "$godspeed" rev-parse --abbrev-ref HEAD 2>/dev/null)"
  [ -n "$br" ] && [ "$br" != "HEAD" ] || br=main
  if git -C "$godspeed" pull --rebase --autostash -q origin "$br" 2>/dev/null; then
    ok "updated your mission control to $(git -C "$godspeed" log -1 --format='%h %s' 2>/dev/null)"
  else
    warn "could not pull (no network, or a conflict to sort out by hand).
     Continuing with the copy already on this machine, which may be out of date."
  fi
}

# kb_install_godspeed_cli <mc-dir>
# Put the mission control's own command-line tools on this machine's PATH.
#
# ALL of them, not just `godspeed`. `godspeed memory search` is a one-line wrapper that runs
# `mc-memory-lookup` by bare name, so a PATH holding only `godspeed` gives you a command
# that exists and then fails — the worst of the three possible states. Nothing to do
# on a mission control that ships no tools, which is every reader's mission control, so this stays quiet there.
kb_install_godspeed_cli() {
  local godspeed="${1:-}" src="" c bindir n
  # Either place counts: agents/mc-cli, or the engine's dev/godspeed-engine/agents/mc-cli. Until
  # 2026-10-11 only the first was looked at, so a mission control whose programs live in a separate
  # engine got no commands at all and no word about it (twin of Install-KitGodspeedCli in join.ps1).
  for c in "$godspeed/agents/mc-cli" "$godspeed/dev/godspeed-engine/agents/mc-cli"; do
    [ -f "$c/godspeed" ] && { src="$c"; break; }
  done
  if [ -z "$src" ]; then
    [ -d "$godspeed/dev/godspeed-engine" ] &&
      warn "commands: $godspeed has an engine folder (dev/godspeed-engine) but no agents/mc-cli/godspeed in it, so the mission control commands were NOT installed. Pull the engine and run this again."
    return 0
  fi
  bindir="$HOME/.local/bin"
  mkdir -p "$bindir"
  n=0
  for f in "$src"/godspeed "$src"/mc-*; do
    [ -f "$f" ] || continue
    case "$f" in *.env|*.md) continue ;; esac
    # Only when it is not already runnable. An unconditional chmod rewrites the file's mode
    # even when nothing needed changing, which shows up as 16 modified files in the mission control's own
    # git folder every single time the installer runs. An installer that dirties the folder it
    # came to wire up looks exactly like an installer that changed something on purpose.
    [ -x "$f" ] || chmod +x "$f" 2>/dev/null || true
    ln -sfn "$f" "$bindir/$(basename "$f")" && n=$((n + 1))
  done
  kb_persist_path
  ok "commands: $n mission control tools are now on your PATH from $bindir (open a new terminal for it to take)"
}

# kb_record_godspeed_dir <mission control>
# Where the mission control is, in ~/.godspeed/device.env. Recorded the first time, and RE-RECORDED when
# the line names another folder: the daily jobs read this line to find the mission control, so a stale
# one after a move is a mission control that quietly files nothing
# (a-renamed-folder-silences-every-tool-that-hardcoded-it).
kb_record_godspeed_dir() {
  local godspeed="${1:-}" f="$HOME/.godspeed/device.env" recorded="" tmp keep
  [ -n "$godspeed" ] || return 0
  if kb_beside; then
    keep="$(sed -n 's/^[[:space:]]*GODSPEED_DIR=//p' "$f" 2>/dev/null | tail -1)"
    [ -z "$keep" ] || ok "device.env: GODSPEED_DIR still points at $keep. This mission control sits beside it."
    return 0
  fi
  mkdir -p "$HOME/.godspeed"
  [ -f "$f" ] && recorded="$(sed -n 's/^[[:space:]]*GODSPEED_DIR=//p' "$f" | tail -1)"
  if [ -z "$recorded" ]; then
    printf 'GODSPEED_DIR=%s\n' "$godspeed" >> "$f"
  elif [ "$(kb_physical_path "$recorded")" != "$(kb_physical_path "$godspeed")" ]; then
    tmp="$f.tmp.$$"
    sed "s|^[[:space:]]*GODSPEED_DIR=.*|GODSPEED_DIR=$godspeed|" "$f" > "$tmp" && mv "$tmp" "$f"
    ok "device.env: GODSPEED_DIR pointed at $recorded, not at this mission control. Re-pointed it."
  fi
  return 0
}

# kb_install_godspeed_tools <mc-dir> <tools-repo> [<tools-path>]
# Put the kit's own small programs on this computer.
#
# WHY THESE ARE NOT IN THE GODSPEED FOLDER. The mission control is a folder of text files and the book says so
# in the folder tour: "Nothing here needs a terminal." A Node program and a Python program sitting in
# it would be the first two things in there that are not text files a person can read. So they
# are installed the way an assistant is installed, on the machine, and they write into the
# folder from outside. Same reasoning as kb_install_godspeed_cli one function up.
#
# WHY THEY ARE NOT COPIED INTO A PRIVATE FOLDER EITHER. Before 2026-08-10 the only copy of the
# prompt collector lived in one person's own mission control, so the program the book promises its readers
# existed nowhere they could get it, and the author was running a version nobody else had. One
# copy, in the kit, installed identically on every machine, is the whole point of this function.
#
# Quiet on a kit that ships no `tools/` folder, which is every other product that uses this file.
kb_install_godspeed_tools() {
  local godspeed="${1:-}" repo="${2:-}" sub="${3:-tools}" tmp bindir f base n=0
  [ -n "$godspeed" ] || return 0
  # A join does not retype the product. The kit the tools came from is written down in
  # ~/.godspeed/device.env the first time it is known (below, beside GODSPEED_DIR), so a later run
  # that names no kit, which is what join.sh does, refreshes them instead of skipping.
  if [ -z "$repo" ] && [ -r "$HOME/.godspeed/device.env" ]; then
    repo="$(sed -n 's/^[[:space:]]*GODSPEED_TOOLS_REPO=//p' "$HOME/.godspeed/device.env" | head -1)"
  fi
  [ -n "$repo" ] || return 0          # nothing to fetch from: not an error, just nothing to do

  tmp="$(mktemp -d 2>/dev/null)" || return 0
  if ! git clone --depth 1 --quiet "$repo" "$tmp" >/dev/null 2>&1; then
    rm -rf "$tmp"
    warn "prompt archive: I could not fetch the kit's programs from $repo, so the daily job has nothing to run yet. Check this computer can reach the internet and run this again."
    return 0
  fi
  if [ ! -d "$tmp/$sub" ]; then rm -rf "$tmp"; return 0; fi

  bindir="$HOME/.local/bin"
  mkdir -p "$bindir" "$HOME/.godspeed"
  for f in "$tmp/$sub"/*; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    case "$base" in *.md) continue ;; esac
    # A KIT SHIPS PRODUCTS, NOT ITS OWN TEST SUITE. Measured on a real install during
    # Run 2: test-notebook-sync.sh and test-prompt-archive.sh were copied onto the
    # reader PATH beside mc-due and mc-check-keys, so a reader could type a command
    # that runs the kit tests against their own mission control without ever being told what it
    # was. Nothing announces the skip, because a reader has no idea these files exist
    # and telling them would only raise a question the book never answers.
    case "$base" in
      test-*|*-test|*-test.*|*_test|*_test.*|*.test.*) continue ;;
    esac
    # REMOVE FIRST, ALWAYS. kb_install_godspeed_cli one function up puts SYMLINKS in this same
    # folder, pointing back into the mission control. `cp` over a symlink writes through it, so a copy
    # here silently overwrote a file inside the mission control itself the first time this ran live, and
    # the only sign was a git folder that had changed on its own. Deleting the name first
    # means we always write a file. The test for this can only run where symlinks are real,
    # so it says out loud when it is skipped.
    rm -f "$bindir/$base" 2>/dev/null
    cp "$f" "$bindir/$base" 2>/dev/null || continue
    chmod +x "$bindir/$base" 2>/dev/null || true
    n=$((n + 1))
  done
  rm -rf "$tmp"
  [ "$n" -gt 0 ] || return 0

  # The launchers. Not symlinks and not the .js files' own shebangs: this way each program is
  # started by the node on PATH at the time it runs, and it finds its other half by sitting in the
  # same folder, which is the one thing a scheduled job can always be told.
  #
  # ONE TABLE, BOTH PLATFORMS. Every command the book tells a reader to TYPE needs a launcher, and
  # the Windows twin needs the same list, so the list lives in one obvious place in each file
  # rather than as a growing pile of if-blocks. Before 2026-08-29 only the prompt collector got
  # one, so on Windows `mc-check-keys` and `mc-compile-rules` were shell scripts nothing could
  # run, and the book printed both as commands. A kit that ships none of these gets none of them.
  #
  # The rules compiler, which a reader types by hand rather than the schedule running it.
  # It was a Python program until 2026-08-21, and the book printed it as a path inside the
  # mission control, which is a folder this installer deliberately keeps free of programs. So nobody had
  # that path, and this installer has never installed Python either: the one command Chapter
  # 17 asks a reader to type worked for nobody. Node is already a prerequisite, so it is a
  # Node program with a launcher, exactly like the collector above.
  #
  # The three registers behind the day's decision (goals, forecasts, work) joined the table on
  # 2026-09-13. The two shell programs that go with them, mc-run and mc-decide, need no
  # launcher: they are already shell, and the copy loop above made them executable.
  for pair in "prompt-harvest.js:mc-prompt-harvest" "compile-rules.js:mc-compile-rules" \
              "check-keys.js:mc-check-keys" "due.js:mc-due" \
              "goals.js:mc-goals" "forecast.js:mc-forecast" "work.js:mc-work" \
              "check-written.js:mc-check-written" "check-moves.js:mc-check-moves"; do
    lsrc="${pair%%:*}"; lcmd="${pair##*:}"
    [ -f "$bindir/$lsrc" ] || continue
    printf '#!/bin/sh\nexec node "$(dirname "$0")/%s" "$@"\n' "$lsrc" > "$bindir/$lcmd"
    chmod +x "$bindir/$lcmd" 2>/dev/null || true
  done

  # THE TWO THAT ARRIVED WITH "CONNECT MENERIO ONCE" (2026-09-20). mc-menerio-connect hands
  # the one stored key to every assistant on this computer, and mc-search searches the mission control.
  # The kit ships each of them WITH its launcher, so the copy loop above has normally put
  # them here already and there is nothing left to write. The launcher is only written here
  # when a kit ships the program without one.
  #
  # AN OLDER COPY OF THE KIT HAS NEITHER, and that is not an error: one line says so and the
  # run goes on. The line is only printed for a kit that ships the notebook programs, so
  # every other product using this file still hears nothing about a service it never offered.
  for pair in "menerio-connect.js:mc-menerio-connect" "search.js:mc-search"; do
    lsrc="${pair%%:*}"; lcmd="${pair##*:}"
    [ -f "$bindir/$lcmd" ] && continue
    if [ -f "$bindir/$lsrc" ]; then
      printf '#!/bin/sh\nexec node "$(dirname "$0")/%s" "$@"\n' "$lsrc" > "$bindir/$lcmd"
      chmod +x "$bindir/$lcmd" 2>/dev/null || true
      continue
    fi
    [ -f "$bindir/mc-notebook-sync" ] || continue
    log "commands: this copy of the kit does not have $lcmd yet, so it was skipped. Run this again after the kit is updated."
  done

  # Where the mission control is, recorded once, so a job started by the schedule with almost no
  # environment never has to guess. The programs read this file already.
  kb_record_godspeed_dir "$godspeed"
  # And where the tools came from, so the next run can refresh them unprompted.
  if ! grep -q '^[[:space:]]*GODSPEED_TOOLS_REPO=' "$HOME/.godspeed/device.env" 2>/dev/null; then
    printf 'GODSPEED_TOOLS_REPO=%s\n' "$repo" >> "$HOME/.godspeed/device.env"
  fi

  kb_persist_path
  ok "prompt archive: installed the program that files what you type to an AI, and its answers ($bindir)"
}

# kb_install_prompt_harvest <mc-dir>
# Make this machine file what its owner types to an AI, by itself, every day.
#
# WHY THIS BELONGS IN THE INSTALLER. The mission control keeps a drawer of everything he has typed to any
# assistant, so months later he can ask "how did I get that result in June" and be answered
# with the words he actually used. Filling that drawer needs something on each machine to run
# once a day, and until 2026-08-10 nothing installed it: the server had a line in its schedule
# because somebody typed one there by hand, and every other computer had nothing. A wiring
# step you perform by hand covers the machine you happened to be sitting at, which is the same
# lesson this kit already learned about the memory folder. So joining a machine wires this too.
#
# It is deliberately quiet on a mission control that ships no harvester, which is every reader's mission control for
# now: there is nothing to schedule, so there is nothing to say.
#
# KB_CRONTAB exists so the test suite can watch this work without editing the schedule of
# whoever is running the tests. A command name compiled into the code is a command no test
# can safely reach.
kb_install_prompt_harvest() {
  local godspeed="${1:-}" cron node cur line runner
  if kb_beside; then
    ok "prompt archive: left the daily job where it is. This mission control sits beside the one this computer works from."
    return 0
  fi
  cron="${KB_CRONTAB:-crontab}"

  # The installed program first, the mission control's own copy second. The second is only for a mission control set up
  # before the programs were installed on the machine, so nothing breaks between the two.
  if [ -x "$HOME/.local/bin/mc-prompt-harvest" ]; then
    runner="$HOME/.local/bin/mc-prompt-harvest"
  elif [ -f "$godspeed/bin/prompt-harvest.js" ]; then
    runner=""
  else
    return 0
  fi

  node="$(command -v node 2>/dev/null || true)"
  if [ -z "$node" ]; then
    warn "prompt archive: Node.js is not on this computer, so what you type to an AI here (and its answers) cannot be filed. Install Node.js and run this again."
    return 0
  fi
  if ! command -v "$cron" >/dev/null 2>&1; then
    warn "prompt archive: this computer has no cron, so nothing can run the daily job. What you type here will only be filed when you run it yourself: node \"$godspeed/bin/prompt-harvest.js\""
    return 0
  fi

  cur="$("$cron" -l 2>/dev/null || true)"
  case "$cur" in
    *"$godspeed/bin/prompt-harvest.js"*|*mc-prompt-harvest*|*prompt-harvest.sh*)
      # The runner carries no folder and the server's hand-written line is its own affair.
      ok "prompt archive: already scheduled on this computer"
      return 0 ;;
    *prompt-harvest.js*)
      # The mission control's own copy, scheduled for a mission control that has since moved: the line names a
      # folder that is gone, so it is replaced rather than kept beside a new one.
      ok "prompt archive: the daily job named another mission control folder, not this one. Re-pointing it."
      cur="$(printf '%s\n' "$cur" | grep -v -e 'prompt-harvest.js' -e "Keep the mission control's record of what you type" || true)" ;;
  esac

  # Hourly, not nightly, and the job itself does nothing if it already ran today. A fixed time
  # in the small hours is right for a server and wrong for a laptop, because the laptop is shut.
  mkdir -p "$HOME/.godspeed"
  if [ -n "$runner" ]; then
    line="17 * * * * \"$runner\" --once-a-day >> \"$HOME/.godspeed/prompt-harvest.log\" 2>&1"
  else
    line="17 * * * * \"$node\" \"$godspeed/bin/prompt-harvest.js\" --once-a-day >> \"$HOME/.godspeed/prompt-harvest.log\" 2>&1"
  fi
  if { [ -n "$cur" ] && printf '%s\n' "$cur"
       printf '%s\n%s\n' "# Keep the mission control's record of what you type to an AI on this computer, and its answers, up to date." "$line"
     } | "$cron" - 2>/dev/null; then
    ok "prompt archive: this computer now files what you type to an AI, and its answers, once a day"
  else
    warn "prompt archive: I could not add the daily job to this computer's schedule. Run it by hand when you want it: ${runner:-node \"$godspeed/bin/prompt-harvest.js\"}"
  fi
}

# =============================================================================
# THE TWO HALVES A PERSON'S OWN COMPUTER NEEDED, AND ONLY WINDOWS HAD
#
# Added 2026-08-09 (D-105). That morning the Windows installer grew two abilities
# this file never got: fetching what the machine is missing, and MAKING a mission control when
# there is none. So for a day, a reader on a Mac who ran the Mac command on a
# fresh machine got an error telling them to go and make a mission control first, while a
# reader on Windows got a finished setup. The maintainer spotted the asymmetry from the
# outside and asked whether the .exe was the odd one out. It was not: the bash
# half was simply behind.
#
# Everything below is the bash twin of a function in join.ps1. When you change one,
# change the other, and add the case to BOTH test.sh and windows/test-windows.ps1.
# =============================================================================

# What kind of computer is this, in terms of how software gets installed here.
kb_os() {
  case "$(uname -s 2>/dev/null)" in
    Darwin) printf 'macos' ;;
    Linux)  if command -v apt-get >/dev/null 2>&1; then printf 'linux-apt'; else printf 'linux-other'; fi ;;
    *)      printf 'other' ;;
  esac
}

# Can we become root at all? Asked BEFORE reaching for sudo_cmd, because that one
# calls die, and a missing prerequisite must never kill a run that could still
# wire up everything else and tell the person what is left.
kb_can_sudo() { [ "$(id -u)" -eq 0 ] || command -v sudo >/dev/null 2>&1; }

# Anything that could not be installed, so the end of the run can name it.
KB_MISSING=""
kb_note_missing() { KB_MISSING="$KB_MISSING $1"; }

# kb_install_one <command> <apt-package> <brew-package> <human name>
# Returns 0 only when the command is genuinely reachable afterwards, because
# "the package manager exited 0" and "the tool works" are not the same claim.
kb_install_one() {
  local cmd="$1" aptpkg="$2" brewpkg="$3" human="$4"
  command -v "$cmd" >/dev/null 2>&1 && { ok "$human is already here"; return 0; }

  case "$(kb_os)" in
    linux-apt)
      if ! kb_can_sudo; then
        warn "$human is missing, and this account cannot install software (no root, no sudo).
   Ask whoever runs this machine to install $human, then run this again."
        kb_note_missing "$human"; return 1
      fi
      log "Installing $human..."
      if [ "${KB_APT_UPDATED:-0}" -eq 0 ]; then
        sudo_cmd apt-get update -y >/dev/null 2>&1 || warn "Could not refresh the software list; trying the install anyway."
        KB_APT_UPDATED=1
      fi
      sudo_cmd apt-get install -y "$aptpkg" >/dev/null 2>&1
      ;;
    macos)
      if ! command -v brew >/dev/null 2>&1; then
        # Homebrew is not installed for them here on purpose: it is a large change
        # to their machine and it asks for their password. Their decision, not ours.
        warn "$human is missing, and this Mac has no Homebrew, which is what fetches it.
   Install Homebrew first - it is one line from https://brew.sh - then run this again."
        kb_note_missing "$human"; return 1
      fi
      log "Installing $human..."
      brew install "$brewpkg" >/dev/null 2>&1
      ;;
    *)
      warn "$human is missing and I do not know how software is installed on this system.
   Install $human yourself, then run this again."
      kb_note_missing "$human"; return 1
      ;;
  esac

  if command -v "$cmd" >/dev/null 2>&1; then ok "$human installed"; return 0; fi
  warn "$human did not become usable after installing it. Open a new terminal and try again."
  kb_note_missing "$human"; return 1
}

# The assistant itself. Hermes ships its own installer for macOS and Linux, so
# use theirs rather than inventing a second way to install their product. Since
# Batch AK (2026-09-01) this is what the prereqs fetch: Hermes is the taught
# assistant from Chapter 3, and Claude Code is Chapter 5's optional developer
# door, installed by the developer who wants it, not by this installer.
kb_install_hermes() {
  if kb_hermes_here || [ -x "$HOME/.local/bin/hermes" ]; then
    [ -x "$HOME/.local/bin/hermes" ] && { export PATH="$HOME/.local/bin:$PATH"; kb_persist_path; }
    ok "Hermes is already here"; return 0
  fi
  # KB_HERMES_COMMIT (optional, v2.19): install exactly this Hermes commit instead of whatever
  # Hermes ships today (an untested Hermes broke every fresh install on 7-8 December 2026). It
  # must be a full 40-character commit; anything else stops here, before anything is fetched.
  # Unset, the command below is the one earlier versions ran. Hermes' installer records no update
  # channel for a --commit pin, so `hermes update` keeps offering newer stable releases.
  local pin=()
  if [ -n "${KB_HERMES_COMMIT+x}" ]; then
    case "$KB_HERMES_COMMIT" in
      *[!0123456789abcdef]*|"") warn "KB_HERMES_COMMIT must be a full 40-character commit (lowercase 0-9 and a-f), so Hermes was not installed."
                      kb_note_missing "Hermes"; return 1 ;;
    esac
    if [ "${#KB_HERMES_COMMIT}" -ne 40 ]; then
      warn "KB_HERMES_COMMIT must be a full 40-character commit (lowercase 0-9 and a-f), so Hermes was not installed."
      kb_note_missing "Hermes"; return 1
    fi
    pin=(--commit "$KB_HERMES_COMMIT")
  fi
  log "Installing Hermes..."
  export PATH="$HOME/.local/bin:$PATH"
  # --non-interactive: on a real terminal Hermes' installer runs its own `hermes setup` and
  # `hermes gateway install` wizards on /dev/tty, and with its output silenced here the person saw
  # "Installing Hermes..." and nothing else, forever (fresh Ubuntu 24.04, 2026-10-18). CI has no
  # terminal, so it never hung there. Godspeed connects the AI later with `hermes model`.
  curl -fsSL https://hermes-agent.nousresearch.com/install.sh 2>/dev/null | bash -s -- --non-interactive ${pin[@]+"${pin[@]}"} >/dev/null 2>&1
  kb_persist_path
  if kb_hermes_here; then ok "Hermes installed"; return 0; fi
  warn "Hermes did not become usable. Open a new terminal and run: hermes --version"
  kb_note_missing "Hermes"; return 1
}

# Claude Code, kept for the products that still call it and for Chapter 5's
# developer path. kb_install_prereqs stopped calling this in Batch AK; the
# reader-facing installer fetches Hermes above instead. Anthropic ship an
# installer for macOS and Linux, so use theirs rather than inventing a second
# way to install their product.
kb_install_claude_code() {
  if command -v claude >/dev/null 2>&1; then ok "Claude Code is already here"; return 0; fi
  if [ -x "$HOME/.local/bin/claude" ]; then
    export PATH="$HOME/.local/bin:$PATH"; kb_persist_path
    ok "Claude Code is already here"; return 0
  fi
  log "Installing Claude Code..."
  export PATH="$HOME/.local/bin:$PATH"
  curl -fsSL https://claude.ai/install.sh 2>/dev/null | bash >/dev/null 2>&1
  kb_persist_path
  if command -v claude >/dev/null 2>&1; then ok "Claude Code installed"; return 0; fi
  warn "Claude Code did not become usable. Open a new terminal and run: claude --version"
  kb_note_missing "Claude Code"; return 1
}

# Everything a mission control needs on somebody's own computer. Reports what is still missing
# in KB_MISSING instead of stopping, because a half-wired machine that says which
# half is far more useful than one that quit on the first problem.
kb_install_prereqs() {
  say "Checking what this computer needs"
  KB_MISSING=""
  [ "$(kb_os)" != macos ] || kb_find_homebrew || true
  # git: a mission control IS a git folder. node: several mission control tools are node programs.
  kb_install_one git  git    git   "Git"     || true
  kb_install_one node nodejs node  "Node.js" || true
  # Hermes, not Claude Code, since Batch AK: the book teaches Hermes from
  # Chapter 3, and a developer who wants Claude Code gets it in Chapter 5.
  kb_install_hermes || true
  kb_install_gh || true
  KB_MISSING="${KB_MISSING# }"
}

# GitHub's own sign-in program, gh, on a Mac or Linux computer (8 October 2026). The notebook's
# Settings > Sync and schedule ownership > Connect record sync uses it to sign the computer in to
# GitHub once, when the reader connects their private GitHub copy (the book's Chapter 21): it shows a
# one-time code and GitHub's sign-in page, then tells Git to use that sign-in. Before, nothing on a
# computer signed it in, and the check could only refuse. Windows needs none of this: Git for
# Windows brings Git Credential Manager, which signs in by itself.
#
# OPTIONAL, AND QUIET WHEN IT CANNOT BE DONE: everything else works without it, so a Mac without
# Homebrew, a system without apt, or an account that cannot install software is not held up or
# warned at, and it is never listed among the things that are missing. The package is the
# system's own (Homebrew's gh, or the distribution's gh), never a new package source.
kb_install_gh() {
  command -v gh >/dev/null 2>&1 && { ok "GitHub's sign-in program (gh) is already here"; return 0; }
  case "$(kb_os)" in
    macos)     command -v brew >/dev/null 2>&1 || return 0 ;;
    linux-apt) kb_can_sudo || return 0 ;;
    *)         return 0 ;;
  esac
  local missing_before="$KB_MISSING"
  kb_install_one gh gh gh "GitHub's sign-in program (gh)" || true
  KB_MISSING="$missing_before"
  return 0
}

# kb_copy_starter_godspeed <path> <starter-repo> [folder-inside-it]
#
# Lay down a product's real starter folder, fetched from its own public repo.
#
# This exists because of a bug worth remembering. The first version of the Windows
# create path INVENTED a mission control: a short AGENTS.md written from scratch. Meanwhile the
# book's kit already ships starter-godspeed/, a proper one with context/, skills/,
# procedures.md, decisions.md, inbox/ and prompts/, which the chapters then walk the
# reader through filling in. A reader would have got a folder that did not match the
# book in their hands, and every instruction like "open context/about-me.md" would
# have failed on a file that was never there.
#
# Nothing here may invent content a product already ships. Generic on purpose: the
# caller names the repository and the folder, so this stays the shared floor.
# kb_sha256_lf <file>: the file's sha256 with Windows line endings taken out, so a recipe checked
# out with CRLF is still recognised as the version that shipped.
kb_sha256_lf() {
  if command -v sha256sum >/dev/null 2>&1; then tr -d '\r' < "$1" | sha256sum | cut -d' ' -f1
  else tr -d '\r' < "$1" | shasum -a 256 | cut -d' ' -f1; fi
}
kb_copy_starter_godspeed() {
  local path="${1:-}" repo="${2:-}" sub="${3:-starter-godspeed}" ref="${GODSPEED_STARTER_REF:-}" tmp f base
  [ -n "$path" ] && [ -n "$repo" ] || return 1
  # A packaged runtime can select its matching starter without moving the tools
  # channel. Refuse moving names and never fall back to a different starter.
  if [ -n "$ref" ] && ! [[ "$ref" =~ ^[a-fA-F0-9]{40}$ ]]; then return 1; fi
  tmp="$(mktemp -d 2>/dev/null)" || return 1

  if [ -n "$ref" ]; then
    if ! git init --quiet "$tmp" >/dev/null 2>&1 \
       || ! git -C "$tmp" fetch --depth 1 --quiet "$repo" "$ref" >/dev/null 2>&1 \
       || ! git -C "$tmp" checkout --detach --quiet FETCH_HEAD >/dev/null 2>&1; then
      rm -rf "$tmp"; return 1
    fi
  elif ! git clone --depth 1 --quiet "$repo" "$tmp" >/dev/null 2>&1; then rm -rf "$tmp"; return 1; fi
  if [ ! -d "$tmp/$sub" ]; then rm -rf "$tmp"; return 1; fi

  mkdir -p "$path"
  # Top level only, and never over something already there, so a second run cannot
  # tread on a sentence the person has already written about themselves. The
  # .[!.]* pattern catches dotfiles without matching . or .. themselves.
  #
  # One exception: .gitignore GROWS. Every mission control already has one from day one, so
  # skip-if-present means a rule the starter learns later (the dev/ fence,
  # 2026-08-19) never reaches an existing mission control - and the miss is not stale text
  # but a whole nested repository committed into the mission control's history. For that one
  # file, append the starter's pattern lines the mission control does not already have
  # (comments and blanks skipped, so a re-run adds nothing twice).
  for f in "$tmp/$sub"/* "$tmp/$sub"/.[!.]*; do
    [ -e "$f" ] || continue
    base="$(basename "$f")"
    # Never add a room this mission control already keeps under its other name. Without this the
    # top-up drops profile/ next to a perfectly good context/. See kb_room_twin.
    if [ ! -e "$path/$base" ] && [ -n "$(kb_room_twin "$path" "$base")" ]; then
      continue
    fi
    if [ -e "$path/$base" ]; then
      if [ "$base" = ".gitignore" ] && [ -f "$f" ] && [ -f "$path/$base" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
          [ -n "$line" ] || continue
          case "$line" in '#'*) continue ;; esac
          grep -qxF -- "$line" "$path/$base" 2>/dev/null || printf '%s\n' "$line" >> "$path/$base"
        done < "$f"
      fi
      continue
    fi
    cp -R "$f" "$path/" 2>/dev/null || true
  done
  # A recipe the starter ships reaches an existing mission control too (2026-09-15). Every mission control has a
  # skills/ folder from day one, so skip-if-present at the top level would keep next-action
  # and work-item, which the book's Chapter 7 says every mission control has, from any mission control made before
  # they shipped. A recipe folder is copied only when the mission control's own room holds no folder of
  # that name, so a recipe the reader has edited is never touched, and it goes into the room
  # the recipes actually live in, which on a Claude-era mission control is the hidden one.
  if [ -d "$tmp/$sub/skills" ]; then
    local room; room="$(kb_skills_room "$path")"
    for f in "$tmp/$sub/skills"/*/; do
      [ -f "$f/SKILL.md" ] || continue
      base="$(basename "$f")"
      if [ -e "$room/$base" ]; then
        # A STOCK RECIPE IS KEPT CURRENT (2026-09-30). The kit lists every SKILL.md it ever shipped
        # in .shipped-sha256; a reader's copy equal to one of them was never edited and gets the
        # new version. An edited copy matches none and is never touched. Twin of the block in
        # Copy-KitStarterGodspeed in join.ps1; change one, change both.
        if [ -f "$f/.shipped-sha256" ] && [ -f "$room/$base/SKILL.md" ] \
           && grep -qxF "$(kb_sha256_lf "$room/$base/SKILL.md")" "$f/.shipped-sha256"; then
          cp -R "$f/." "$room/$base/" 2>/dev/null || true
        fi
        continue
      fi
      mkdir -p "$room/$base" && cp -R "$f/." "$room/$base/" 2>/dev/null || true
    done
  fi
  # A STOP CHECK THE STARTER SHIPS REACHES AN EXISTING MISSION CONTROL TOO (2026-09-28). A mission control
  # made in Claude Code already has a .claude/ folder, so skip-if-present at the top level would
  # keep the deadline stop check (.claude/hooks/obligation-close-check.js: a session that finished
  # a deadline with the person closes it before it ends) from exactly the readers who use Claude
  # Code. A hook file is copied only when none of that name is there, and settings.json only gains
  # the hook entries it does not already carry: nothing the reader set is changed or removed, and
  # a settings file node cannot read is left alone. Twin of the block in Copy-KitStarterGodspeed
  # in join.ps1; change one, change both.
  if [ -d "$tmp/$sub/.claude/hooks" ]; then
    mkdir -p "$path/.claude/hooks" 2>/dev/null || true
    for f in "$tmp/$sub/.claude/hooks"/*; do
      [ -f "$f" ] || continue
      [ -e "$path/.claude/hooks/$(basename "$f")" ] || cp "$f" "$path/.claude/hooks/" 2>/dev/null || true
    done
    if [ -f "$tmp/$sub/.claude/settings.json" ]; then
      if [ ! -f "$path/.claude/settings.json" ]; then
        cp "$tmp/$sub/.claude/settings.json" "$path/.claude/settings.json" 2>/dev/null || true
      elif command -v node >/dev/null 2>&1; then
        node -e "$KB_MERGE_HOOKS_JS" "$tmp/$sub/.claude/settings.json" "$path/.claude/settings.json" >/dev/null 2>&1 || true
      fi
    fi
  fi
  rm -rf "$tmp"
  return 0
}

# Adds to a Claude Code settings.json the hook entries another one carries and it does not.
KB_MERGE_HOOKS_JS='const fs=require("fs");const [s,d]=process.argv.slice(1);let a,b;try{a=JSON.parse(fs.readFileSync(s,"utf8"));b=JSON.parse(fs.readFileSync(d,"utf8"));}catch(e){process.exit(0);}if(!b||typeof b!=="object"||Array.isArray(b))process.exit(0);const cmds=(g)=>[].concat(...(g||[]).map((x)=>(x&&x.hooks||[]).map((h)=>h&&h.command)));b.hooks=b.hooks||{};let n=0;for(const ev of Object.keys(a.hooks||{})){const have=new Set(cmds(b.hooks[ev]));for(const grp of a.hooks[ev]){if(cmds([grp]).every((c)=>have.has(c)))continue;b.hooks[ev]=(b.hooks[ev]||[]).concat([grp]);n++;}}if(n)fs.writeFileSync(d,JSON.stringify(b,null,2)+"\n");'

# kb_new_godspeed <path> [their-existing-repo-url] [starter-repo] [folder-inside-it]
#
# There is no mission control on this computer. Make one. Two shapes, because people arrive in
# two states: they already keep a mission control in a git repository somewhere and this is
# simply another machine, or they have nothing at all and today is day one.
#
# On day one the folder is COPIED from the product's own starter, never written
# from imagination. See kb_copy_starter_godspeed for what that cost us.
kb_new_godspeed() {
  local path="${1:-}" repo_url="${2:-}" starter_repo="${3:-}" starter_path="${4:-starter-godspeed}"
  [ -n "$path" ] || { warn "kb_new_godspeed needs somewhere to put it"; return 1; }

  if [ -e "$path" ] && [ -n "$(ls -A "$path" 2>/dev/null)" ] && ! kb_godspeed_looks_real "$path"; then
    warn "$path already exists and has things in it, but it is not a mission control.
   Pick an empty folder, or one that does not exist yet."
    return 1
  fi

  if [ -n "$repo_url" ]; then
    say "Getting your mission control from $repo_url"
    mkdir -p "$(dirname "$path")"
    if ! git clone "$repo_url" "$path"; then
      warn "Could not copy that repository. If it is a private one, sign in first
   (run: gh auth login) and try again. The address I tried was $repo_url"
      return 1
    fi
    ok "your mission control is now at $path"
    return 0
  fi

  say "Starting a new mission control at $path"
  mkdir -p "$path" || { warn "Could not make the folder $path"; return 1; }

  if [ -n "$starter_repo" ]; then
    log "fetching the starter folder..."
    if kb_copy_starter_godspeed "$path" "$starter_repo" "$starter_path"; then
      ok "your mission control starts with the real starter folder, the one the book fills in chapter by chapter"
    else
      # Loud, and with the way out in the same breath. A mission control of the wrong shape
      # sends somebody looking for files the book names and they do not have,
      # which is a worse hour than being told plainly here.
      warn "I could not fetch the starter folder from $starter_repo
   so I am making a bare mission control instead. It works, but it does NOT have the files the
   book walks you through (profile/, rules/, skills/, procedures.md and the rest).
   To put that right: open that address in a browser, use the green Code button ->
   Download ZIP, and copy the starter-godspeed folder from inside it into $path"
    fi
  fi

  if [ ! -d "$path/.git" ]; then
    git -C "$path" init -q || { warn "Could not start a git folder at $path."; return 1; }
  fi
  # Returns early when the starter already brought one, so the product's own
  # index survives instead of being replaced by a blank.
  kb_seed_memory_index "$path"
  kb_seed_expiry_record "$path"
  kb_seed_due_folder "$path"
  ok "your mission control is now at $path"
  return 0
}

# =============================================================================
# YOUR NOTEBOOK: CONNECT IT ONCE, AND THE CONNECTION TRAVELS WITH THE FOLDER
#
# Added 2026-08-16. Before this, the installer had no credential step of any kind.
# The book promised that every computer you own reads the same mission control, and
# said nothing at all about the one thing that did NOT travel: the key to your notebook.
# A reader who joined a second machine got their files and a notebook that was simply
# absent, with nothing anywhere saying so.
#
# The shape, which is the same one the author's own mission control uses:
#
#   secrets/mc-secrets.env.age   your credentials, locked, INSIDE the mission control folder
#   secrets/mc-key.age           the key to that, locked with ONE passphrase you choose
#   ~/.godspeed/age-key.txt            the unlocked key, on this computer only
#
# First computer: you paste the token once, and choose a passphrase. Every computer
# after that: you type the passphrase, and everything is live. Nothing is ever carried
# between machines, and nothing is lost when a laptop dies.
#
# THE TRADE, said plainly, because a reader deserves it before they choose: anyone who
# has BOTH your mission control folder and your passphrase has your credentials. That is the same
# bargain as a password manager. Keep the folder private and put the passphrase in your
# password manager.
#
# A reader who never connects a notebook is not nagged and loses nothing: every one of
# these functions is quiet and returns success when there is no notebook.
#
# KB_AGE / KB_AGE_KEYGEN exist so the test suite can watch this work with a stand-in.
# A command name compiled into the code is a command no test can safely reach - the
# same reason KB_CRONTAB exists further up this file.
# =============================================================================

kb_age()        { printf '%s' "${KB_AGE:-age}"; }
kb_age_keygen() { printf '%s' "${KB_AGE_KEYGEN:-age-keygen}"; }
kb_have_age()   { command -v "$(kb_age)" >/dev/null 2>&1 && command -v "$(kb_age_keygen)" >/dev/null 2>&1; }

kb_godspeed_key_path() { printf '%s' "${GODSPEED_AGE_KEY:-$HOME/.godspeed/age-key.txt}"; }

# kb_ensure_age
# Fetch the one program the locked store needs, at the moment it is needed.
#
# WHY HERE AND NOT IN kb_install_prereqs. Most readers never connect Menerio, and a
# program that locks credentials has no business on the computer of somebody who has
# none. So it is fetched only after a reader has said yes, pasted a key, or opened a
# folder that already carries one. Before 2026-09-20 nothing fetched it at all: a reader
# said yes, pasted the key, and was told to go and install a program and start again,
# which is exactly the errand an installer exists to run.
#
# A stand-in named by KB_AGE is never "fixed" by installing the real one, so the test
# suite still never reaches a package manager.
kb_ensure_age() {
  kb_have_age && return 0
  [ -z "${KB_AGE:-}${KB_AGE_KEYGEN:-}" ] || return 1
  kb_install_one age age age "age (the small program that locks your key)" || true
  kb_have_age
}

# kb_notebook_state <mission control> -> connected | sealed | locked-out | none
#   connected   this computer can already open the credentials in that folder
#   sealed      the folder carries them, and the key to them, waiting for a passphrase
#   locked-out  the folder carries credentials, this computer cannot open them, and there
#               is no sealed key to ask a passphrase for. Nothing may be written here.
#   none        there is no notebook here yet, which is a complete way to own a mission control
#
# LOCKED-OUT IS THE ONE THAT MATTERS, and it was missing on the day this was written.
# Without it, a run on a machine that already had somebody's mission control read "I cannot open this"
# as "there is nothing here", took a new token and re-locked the whole store to THIS
# computer's key. Every other computer sharing that folder would have been shut out of
# every credential in it at once, silently. It happened during testing and was survivable
# only because the file was committed. A wrong answer here destroys the thing the feature
# exists to protect, so it gets its own name and its own refusal.
kb_notebook_state() {
  local godspeed="${1:-}" key store
  key="$(kb_godspeed_key_path)"; store="$godspeed/secrets/mc-secrets.env.age"
  if [ -f "$store" ] && [ -r "$key" ] && kb_have_age \
     && "$(kb_age)" -d -i "$key" "$store" >/dev/null 2>&1; then
    printf 'connected'; return 0
  fi
  if [ -f "$godspeed/secrets/mc-key.age" ]; then printf 'sealed'; return 0; fi
  if [ -f "$store" ]; then printf 'locked-out'; return 0; fi
  printf 'none'
}

# kb_unseal_godspeed_key <mission control>
# The SECOND computer, and every one after it. One passphrase, and every credential the
# folder carries is live here. This is the half that makes the promise true.
kb_unseal_godspeed_key() {
  local godspeed="${1:-}" key sealed
  key="$(kb_godspeed_key_path)"; sealed="$godspeed/secrets/mc-key.age"
  [ -f "$sealed" ] || return 1
  [ -r "$key" ] && return 0
  kb_have_age || { warn "notebook: this computer needs the 'age' program to unlock your credentials. Install it (Linux: apt install age, Mac: brew install age) and run this again."; return 1; }
  have_tty || { warn "notebook: this folder carries your connection, but I cannot ask for your passphrase here. Run the installer again from a terminal window."; return 1; }

  kb_tell ""
  kb_tell "This computer has no key yet, but your mission control folder carries one."
  kb_tell "Type your mission control passphrase to unlock every credential at once:"
  mkdir -p "$(dirname "$key")"
  if kb_run_interactive "$(kb_age)" -d -o "$key" "$sealed"; then
    chmod 600 "$key" 2>/dev/null || true
    ok "notebook: unlocked. Nothing had to be carried to this computer."
    return 0
  fi
  # A half-written key is worse than none: it looks like a connection and opens nothing.
  rm -f "$key" 2>/dev/null || true
  warn "notebook: that passphrase did not open it, so nothing was changed. Your passphrase is in your password manager; run the installer again to try once more."
  return 1
}

# kb_seal_godspeed_key <mission control>
# The FIRST computer. Put the key INTO the folder, locked with one passphrase, so the
# next computer needs nothing carried to it. Refuses to seal a key that opens nothing,
# and proves the round trip before it keeps the result: an unverified backup is not a
# backup, and the machine that would discover that is the new one, at the moment it has
# no other way in.
kb_seal_godspeed_key() {
  local godspeed="${1:-}" key sealed recovered
  key="$(kb_godspeed_key_path)"; sealed="$godspeed/secrets/mc-key.age"
  [ -r "$key" ] || return 1
  [ -f "$sealed" ] && return 0
  kb_have_age || return 1
  have_tty || { warn "notebook: I could not ask for a passphrase here, so your key was NOT put into the folder. Until it is, a second computer cannot pick up the connection."; return 1; }
  if [ -f "$godspeed/secrets/mc-secrets.env.age" ] \
     && ! "$(kb_age)" -d -i "$key" "$godspeed/secrets/mc-secrets.env.age" >/dev/null 2>&1; then
    warn "notebook: the key on this computer does not open the credentials in that folder, so sealing it would produce a passphrase that unlocks nothing. Nothing changed."
    return 1
  fi

  kb_tell ""
  kb_tell "Choose a passphrase. This is the ONE thing you will type on your next computer,"
  kb_tell "and the one thing to put in your password manager. You will be asked twice."
  mkdir -p "$godspeed/secrets"
  kb_run_interactive "$(kb_age)" -p -o "$sealed" "$key" || {
    rm -f "$sealed" 2>/dev/null || true
    warn "notebook: your key was NOT put into the folder, so a second computer cannot pick up the connection yet. Run the installer again to try once more."
    return 1; }

  recovered="$(mktemp 2>/dev/null)" || recovered="$godspeed/secrets/.check.tmp"
  kb_tell ""
  kb_tell "Type the same passphrase once more, so I can prove it really opens:"
  if kb_run_interactive "$(kb_age)" -d -o "$recovered" "$sealed" && cmp -s "$recovered" "$key"; then
    rm -f "$recovered"
    ok "notebook: your connection now travels with the folder. On your next computer, that passphrase is all you type."
    return 0
  fi
  rm -f "$recovered" "$sealed"
  warn "notebook: the two passphrases did not match, so nothing was kept. Run the installer again."
  return 1
}

# kb_store_notebook_token <mission control> <token>
# Put one credential into the folder's locked store, making a key for this computer first
# if there is none. Merges: a store that already holds other credentials keeps them.
kb_store_notebook_token() {
  local godspeed="${1:-}" token="${2:-}" key store plain recipient
  [ -n "$token" ] || return 1
  kb_have_age || { warn "notebook: this computer needs the 'age' program to keep a credential safely. Install it (Linux: apt install age, Mac: brew install age) and run this again."; return 1; }
  key="$(kb_godspeed_key_path)"; store="$godspeed/secrets/mc-secrets.env.age"
  # NEVER re-lock a store this computer cannot already open. Writing it would encrypt the
  # whole thing to this machine's key and shut out every other computer that shares the
  # folder - all of them, from every credential, in one step and without a word.
  if [ -f "$store" ] && { [ ! -r "$key" ] || ! "$(kb_age)" -d -i "$key" "$store" >/dev/null 2>&1; }; then
    warn "notebook: that folder already carries credentials this computer cannot open, so I am not touching them. Unlock it first with the mission control passphrase, or point me at a different folder."
    return 1
  fi
  mkdir -p "$(dirname "$key")" "$godspeed/secrets"
  if [ ! -r "$key" ]; then
    "$(kb_age_keygen)" -o "$key" >/dev/null 2>&1 || { warn "notebook: I could not make a key on this computer."; return 1; }
    chmod 600 "$key" 2>/dev/null || true
  fi
  recipient="$("$(kb_age_keygen)" -y "$key" 2>/dev/null)"
  [ -n "$recipient" ] || { warn "notebook: the key on this computer is not readable."; return 1; }

  plain="$(mktemp 2>/dev/null)" || return 1
  if [ -f "$store" ]; then
    "$(kb_age)" -d -i "$key" "$store" 2>/dev/null | grep -v '^MENERIO_' > "$plain" || true
  fi
  # One credential, one name. Menerio used to hand out a separate connector token and
  # API key, and this wrote the same value under both names so a reader still pasted one
  # thing. Since 2026-08-16 an API key with "Godspeed access" opens both doors, so there is
  # one name and nothing to reconcile.
  printf 'MENERIO_API_KEY=%s\n' "$token" >> "$plain"
  if "$(kb_age)" -r "$recipient" -o "$store" "$plain" 2>/dev/null; then
    rm -f "$plain"
    ok "notebook: your credential is kept inside your mission control folder, locked."
    return 0
  fi
  rm -f "$plain"
  warn "notebook: I could not write the credential into your mission control folder."
  return 1
}

# kb_seed_expiry_record <mission control>
# The file that remembers WHEN each of your keys dies.
#
# WHY IT EXISTS. A key is not just a thing you own, it is a thing with a lifespan, and the
# day it dies nothing announces it. The service simply starts saying no, and the message it
# gives back blames whatever asked rather than the date. Most keys never expire; the ones
# that do usually last a year, which is exactly long enough to have forgotten.
#
# WHY A FILE AND NOT A CALENDAR ENTRY. A calendar entry belongs to one account on one
# service. This travels in the folder with the key it is about, every computer you own reads
# it, your morning brief can read it, and `mc-check-keys` can read it. It also survives you
# changing calendars, which people do.
#
# Never overwrites one you already have, and holds no key: names, dates and links only.
kb_seed_expiry_record() {
  local godspeed="${1:-}" f
  [ -n "$godspeed" ] || return 0
  f="$godspeed/secrets/expires.txt"
  [ -f "$f" ] && return 0
  mkdir -p "$godspeed/secrets" 2>/dev/null || return 0
  # THE TEXT BELOW IS THE READER KIT'S COPY, BYTE FOR BYTE, and a test compares them.
  # It drifted once and the drift was live: a reader with a NEW mission control got this file from
  # the kit's starter-godspeed/ and a reader with an EXISTING mission control got it from here, and the
  # two had not been the same since the @ convention was added. So the one every reader
  # with an established mission control ended up with was the one nobody had edited, and it did not
  # document the convention mc-check-keys implements. Two copies of one file is two
  # places to fix a typo. If you change one, change both, and the test will say so.
  cat > "$f" <<'EXPIRYEOF'
# When your keys run out.
#
# Some keys last forever. Some die after a year, and on that morning nothing tells you:
# whatever used the key simply stops working, and the error blames the wrong thing. This
# file is how your mission control knows the date before you do.
#
# One key per line. Three things, separated by spaces:
#
#     NAME_OF_THE_KEY     the date it dies     the page you get a new one from
#
# Like this:
#
#     SOME_SERVICE_TOKEN  2027-03-14  https://example.com/account/tokens  # what it opens
#
# The date is written year first: 2027-03-14 is the 14th of March, 2027. Write `never`
# instead of a date for a key you have checked and that does not expire. Write `-` instead
# of a page when there is nowhere to go and get one, and put the steps in the words after
# the # so the reminder still tells you what to do.
#
# The words after the # are for you. Say what the key opens, in your own words, because in
# a year you will not remember what its name meant.
#
# A KEY THAT LIVES ON ONE COMPUTER. Nearly every key belongs in the locked store next door,
# because putting it there once puts it on every computer you own. A few must not: a login
# that belongs to one machine stops being that machine's login the moment two machines share
# it. Those keys are not in the store, so write down where they DO live, with an @, and read
# it as the word "at":
#
#     SOME_LOGIN@/the/file/it/lives/in  2027-03-14  -  # what it opens, and how you renew it
#
# It is counted down exactly like every other line. The only difference is that `mc-check-keys`
# knows not to go looking for it in your store, and so does not tell you it is missing.
#
# NEVER PUT A KEY ITSELF IN HERE. This file is plain text and travels with your folder.
# Names, dates, file paths and links only. The keys themselves are locked, next door, or in
# the one file the @ names.
#
# WHAT READS IT: your morning brief, which starts mentioning a key two months before it
# dies (once a week), then every morning for the last fortnight, and every morning after
# it has died. Changing the date here is the off switch. And `mc-check-keys`, any time
# you want to ask.
EXPIRYEOF
  ok "keys: made secrets/expires.txt, where you write down when a key runs out"
  return 0
}

# kb_seed_due_folder <mission control>
# The room that holds everything in the person's life with a last day.
#
# WHY IT EXISTS. A calendar reminder fires on a date and knows nothing else, so it goes off about
# something already done, and once that has happened a few times a person stops reading reminders.
# The one that mattered then goes past too. This room is the other shape: a target, a deadline or both, and
# how loud the mission control gets follows how much of the window between them is left.
#
# WHY IT IS SEEDED HERE AS WELL AS SHIPPED IN starter-godspeed/. kb_copy_starter_godspeed tops up a mission control that
# already exists, which covers almost everybody, but it needs the network and the starter
# repository. This costs nothing and covers the reader whose top-up could not run. Same reason
# kb_seed_expiry_record exists.
#
# THE TEXT BELOW IS A COPY OF teach-it-once-kit/starter-godspeed/due/README.md, byte for byte, and
# test.sh compares them. Two copies of one file is two places to fix a typo, and the one nobody
# edits is the one every reader ends up with. Change the kit's copy, then copy it here and into
# the Write-KitDueFolder twin in join.ps1.
#
# Never overwrites a README the person already has, and never touches an obligation file.
kb_seed_due_folder() {
  local godspeed="${1:-}" f
  [ -n "$godspeed" ] || return 0
  f="$godspeed/due/README.md"
  [ -f "$f" ] && return 0
  mkdir -p "$godspeed/due" 2>/dev/null || return 0
  cat > "$f" <<'DUEEOF'
# due - the things with a day

**This room starts empty, and an empty one costs you nothing.** It fills the first time you tell
your mission control about something with a day attached: a day you would like it done by, or a
last day before it costs you. If you never do, you have an empty folder and you have
lost nothing.

## Why this is not a reminder

A calendar reminder fires on a date and knows nothing else. It cannot tell whether you already did
the thing, so it goes off afterwards, and after that happens a few times you stop reading
reminders. Then one of them stops on its last occurrence whether or not the job got done, and that
is the one that mattered.

Everything in here is built to fix both halves of that.

## Three dates, and you usually need only one

Every thing in here can carry up to three dates:

- **The day you can start.** Optional. If you leave it out, it is the day you add the thing.
- **The day you would like it done.** A target, soft, like a date in a calendar. Missing it costs
  you nothing.
- **The day it starts costing you.** A deadline, hard: after it there is a fee, a fine, a lost
  chance.

It needs at least a target or a deadline. Many people only ever need the target.

| What it has | What your mission control does |
|---|---|
| **A deadline only** | The window below: quiet at first, louder as the last day comes. After the last day your brief mentions it twice more, three days apart, then waits for your word; it stays open until you close it or drop it. |
| **A target only** | Nothing until that day. One mention on the day. Once it has passed it never gets louder: the next morning it asks you once, "A new date, or as soon as you can?" A new date becomes the new target. "As soon as you can", or no answer at all, keeps it open with a gentle line in your brief about once a week, until you finish it or drop it. |
| **Both** (a tax return: aim for the end of January, must by the end of February) | The deadline's window, plus one mention on the target day. After the target it says you are past it and names the deadline. It does not ask for a new date, because the deadline decides. |
| **Repeating** | A new window each time. The target sits at the same place inside every window. |

In your morning's three places, a target you have passed comes after every deadline, and it never
gets louder than that one line. It is a wish you gave yourself, not a bill.

## The window, for a deadline

A deadline holds **the first day you can do the thing, and the last day you still can.** Not a due
date. A window.

How loud your mission control gets follows how much of the window is left, as a fraction:

| Left of the window | Your mission control |
|---|---|
| more than half | says it once when the window opens, then at most monthly |
| half to a quarter | a line in your brief about every fortnight |
| a quarter to a tenth | its own line, near the top, about weekly |
| the loud days at the end: a tenth of the window, never fewer than three days and never more than fourteen | every morning |

**One rule, whether the window is a week or a year.** That is the whole reason you can have a
hundred of these. There is nothing to tune per item, and if a thing feels like it needs its own
setting, the window is wrong rather than the rule. A target adds no setting either: every target
behaves the same way.

## What a file looks like

One file per thing, named however you like:

```
due/car-service.md

TITLE:          Car service before the warranty runs out
DONE-WHEN:      The car has been serviced at a garage the warranty accepts.
COST-IF-MISSED: The warranty ends. A gearbox after that is mine to pay for.
SELF-CHECK:     none
SELF-CHECK-ARG:
REPEATS:        yearly
LINK:           https://example.com/book-a-service
SOURCE:         me, 2026-08-29

## Windows
STRIP: 2026-09-01 2027-02-28

## Log
- 2026-08-29 created, window 2026-09-01 to 2027-02-28
```

A target is one more word on the window line. A present to buy before a birthday, with no
deadline at all, reads `STRIP: 2026-04-20 - target 2026-05-10`: from the 20th of April, aiming for
the 10th of May, and the `-` says there is no last day. With both, it is
`STRIP: 2026-10-01 2027-02-28 target 2027-01-31`. When you give a new day after missing one, it is
written beside the old one as `moved 2027-02-10`.

Plain text. Read it, edit it, delete it. The program writes the same shape you would.

**A repeating thing is ONE file that grows a new window each time**, never one file per occurrence.
That is what keeps a hundred of these at a hundred files instead of thousands.

## The four questions, asked once

When you add one, answer four things and never be asked again:

1. What is true when this is finished?
2. Is there a day after which this costs you something, or is it a day you would like to have it
   done by? (Or both. And if you cannot start yet, from when.)
3. What does it cost you if it slips? Only asked when there is a deadline: a target costs nothing.
4. **How could your mission control tell you did it, without asking you?**

The fourth is the one that matters and the one everybody skips. Some things can answer it. A key is
replaced when the date in `secrets/expires.txt` moves. A backup happened if the file is newer than
the window. Those close themselves and never nag you again after you act, which is exactly the
failure that kills every reminder app.

Most things cannot answer it, and **that is a fine answer**. Nobody can tell your mission control that you
submitted a timesheet into somebody else's website. Those say so and wait for you to say the word.
Ask the question anyway, every time, because knowing which kind a thing is changes what you build
around it.

## No date, not eligible

`mc-due add` refuses anything that has neither a target nor a deadline, in those words. That
refusal is the only thing between this folder and a to-do app you stop maintaining. "Someday" is
not a target; "by the 10th of May" is.

## Three states, and only three

**open, done, dropped.** Done can happen by itself when there is a self check. **Dropped only ever
comes from you**, which is why the command makes you type `--yes`.

**Done is never written in here.** A file in this room is the plan. When a thing is finished,
that is something that happened, so it goes where the things that happened go: a small file in
`world/events/` that says `closes: [due/car-service]` and, on an `evidence:` line, what shows it
(your words, a receipt, a commit). A drop is the same with `drops:`. Everything that asks "is this
still open" works it out from those, so there is only one place the answer can live and nothing
can disagree with it. Why: in the mission control this kit comes from, a post was approved and
published in a working session, the memory wrote that down the same day, and the deadline file
kept saying open, so the morning brief told its owner for five mornings that the finished work was
waiting. `mc-due done` and `mc-due drop` write the event for you, and when your assistant finishes
one of these with you in a session it closes it before the session ends.

Something whose window closed without being done **stays open**. Nothing tidies it away, because
for a deadline "nobody got to it" is the failure, not a quiet success. It does stop shouting:
your brief mentions it twice more, three days apart, and then waits for your word, because the
likeliest reason is that you did it and forgot to say so. The full list keeps showing it.

## Your keys are already in here

If you keep `secrets/expires.txt`, the record of your keys, `mc-due` reads it and treats each key as one of
these. You never write a date in two places, and there is one thing nagging you rather than two
that disagree. Moving the date in that file is still the off switch, and it is now also the proof:
moving it forward is what replacing a key looks like from outside, so the reminder closes itself.

## You do not need a calendar

Not for any of this. If you do have one, your assistant can add **one entry per thing**, and one is
the whole rule. For a deadline it goes on the day your mission control starts being loud, not on the day the thing dies, and
the death date goes in the title so the single entry says both. For a target it goes on the target
day, and a thing with both gets the target-day entry with the deadline in its title. Never two
entries about one date: the day they disagree with each other you stop believing either.

It comes out again when you finish, as long as the day has not passed yet. That is the part that
makes one entry safe, because otherwise an entry you already acted on sits there being wrong. A day
that has already gone by is left alone: it is a record of what happened.

You can also go the other way and add one from your phone, by writing an event that says
`mission control: from 1 Feb`. **The calendar never decides when you get nagged and never knows whether you
acted.**

## The commands

```
mc-due                     everything, loudest first
mc-due today               at most three, which is what your morning brief reads
mc-due add <name> ...      make one: --target, --to (the deadline), or both
mc-due target <name> D     a new day you would like it done (or: asap, as soon as you can)
mc-due done <name>         you did it (an event in world/events/ says so)
mc-due drop <name> --yes   call it off; nothing is deleted
mc-due check               run the self checks, close what is provably done
mc-due state               which are open, and what closed the others
```

The card is `procedures/what-runs-out-and-when.md` in the kit. The guide: https://godspeedmissioncontrol.com/guide/deadlines
DUEEOF
  ok "deadlines: made due/, the room for everything with a last day"
  return 0
}

# kb_write_mcp_config <mission control>
# The file that tells CLAUDE CODE where Menerio is, and nothing else.
#
# IT USED TO SAY "your assistant", which was an over-claim the moment the book stopped
# being a Claude Code book. Hermes never reads a folder .mcp.json: checked in the
# Hermes source, there is not one reference to it. Codex does not read it either. So a
# mission control does NOT carry the other assistants' configuration, and this file must not imply
# that it does.
#
# IT ALSO USED TO END BY TELLING THE READER TO RUN `hermes mcp add` BY HAND. That was the
# honest sentence while nothing else existed, and it was the opposite of what the owner
# asked for on 2026-09-20: "I connect Menerio ONCE and every way I use the mission control is
# connected." The kit's mc-menerio-connect now gives Hermes and Codex the same
# connection from the same stored key, and kb_connect_assistants below runs it. So this
# function is only the floor: what Claude Code gets when the kit on this computer is too
# old to have that program.
#
# The file NAMES the credential rather than carrying it, so it is safe to keep in the
# folder and to push. Never overwrites one you wrote. The ONE file it does replace is the
# starter's own empty one, {"mcpServers": {}}, because every mission control made from the starter
# has it, and "already there, left as you have it" over an empty file meant a connected
# reader whose Claude Code had no connection at all.
kb_write_mcp_config() {
  local godspeed="${1:-}" f
  [ -n "$godspeed" ] || return 0
  f="$godspeed/.mcp.json"
  if [ -f "$f" ] && [ "$(tr -d ' \t\r\n' < "$f" 2>/dev/null)" != '{"mcpServers":{}}' ]; then
    ok "notebook: .mcp.json is already there, left as you have it"
    return 0
  fi
  cat > "$f" <<'JSONEOF'
{
  "_comment": [
    "THIS FILE IS READ BY CLAUDE CODE. It says where Menerio is, and it NAMES the",
    "credential rather than carrying it. ${MENERIO_API_KEY} is read from this computer's",
    "environment when Claude Code starts, so this file holds no secret and is safe to",
    "keep in the folder. The value itself lives locked in secrets/, and travels with the",
    "folder to every computer you own.",
    "Hermes and Codex do not read this file. They keep their own settings, and",
    "`mc-menerio-connect` gives them the same connection from the same stored key.",
    "The installer runs it for you. Run it again yourself after you add an assistant.",
    "Delete this file if you do not use Claude Code. Nothing else in the book needs it."
  ],
  "mcpServers": {
    "menerio": {
      "url": "https://mcp.menerio.com",
      "headers": {
        "Authorization": "Bearer ${MENERIO_API_KEY}",
        "Accept": "application/json, text/event-stream",
        "Content-Type": "application/json"
      }
    }
  }
}
JSONEOF
  ok "notebook: wrote $f for Claude Code, and it names your credential instead of carrying it."
}

# kb_connect_assistants <mission control>
# Connect Menerio ONCE, and every assistant on this computer has it.
#
# WHY THIS EXISTS. Until 2026-09-20 the connect step stored the key, wrote .mcp.json for
# Claude Code, and then printed a command for the reader to type so Hermes had it too.
# Codex was not mentioned at all. Three assistants, three separate connections, and only
# one of them made by the installer. The owner's words: "I do not want to connect
# everything individually."
#
# The work is done by mc-menerio-connect, which lives in the kit beside the other
# programs. It reads the key from the locked store in the mission control, MERGES the connection
# into .mcp.json (so a file that already names other servers keeps them), writes Hermes'
# own settings and Codex's own settings, and prints one line for each. That report is
# shown to the reader exactly as it comes, because it says what really happened on THIS
# computer, and a sentence written here could only say what was hoped for.
#
# It is told where the mission control is three ways (--godspeed, GODSPEED_DIR, and the folder it starts in),
# because a mission control sitting beside another one is NOT the mission control in ~/.godspeed/device.env, and a
# connection written into the wrong mission control reads exactly like one that worked.
#
# AN OLDER KIT HAS NO SUCH PROGRAM. Then Claude Code still gets its file, the way it
# always did, and one line says what is missing and how to get it.
kb_connect_assistants() {
  local godspeed="${1:-}" tool out rc
  [ -n "$godspeed" ] || return 0
  tool="$HOME/.local/bin/mc-menerio-connect"
  if [ "$(kb_notebook_state "$godspeed")" != "connected" ] || [ ! -f "$tool" ]; then
    kb_write_mcp_config "$godspeed"
    if [ ! -f "$tool" ] && [ "$(kb_notebook_state "$godspeed")" = "connected" ]; then
      log "Menerio: this copy of the kit cannot connect Hermes and Codex for you yet. Run this installer again after the kit is updated, and it will."
    fi
    return 0
  fi

  # WHAT THE FIRST RUN WITH THE REAL PROGRAM SHOWED (2026-09-20), and the three lines below
  # it changed. The program finishes its whole report and THEN exits 1 when anything in it
  # failed, a refused key included, so "stopped early" was the wrong sentence and the
  # single step went on to print "connected" straight under a refusal. KB_MENERIO_PROBLEM
  # carries the answer to whoever prints the last line.
  #
  # And the program takes MENERIO_API_KEY from the environment BEFORE it opens the store.
  # That is right for a terminal and wrong here: this shell may still hold the key of
  # another mission control, or last year's, and that one would be written into Hermes' .env over the
  # key the reader pasted a moment ago. So it is taken out of the program's environment,
  # and the store this step has just written is the only thing it can read.
  KB_MENERIO_PROBLEM=0
  log "Menerio: giving every assistant on this computer the same connection"
  # Its stdin is /dev/null on purpose. Piped from curl, THIS SCRIPT is what is arriving on
  # stdin, and a program that reads one line of it eats the rest of the install.
  [ -x "$tool" ] || chmod +x "$tool" 2>/dev/null || true
  out="$(cd "$godspeed" 2>/dev/null && unset MENERIO_API_KEY && GODSPEED_DIR="$godspeed" "$tool" --godspeed "$godspeed" 2>&1 </dev/null)"; rc=$?
  [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^\(.\)/   \1/'
  if [ "$rc" -ne 0 ]; then
    KB_MENERIO_PROBLEM=1
    warn "Menerio: mc-menerio-connect found a problem, so something above is not working yet. Its own lines say what. When that is put right, run it again: mc-menerio-connect"
  fi
  # The floor, for a program that reported and still left Claude Code without a file.
  [ -f "$godspeed/.mcp.json" ] || kb_write_mcp_config "$godspeed"
  return 0
}

# kb_wire_mail <mission control>
# Tell every assistant on this computer that the mission control has a mail tool. Connects NO mailbox.
#
# WHY (2026-09-21, email plan). Email is optional and is never asked for during an install.
# But when a reader later connects Gmail once (THE GMAIL STEP, below), every assistant
# should already know the tool, so there is nothing to wire by hand afterwards and no
# assistant needs its own Google sign-in. So every install and every re-run adds the one
# mc-mail entry to .mcp.json, Codex and Hermes, holding no key: the tool reads the mission control's
# locked store itself. With nothing connected it answers "not connected" and nothing else
# changes. Runs on ONE ordinary computer; it needs no server and no second machine.
#
# It never fails an install. An older kit without the tool is simply skipped.
kb_wire_mail() {
  local godspeed="${1:-}" tool out
  [ -n "$godspeed" ] || return 0
  tool="$HOME/.local/bin/mc-mail.js"
  [ -f "$tool" ] || return 0
  command -v node >/dev/null 2>&1 || return 0
  # stdin is /dev/null for the reason kb_connect_assistants gives: piped from curl, this
  # script is what is arriving on stdin.
  out="$(cd "$godspeed" 2>/dev/null && GODSPEED_DIR="$godspeed" node "$tool" setup 2>&1 </dev/null)" || true
  [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/   /'
  return 0
}

# kb_mail_status <mission control>
# What the mail tool says about this mission control's mailboxes (mc-mail status), or nothing and
# a failure when it cannot tell: no tool, no Node.js, a failed answer, or no answer within
# KB_MAIL_STATUS_MS milliseconds (default 20000). The one place the note below reaches the tool,
# so a test can stand in for it.
kb_mail_status() {
  local godspeed="${1:-}" tool="$HOME/.local/bin/mc-mail.js"
  [ -n "$godspeed" ] && [ -d "$godspeed" ] && [ -f "$tool" ] || return 1
  command -v node >/dev/null 2>&1 || return 1
  ( cd "$godspeed" && GODSPEED_DIR="$godspeed" node -e '
const r = require("child_process").spawnSync(process.execPath, [process.argv[1], "status"],
  { encoding: "utf8", timeout: Number(process.argv[2]) || 20000, stdio: ["ignore", "pipe", "ignore"] });
if (r.error || r.status !== 0) process.exit(1);
process.stdout.write(r.stdout || "");' "$tool" "${KB_MAIL_STATUS_MS:-20000}" 2>/dev/null )
}

# kb_mail_note <mission control>
# One line at the end of an install about email, and only what is true. The mail tool is asked
# first: a connected mailbox is named; with none connected, email is optional and the line says
# how to switch it on. When the tool cannot tell, nothing is said about email at all.
# Until 27 October 2026 this said "switched off" without asking, also on a computer whose mission
# control had its own address connected, and it named book chapters that somebody who installed
# from the website does not have (product issue #81). The words are the same on Windows
# (Write-KitMailNote in join.ps1); test.sh compares them.
kb_mail_note() {
  local out line acct rest addr connected="" none=0
  out="$(kb_mail_status "${1:-}")" || return 0
  while IFS= read -r line; do
    acct="${line%%: *}"; rest="${line#*: }"
    [ "$acct" != "$line" ] || continue
    case "$acct" in ""|*[!A-Za-z0-9-]*) continue ;; esac
    case "$rest" in
      "not connected"*) none=$((none + 1)) ;;
      "connected ("*) addr="${rest#connected (}"; connected="${connected:+$connected, }${addr%%)*}" ;;
      "connected"*) connected="${connected:+$connected, }$acct" ;;
    esac
  done <<EOF
$(printf '%s\n' "$out" | tr -d '\r')
EOF
  if [ -n "$connected" ]; then
    echo "  * Email is connected: $connected."
  elif [ "$none" -gt 0 ]; then
    echo "  * Email is optional and not connected. When you want your mission control to read your Gmail"
    echo "    and save draft replies there (it sends nothing; you press Send in Gmail), ask your assistant:"
    echo "    Connect Gmail for me. How it works: https://godspeedmissioncontrol.com/guide/email"
  fi
  return 0
}

# =============================================================================
# THE GMAIL STEP, RETIRED (2026-09-22)
#
# From 2026-09-21 to 2026-09-22 this installer had a Gmail step: on a re-run it asked
# "Connect Gmail now?", and `--only gmail` started a guide that walked the reader through
# registering their own Google app in Google's developer console. A real run stopped part
# way, and the reviewed email plan (mission control work/plans/email-strategy-2026-09-21.md) replaced
# the route: the kit connects Gmail with a Google app password and a free mail program,
# started when the reader asks their assistant "Connect Gmail for me". That needs no
# installer step at all, so this one is retired:
#
#   - An install or an update asks nothing about email. kb_offer_gmail stays, silent, for
#     any caller that still names it.
#   - `--only gmail` refreshes the kit's programs and recipes (the recipe connect-email is
#     how an assistant knows what "Connect Gmail for me" means), tells every assistant about
#     the mail tool, and then SAYS the old step is retired. It does not quietly start the new
#     one instead: somebody who typed it expected something else, and is told what changed.
#   - A Gmail connection somebody made the old way keeps working; the kit reads it.
#
# The three lines are the same on Windows (Show-KitGmailRetired in join.ps1); test.sh
# compares them.
# =============================================================================

# kb_offer_gmail <mission control>
# Retired: email is never offered during an install or an update. Kept so a caller that
# still names it gets silence rather than "command not found".
kb_offer_gmail() { return 0; }

# kb_gmail_retired
# Printed whether or not somebody is at the keyboard: an unattended run says it too.
kb_gmail_retired() {
  echo ""
  echo "The Gmail step that registered your own Google app is retired, and nothing was changed."
  echo "Email stays optional. When you want your mission control to read your Gmail and save drafts, ask your"
  echo "assistant: Connect Gmail for me. How it works: https://godspeedmissioncontrol.com/guide/email"
}

# kb_only_gmail <mission control> [<tools-repo>]
kb_only_gmail() {
  local godspeed="${1:-}" repo="${2:-}"
  [ -n "$godspeed" ] || return 1
  say "Refreshing the mail tool for the mission control at $godspeed"
  kb_install_godspeed_tools "$godspeed" "$repo"
  if [ -n "$repo" ]; then
    kb_copy_starter_godspeed "${godspeed}" "${repo}" "${KB_STARTER_PATH:-starter-godspeed}" >/dev/null 2>&1 || true
  fi
  kb_wire_mail "$godspeed"
  kb_gmail_retired
  return 0
}

# =============================================================================
# THE NOTEBOOK AND THE COPY OF YOUR GODSPEED ARE TWO CHOICES, NOT ONE (2026-09-21)
#
# Two readers who had never seen the book were given the Menerio chapter cold, and both
# refused to connect. Their reason was the same: connecting quietly started copying the
# whole mission control into an online account, and their mission controls hold client notes and patient notes.
# They were right. "Let my assistant keep notes online" and "put a copy of every file I
# own online" are different decisions, and the installer had made the second one for
# them under the name of the first.
#
# So the copy is its own question, asked after the notebook is connected, and its answer
# is no unless the reader says yes. The answer is a fact about ONE computer, so it lives
# in ~/.godspeed/device.env beside GODSPEED_DIR, as GODSPEED_NOTEBOOK_MIRROR=1 or =0. The kit's hourly
# runner reads that line, and neither sends nor fetches anything unless it says 1.
#
# A NO MEANS NOTHING MOVES, IN EITHER DIRECTION (second round of readers, 2026-09-21).
# The first version of this kept bringing the reader's people and facts DOWN into world/
# after a no, on the grounds that coming down sends nothing anywhere. The readers did not
# see it that way, and they were right again: "no" to a background copy means no
# background traffic with that account at all. The runner's DOWN half follows the same
# line as its UP half.
#
# THE JOB IS STILL INSTALLED ON A NO, because copying is not all it does: it keeps the
# folder fresh from its own repository and hands a replaced key to Hermes. After a no it
# is never described as Menerio copying, because it is not.
#
# The Windows twins are Get-KitNotebookMirror, Set-KitNotebookMirror,
# Test-KitNotebookRunnerAsks, Select-KitNotebookMirror and Request-KitPassphrase.
# =============================================================================

# kb_device_env_set <NAME> <value>
# One line in ~/.godspeed/device.env: replaced when it is there, added when it is not, every
# other line kept, the file made when there is none.
kb_device_env_set() {
  local name="${1:-}" value="${2:-}" f="$HOME/.godspeed/device.env" tmp
  [ -n "$name" ] || return 1
  mkdir -p "$HOME/.godspeed"
  if [ -f "$f" ] && grep -q "^[[:space:]]*$name=" "$f" 2>/dev/null; then
    tmp="$f.tmp.$$"
    sed "s|^[[:space:]]*$name=.*|$name=$value|" "$f" > "$tmp" && mv "$tmp" "$f"
  else
    printf '%s=%s\n' "$name" "$value" >> "$f"
  fi
}

# kb_device_env_get <NAME> -> the value of its last line in ~/.godspeed/device.env, or nothing
kb_device_env_get() {
  sed -n "s/^[[:space:]]*$1=//p" "$HOME/.godspeed/device.env" 2>/dev/null | tail -1 | tr -d ' \r'
}

# kb_notebook_mirror -> 1 | 0 | (nothing: this computer has never been asked)
kb_notebook_mirror() {
  local v
  v="$(sed -n 's/^[[:space:]]*GODSPEED_NOTEBOOK_MIRROR=//p' "$HOME/.godspeed/device.env" 2>/dev/null | tail -1 | tr -d ' \r')"
  case "$v" in 1|0) printf '%s' "$v" ;; esac
}

# kb_notebook_runner_asks
# Does the notebook job on this computer read GODSPEED_NOTEBOOK_MIRROR before it sends
# anything? A copy of the kit from before 2026-09-21 does not: its job copies the mission control
# up every hour whatever device.env says. A "no" that the job ignores is worse than no
# question at all, so kb_install_notebook_sync refuses to schedule such a job on a no.
kb_notebook_runner_asks() {
  grep -q 'GODSPEED_NOTEBOOK_MIRROR' "$HOME/.local/bin/mc-notebook-sync" 2>/dev/null
}

# kb_notebook_job_is_here
# Is the hourly notebook job already in this account's schedule?
kb_notebook_job_is_here() {
  local cron="${KB_CRONTAB:-crontab}"
  command -v "$cron" >/dev/null 2>&1 || return 1
  case "$("$cron" -l 2>/dev/null || true)" in *mc-notebook-sync*) return 0 ;; esac
  return 1
}

# kb_choose_notebook_mirror <mission control>
# The second question. Asked once for each computer, after the notebook is connected.
#
#   KB_NOTEBOOK_MIRROR=yes|no   answers it without asking, and always wins
#   a line already in device.env  is the answer, and nobody is asked again,
#                                 EXCEPT under --only menerio, which asks again with the
#                                 old answer as the default, so a mind can be changed
#   the hourly job already here, and no line
#                                 this computer WAS copying, since before there was a
#                                 question. It is written down as 1 and one line says
#                                 so: turning a reader's search off without a word, on
#                                 an update, would be its own kind of surprise
#   no keyboard and no answer     no, and nothing is written, so the question is still
#                                 there to be asked on the day somebody is
kb_choose_notebook_mirror() {
  local godspeed="${1:-}" cur default="n" answer=""
  [ "$(kb_notebook_state "$godspeed")" = "connected" ] || return 0
  cur="$(kb_notebook_mirror)"

  case "${KB_NOTEBOOK_MIRROR:-}" in
    [Yy]*|1) answer=1 ;;
    [Nn]*|0) answer=0 ;;
  esac
  if [ -z "$answer" ]; then
    if [ -n "$cur" ] && [ "${KB_ONLY_MENERIO:-0}" != "1" ]; then return 0; fi
    if [ -z "$cur" ] && kb_notebook_job_is_here; then
      kb_device_env_set GODSPEED_NOTEBOOK_MIRROR 1
      log "notebook: this computer was already copying your mission control's files to Menerio for search, so that stays on. To turn it off, run the Menerio step again."
      return 0
    fi
    have_tty || return 0
    [ "$cur" = "1" ] && default="y"
    # THE SAME WORDS AS THE WINDOWS TWIN, line for line. test.sh compares the two.
    kb_tell ""
    kb_tell "One more choice. Menerio can keep a copy of your mission control's text files, so your assistant"
    kb_tell "can search them by meaning and not only by exact word. The copy holds everything in"
    kb_tell "your mission control except dev/ and your locked keys. In return, the people and facts Menerio"
    kb_tell "holds for you are copied into your mission control's world/ folder as a safety copy. Say yes only"
    kb_tell "if you are happy for your mission control's files to be in your Menerio account. Your notebook"
    kb_tell "works either way."
    if ask_yes "Copy your mission control's files to Menerio for search?" "$default"; then answer=1; else answer=0; fi
  fi

  kb_device_env_set GODSPEED_NOTEBOOK_MIRROR "$answer"
  if [ "$answer" = "1" ]; then
    ok "notebook: your mission control's files are copied to Menerio when your mission control saves a version and once an hour. The people and facts Menerio holds for you come down into world/ once an hour. To stop both, run the Menerio step again and say no."
  else
    ok "notebook: nothing is copied in either direction. Your mission control's files stay on this computer, and nothing is sent to Menerio or fetched from it in the background. Your assistant still saves and finds notes there when you ask it to."
  fi
  return 0
}

# kb_offer_passphrase <mission control>
# The passphrase, only when it is wanted.
#
# WHY IT IS A QUESTION NOW. A first connect always ended in "Choose a passphrase", which
# locks this computer's key into the mission control folder so a SECOND computer can open it. A reader
# with one computer who only wanted a notebook was walked through a second secret, one
# chapter before the book itself calls that store optional. So it is asked, the answer is
# no unless they say yes, and a no is a finished state: the key is stored for this
# computer, kb_notebook_state answers "connected", and no later run warns about it.
#
#   KB_NOTEBOOK_PASSPHRASE=skip   no, without asking
#   KB_NOTEBOOK_PASSPHRASE=ask    yes, without asking: go straight to the passphrase
#
# With nobody at the keyboard the answer is no. It used to be a yellow warning on every
# one-line install, about a second computer most readers never have.
kb_offer_passphrase() {
  local godspeed="${1:-}" want=""
  [ -f "$godspeed/secrets/mc-key.age" ] && return 0
  [ -r "$(kb_godspeed_key_path)" ] || return 0
  case "${KB_NOTEBOOK_PASSPHRASE:-}" in
    skip) want=no ;;
    ask)  want=yes ;;
    *)    if have_tty; then
            # THE SAME WORDS AS THE WINDOWS TWIN, line for line. test.sh compares the two.
            kb_tell ""
            kb_tell "Will you use this mission control on a second computer one day? If yes, you choose a passphrase"
            kb_tell "now, and that passphrase is all you type there. If not, skip this. You can do it"
            kb_tell "later by running this step again."
            if ask_yes "Set a passphrase for a second computer now?" "n"; then want=yes; else want=no; fi
          else
            want=no
          fi ;;
  esac
  if [ "$want" = "yes" ]; then
    kb_seal_godspeed_key "$godspeed" || true
    return 0
  fi
  ok "notebook: your key is stored for this computer. For a second computer later, run the Menerio step again and set a passphrase then."
  return 0
}

# kb_install_notebook_sync <mission control>
# On save, plus an hourly job. Both are quiet and cost nothing when no notebook is
# connected, which is why they can be installed for every reader rather than only for
# the ones who connect one.
#
# WHAT THE JOB DOES DEPENDS ON THE READER'S ANSWER, and every line printed here has to be
# true for the answer they gave. It copies between the mission control and Menerio, in both
# directions, only when GODSPEED_NOTEBOOK_MIRROR=1. Without that it keeps the folder fresh from
# its repository and hands a replaced key to Hermes, and that is all. Before
# 2026-09-21 these lines said "your mission control now updates the notebook the moment you save a
# change" to everybody, which after a "no" is the exact sentence that lost two readers.
#
# AND A NO HAS TO BE A NO. A job from an older copy of the kit never reads the setting and
# copies the mission control up regardless. On anything but a yes, such a job is not scheduled, and
# one this installer scheduled earlier is taken out again, with a line that says so. The
# reader goes without the fresh folder until the kit is updated, which is a small loss
# and the honest one.
kb_install_notebook_sync() {
  local godspeed="${1:-}" cron cur runner hook what
  [ -n "$godspeed" ] || return 0
  runner="$HOME/.local/bin/mc-notebook-sync"
  [ -f "$runner" ] || return 0
  hook="$godspeed/.git/hooks/post-commit"
  cron="${KB_CRONTAB:-crontab}"

  if [ "$(kb_notebook_mirror)" = "1" ]; then
    what="a small job copies your mission control's files up to Menerio and brings your people and facts down into world/. It also keeps this folder fresh from its repository."
  else
    what="a small job keeps this folder fresh from its repository and hands a replaced key to Hermes. It copies nothing to Menerio and fetches nothing from it."
    if ! kb_notebook_runner_asks; then
      # Only what this installer wrote is taken out: its own hook, known by its first
      # comment line, and its own line in the schedule.
      if [ -f "$hook" ] && grep -q '(Teach It Once)' "$hook" 2>/dev/null && grep -q 'mc-notebook-sync' "$hook" 2>/dev/null; then
        rm -f "$hook"
      fi
      if ! kb_beside && command -v "$cron" >/dev/null 2>&1; then
        cur="$("$cron" -l 2>/dev/null || true)"
        case "$cur" in *mc-notebook-sync*)
          printf '%s\n' "$cur" | grep -v -e 'mc-notebook-sync' -e '# Keep your notebook current' -e '# The mission control job, for whatever changed' | "$cron" - 2>/dev/null || true ;;
        esac
      fi
      log "mission control job: the job in this copy of the kit always copies your mission control's files to Menerio, and you have not said yes to that. So it is not scheduled on this computer. Run this again after the kit is updated."
      return 0
    fi
  fi

  # Said once, before the two places it runs from, so neither of those lines has to repeat it.
  ok "mission control job: $what"

  # 1. On save. A saved change is the folder's own definition of "this is real", and it
  #    is what every routine in the book already ends with.
  if [ -d "$godspeed/.git" ]; then
    # Our own hook under a runner name the 2026-09-22 rename retired is ours to replace. It was
    # "left alone" as a stranger's, so on the server every save called a program that no longer
    # existed and nothing reached Menerio until it was found by hand (2026-09-23).
    if [ -f "$hook" ] && grep -q '(Teach It Once)' "$hook" 2>/dev/null        && grep -q 'notebook-sync' "$hook" 2>/dev/null && ! grep -q 'mc-notebook-sync' "$hook" 2>/dev/null; then
      rm -f "$hook"
    fi
    if [ -f "$hook" ] && ! grep -q 'mc-notebook-sync' "$hook" 2>/dev/null; then
      ok "mission control job: you already have a post-commit hook, so I left it alone. To run the job on save too, add this line to it: \"$runner\" >/dev/null 2>&1 &"
    elif [ ! -f "$hook" ]; then
      mkdir -p "$godspeed/.git/hooks"
      # Never blocks and never fails the save: a hook that breaks committing is worse
      # than no hook at all.
      {
        printf '#!/bin/sh\n'
        printf '# Run the mission control job the moment you save (Teach It Once).\n'
        printf '# Never blocks and never fails the save. It copies to Menerio only if you said yes:\n'
        printf '# that is the line GODSPEED_NOTEBOOK_MIRROR in ~/.godspeed/device.env.\n'
        printf '"%s" >/dev/null 2>&1 &\n' "$runner"
        printf 'exit 0\n'
      } > "$hook"
      chmod +x "$hook" 2>/dev/null || true
      ok "mission control job: it now runs the moment you save a change"
    fi
  fi

  # 2. The hourly job. A mission control sitting beside another one stops here: the hook above
  #    is inside this folder and is its own, but the cron line is one line for the whole
  #    account.
  if kb_beside; then
    ok "mission control job: left the hourly job where it is. This mission control sits beside the one this computer works from."
    return 0
  fi

  # 2. The hourly job, for whatever happened while the computer was asleep. Hourly
  #    rather than at a fixed hour, because a fixed time in the small hours is right for
  #    a server and wrong for a laptop, which is shut.
  command -v "$cron" >/dev/null 2>&1 || return 0
  cur="$("$cron" -l 2>/dev/null || true)"
  case "$cur" in *mc-notebook-sync*) ok "mission control job: it already runs once an hour on this computer"; return 0 ;; esac
  if { [ -n "$cur" ] && printf '%s\n' "$cur"
       printf '%s\n' "# The mission control job, for whatever changed while this computer was asleep (Teach It Once)."
       printf '37 * * * * "%s" >> "%s/.godspeed/notebook-sync.log" 2>&1\n' "$runner" "$HOME"
     } | "$cron" - 2>/dev/null; then
    ok "mission control job: it also runs once an hour, for what changed while this computer was asleep"
  else
    warn "mission control job: I could not add the hourly job to this computer's schedule. The job still runs when you save a change."
  fi
}

# kb_has_notebook <mission control>
# Whether this computer has the Godspeed notebook (version 2), or is being given it by this very
# run. Installed, it lives inside the mission control, in .godspeed/integrated-runtime (the
# product's notebook/scripts/install-native-notebook.sh). On a first install it is not there yet:
# the product's install-godspeed.sh exports GODSPEED_PRODUCT_REF, runs setup-godspeed.sh, and
# only then installs the notebook. Neither is true on a version 1 server or a joined computer.
kb_has_notebook() {
  [ -n "${GODSPEED_PRODUCT_REF:-}" ] && return 0
  [ -n "${1:-}" ] && [ -d "$1/.godspeed/integrated-runtime" ]
}

# kb_connect_notebook <mission control>
# The whole credential step, as one moment in the install rather than a checklist.
# KB_NOTEBOOK_TOKEN answers the question without asking, for a one-line install.
# KB_NOTEBOOK=skip says no without being asked.
kb_connect_notebook() {
  local godspeed="${1:-}" state token
  [ -n "$godspeed" ] || return 0
  [ "${KB_NOTEBOOK:-}" = "skip" ] && return 0
  state="$(kb_notebook_state "$godspeed")"

  case "$state" in
    connected)
      ok "notebook: already connected on this computer"
      # A connected mission control with no passphrase is a finished state and is left in peace. Only
      # the reader who came back for the Menerio step is offered it again.
      if [ "${KB_ONLY_MENERIO:-0}" = "1" ]; then kb_offer_passphrase "$godspeed"; fi ;;
    sealed)
      kb_ensure_age || true
      kb_unseal_godspeed_key "$godspeed" || true ;;
    locked-out)
      warn "notebook: that folder already carries credentials, and this computer cannot open them. Nothing was changed. Copy ~/.godspeed/age-key.txt from the computer that can open it, or seal it there so a passphrase is enough here."
      return 0 ;;
    none)
      token="${KB_NOTEBOOK_TOKEN:-}"
      if [ -z "$token" ]; then
        # AN INSTALL OR AN UPDATE NO LONGER ASKS (18 October 2026). Version 2 brings its own
        # notebook, so asking to connect Menerio in the middle of an install asked a newcomer about a
        # second notebook they had never heard of. Menerio is offered once, plainly, as an import
        # into the notebook. Connecting it is still there for whoever asks for it by name: the
        # Menerio step (--only menerio), which sets KB_ONLY_MENERIO. The twin is Connect-KitNotebook.
        # ONLY WHERE THAT NOTEBOOK IS (28 October 2026). The line sends the person to a Settings
        # page of the version 2 notebook. A version 1 server (the product's server/install.sh and
        # its Docker image) and a computer joined with join.sh have no such notebook, and were
        # sent to a page that is not there (product pull request #88). There an install says nothing
        # about Menerio, and the Menerio step still connects it. kb_has_notebook says which is which.
        if [ "${KB_ONLY_MENERIO:-0}" != "1" ]; then
          if kb_has_notebook "$godspeed"; then
            ok "Menerio: kept notes in Menerio before? Bring them in whenever you like: in your notebook, Settings, Import from Menerio."
          fi
          return 0
        fi
        have_tty || return 0        # a one-line install stays a one-line install
        # THE SAME WORDS AS THE WINDOWS TWIN, line for line. They drifted once: this side
        # said Menerio from 2026-09-05 while Windows still asked about "a notebook", so
        # two readers of one book were offered two differently named things.
        kb_tell ""
        kb_tell "Menerio is optional. Godspeed Mission Control works on plain files without it."
        kb_tell "It is an online notebook. Connect it once, and every assistant that"
        kb_tell "opens this mission control can save notes there and find them again. Connecting sends none"
        kb_tell "of your mission control's files anywhere. Copying them for search is a second question, asked"
        kb_tell "after this one, and its answer is no unless you say yes."
        kb_tell "A free account is enough to try it: https://menerio.com/auth?tab=signup"
        ask_yes "Connect Menerio now?" "n" || { ok "Menerio: not connected, which is a complete way to own a mission control. Run this installer again whenever you change your mind."; return 0; }
        kb_tell "In Menerio: Settings, then API Keys, then Generate new API key. Leave every box ticked (that is the default)."
        token="$(ask_secret "Paste that key here")"
      fi
      [ -n "$token" ] || { ok "notebook: nothing pasted, so nothing was connected."; return 0; }
      kb_ensure_age || true       # the store below says what to do if this could not fetch it
      kb_store_notebook_token "$godspeed" "$token" || return 0
      kb_offer_passphrase "$godspeed" ;;
  esac

  kb_seed_expiry_record "$godspeed"
  kb_seed_due_folder "$godspeed"
  kb_persist_notebook_env "$godspeed"
  # AFTER the key is stored and exposed, because it reads that key. It runs on every
  # road into this function: a key pasted a moment ago, a mission control that was connected already,
  # and a second computer that has just typed its passphrase. So a re-run of the installer
  # is also how an assistant installed later gets the connection.
  kb_connect_assistants "$godspeed"
  # The second choice, and only then the job that acts on it. In this order on purpose:
  # the job's lines say what it will do on THIS computer, so the answer has to exist
  # first, and a mission control whose copy was never agreed to is never scheduled as if it had been.
  kb_choose_notebook_mirror "$godspeed"
  kb_install_notebook_sync "$godspeed"
  return 0
}

# kb_only_menerio <mission control> [<tools-repo>]
# Just the Menerio step, for the reader who said no on the day and changed their mind.
#
# WHY IT EXISTS. "Run this installer again whenever you change your mind" was the only way
# back in, and the installer is long: it pulls the mission control, re-checks Git and Node,
# re-links the memory, re-points Hermes, re-tests the safety rules. All of that is safe to
# repeat and none of it is what the reader came back for. `--only menerio` on either front
# door lands here and does the one thing.
#
# What it runs, and nothing else: the kit's programs (because the connecting, the hourly
# catch-up and the credential line in the shell start-up are all programs from the kit,
# and a mission control made before they shipped has none of them), then the same connect step the
# full installer runs. That step fetches `age` when it needs it, asks the question, stores
# the key, exposes it, installs the catch-up, and connects every assistant.
#
# KB_NOTEBOOK=skip is ignored here on purpose. It means "do not ask me during an
# install", and somebody who typed --only menerio has asked to be asked.
#
# On a mission control that is already connected it asks nothing and runs the connecting again, which
# is how an assistant installed last week gets the connection today.
#
# A KEY MENERIO REFUSES HAD NO WAY OUT. Found on the first run with the real connect
# program, 2026-09-20: a connected mission control is never asked for a key again, on any road, so a
# reader whose key was copied with a piece missing, or revoked, was told about the problem
# and had no way to put another key in. So when the check reports a problem and somebody
# is at the keyboard, the single step offers to store a new one, with "no" as the answer.
# It offers, because the problem may be the network or one assistant's settings and only
# the reader can tell. kb_store_notebook_token replaces the one line and keeps every other
# credential, and the passphrase still opens the folder, because the computer's key did
# not change.
kb_only_menerio() {
  local godspeed="${1:-}" repo="${2:-}" token=""
  [ -n "$godspeed" ] || return 1
  say "Connecting Menerio to the mission control at $godspeed"
  kb_install_godspeed_tools "$godspeed" "$repo"
  # The recipes the kit ships are part of what the reader came back for. "Make a note" is
  # the recipe keep-a-note, and a mission control made before it shipped has no such folder: the first
  # real run without it saved the note loose and answered "Noted." The starter copy never
  # writes over anything the mission control already has, so this only ever adds what is missing.
  if [ -n "$repo" ]; then
    kb_copy_starter_godspeed "$godspeed" "$repo" "${KB_STARTER_PATH:-starter-godspeed}" >/dev/null 2>&1 || true
  fi
  KB_MENERIO_PROBLEM=0
  # KB_ONLY_MENERIO is how the two questions know a reader came back on purpose: the copy
  # of the mission control is asked about again with the old answer as the default, and a mission control with no
  # passphrase is offered one again. A full install asks each of them once and no more.
  KB_NOTEBOOK="" KB_ONLY_MENERIO=1 kb_connect_notebook "$godspeed"
  if [ "$(kb_notebook_state "$godspeed"):${KB_MENERIO_PROBLEM:-0}" = "connected:1" ] && have_tty; then
    kb_tell ""
    kb_tell "If the problem above is the key, you can store a new one now. It replaces the old one."
    if ask_yes "Store a new Menerio key?" "n"; then
      kb_tell "In Menerio: Settings, then API Keys, then Generate new API key. Leave every box ticked (that is the default)."
      token="$(ask_secret "Paste that key here")"
      if [ -n "$token" ] && kb_store_notebook_token "$godspeed" "$token"; then
        kb_connect_assistants "$godspeed"
      fi
    fi
  fi
  case "$(kb_notebook_state "$godspeed"):${KB_MENERIO_PROBLEM:-0}" in
    connected:1) log "Menerio: your key is stored, and the check above found a problem. Nothing else on this computer was changed." ;;
    connected:*) ok "Menerio: connected. Open a new terminal, or start your assistant again, and it is there." ;;
    *)         log "Menerio: not connected. Nothing else on this computer was changed." ;;
  esac
  return 0
}

# kb_persist_notebook_env <mission control>
# Put the notebook credential into this computer's environment at shell start-up.
#
# .mcp.json NAMES the credential (${MENERIO_API_KEY}) instead of carrying it, which is
# what makes that file safe to keep in the folder. Something has to supply the value, and
# a line in your shell start-up is the one place that reaches every program you launch
# from a terminal. The line reads the locked store each time, so the value itself is never
# written to a second place on disk.
kb_persist_notebook_env() {
  local godspeed="${1:-}" line rc
  [ -n "$godspeed" ] || return 0
  [ -f "$HOME/.local/bin/mc-notebook-env" ] || return 0
  line='[ -f "$HOME/.local/bin/mc-notebook-env" ] && eval "$(sh "$HOME/.local/bin/mc-notebook-env")"   # Teach It Once: your notebook credential'
  for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    [ -f "$rc" ] || continue
    grep -q 'mc-notebook-env' "$rc" 2>/dev/null && continue
    printf '\n%s\n' "$line" >> "$rc"
    ok "notebook: new terminals on this computer will know your notebook credential ($rc)"
  done
}

# No install count (27 October 2026). From 30 September the installers ended with one opt-in
# question, whether the computer may report that the install worked. It brought nothing, and the
# maintainer took it out: no installer asks it or sends anything. The website still counts the
# installer downloads. Old device.env lines (GODSPEED_INSTALL_COUNT, GODSPEED_INSTALL_ID,
# GODSPEED_INSTALL_COUNT_SENT) are read by nothing; DO_NOT_TRACK has nothing left to stop.

# =============================================================================
# YOUR COMPUTER LENDS ITS BROWSER (computer use layer 2, decision D-285 of the maintainer's own mission control).
#
# One question, default no: "Let your assistant use a browser on this computer?" A yes puts the
# helper (computer/ in the kit) into the computer's own app-data folder, pairs it with the
# connection code the assistant sends ("connect my computer"), starts it at login, and gives it
# switches: the godspeed-browser command everywhere, and on a Mac small apps in Applications >
# Godspeed Mission Control (Connect, Pause, Resume, Pages, Stop lending). The helper opens
# Godspeed Chrome (or Edge) with a profile of its own and connects OUT to the server: no port
# opens on this computer. Asked only on a computer with a screen, never on a server.
#
# Twins of Connect-KitComputer and friends in join.ps1. Change one, change the other, and add the
# case to BOTH test.sh and windows/test-windows.ps1.
# =============================================================================

kb_computer_os() { printf '%s' "${KB_COMPUTER_OS:-$(uname -s 2>/dev/null | tr 'A-Z' 'a-z')}"; }

kb_computer_home() {
  if [ -n "${KB_COMPUTER_HOME:-}" ]; then printf '%s' "$KB_COMPUTER_HOME"; return 0; fi
  case "$(kb_computer_os)" in
    darwin) printf '%s' "$HOME/Library/Application Support/Godspeed/computer" ;;
    *)      printf '%s' "${XDG_DATA_HOME:-$HOME/.local/share}/godspeed/computer" ;;
  esac
}

kb_computer_node() {
  if [ -n "${KB_COMPUTER_NODE:-}" ]; then printf '%s' "$KB_COMPUTER_NODE"; return 0; fi
  command -v node 2>/dev/null
}

# A connection code from the assistant: one line starting godspeed1. Spaces, line breaks and
# quotes copied around it do not matter; the helper reads it the same way.
kb_computer_code_ok() { printf '%s' "${1:-}" | tr -d ' \t\r\n"'"'"'`' | grep -qE 'godspeed1\.[A-Za-z0-9_-]{20,}'; }

kb_computer_paired() { [ -f "$(kb_computer_home)/server.json" ]; }

# A computer with a screen of its own: a Mac, or Linux with a desktop session. Never a server and
# never a container, where there is nobody to log in to a browser window.
kb_computer_desktop() {
  [ -n "${KB_CONTAINER:-}" ] && return 1
  case "$(kb_computer_os)" in
    darwin) return 0 ;;
    linux)  [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] ;;
    *)      return 1 ;;
  esac
}

# The helper's files, from the kit's computer/ folder (its tests left out), into <home>/app, and
# the godspeed-browser command. Prints the app folder.
kb_install_computer_helper() {
  local repo="${1:-}" node tmp app f bindir
  node="$(kb_computer_node)"
  if [ -z "$node" ]; then
    warn "your assistant's browser: Node.js is missing on this computer, so the helper cannot run. Run this installer again once Node.js is here."
    return 1
  fi
  [ -n "$repo" ] || repo="$(kb_device_env_get GODSPEED_TOOLS_REPO 2>/dev/null)"
  [ -n "$repo" ] || return 1
  tmp="$(mktemp -d 2>/dev/null)" || return 1
  if ! git clone --depth 1 --quiet "$repo" "$tmp/kit" >/dev/null 2>&1 || [ ! -f "$tmp/kit/computer/helper.js" ]; then
    warn "your assistant's browser: I could not fetch the helper from $repo. Check this computer can reach the internet and run this again."
    rm -rf "$tmp"; return 1
  fi
  app="$(kb_computer_home)/app"
  # A helper that is running holds the old files: stop it, so the new one starts in its place.
  if [ -f "$(kb_computer_home)/run.lock" ]; then
    f="$(sed -n 's/.*"pid": *\([0-9][0-9]*\).*/\1/p' "$(kb_computer_home)/run.lock" | head -1)"
    [ -n "$f" ] && kill "$f" 2>/dev/null
  fi
  rm -rf "$app"; mkdir -p "$app"
  for f in "$tmp/kit/computer"/* "$tmp/kit/computer"/.[!.]*; do
    [ -e "$f" ] || continue
    [ "$(basename "$f")" = test ] && continue
    cp -R "$f" "$app/"
  done
  rm -rf "$tmp"
  bindir="$HOME/.local/bin"
  mkdir -p "$bindir"
  printf '#!/bin/sh\n# Your assistant'"'"'s browser on this computer: godspeed-browser connect|pause|resume|pages|status|off\nexec "%s" "%s/helper.js" "$@"\n' "$node" "$app" > "$bindir/godspeed-browser"
  chmod 755 "$bindir/godspeed-browser"
  printf '%s' "$app"
}

kb_computer_label() { printf '%s' "com.godspeedmissioncontrol.computer"; }

# Starts the helper at every login: a LaunchAgent on a Mac (restarted if it ever stops), an
# autostart entry on a Linux desktop.
kb_computer_register_login() {
  local app="$1" node agents plist autostart
  node="$(kb_computer_node)"
  case "$(kb_computer_os)" in
    darwin)
      agents="${KB_COMPUTER_LAUNCHAGENTS:-$HOME/Library/LaunchAgents}"
      mkdir -p "$agents"
      plist="$agents/$(kb_computer_label).plist"
      cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$(kb_computer_label)</string>
  <key>ProgramArguments</key>
  <array><string>$node</string><string>$app/helper.js</string><string>run</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
</dict>
</plist>
PLIST
      "${KB_LAUNCHCTL:-launchctl}" bootout "gui/$(id -u)/$(kb_computer_label)" >/dev/null 2>&1 || true
      "${KB_LAUNCHCTL:-launchctl}" bootstrap "gui/$(id -u)" "$plist" >/dev/null 2>&1 \
        || "${KB_LAUNCHCTL:-launchctl}" load -w "$plist" >/dev/null 2>&1 || true
      ;;
    *)
      autostart="${KB_COMPUTER_AUTOSTART:-${XDG_CONFIG_HOME:-$HOME/.config}/autostart}"
      mkdir -p "$autostart"
      printf '[Desktop Entry]\nType=Application\nName=Godspeed: your assistant'"'"'s browser\nExec="%s" "%s/helper.js" run\nNoDisplay=true\nX-GNOME-Autostart-enabled=true\n' \
        "$node" "$app" > "$autostart/godspeed-computer.desktop"
      ;;
  esac
}

# On a Mac, the switches as small apps in Applications > Godspeed Mission Control. Each shows the
# helper's own sentence; Connect asks for the code.
kb_computer_menu() {
  local app="$1" node apps name act script
  [ "$(kb_computer_os)" = darwin ] || return 0
  node="$(kb_computer_node)"
  apps="${KB_COMPUTER_APPS:-$HOME/Applications/Godspeed Mission Control}"
  mkdir -p "$apps"
  for pair in "Connect my assistant's browser|connect" "Pause my assistant's browser|pause" \
              "Resume my assistant's browser|resume" "Pages my assistant opened|pages" \
              "Stop lending this computer's browser|off"; do
    name="${pair%|*}"; act="${pair#*|}"
    if [ "$act" = connect ]; then
      script="set c to text returned of (display dialog \"Paste the connection code from your assistant. No code yet? Write to your assistant in Telegram: connect my computer\" default answer \"\" with title \"Godspeed Mission Control\")
set r to do shell script quoted form of \"$node\" & \" \" & quoted form of \"$app/helper.js\" & \" pair \" & quoted form of c & \" 2>&1; launchctl kickstart -k gui/\$(id -u)/$(kb_computer_label) >/dev/null 2>&1; true\"
display dialog r buttons {\"OK\"} default button 1 with title \"Godspeed Mission Control\""
    else
      script="set r to do shell script quoted form of \"$node\" & \" \" & quoted form of \"$app/helper.js\" & \" $act 2>&1; true\"
display dialog r buttons {\"OK\"} default button 1 with title \"Godspeed Mission Control\""
    fi
    rm -rf "$apps/$name.app"
    printf '%s\n' "$script" | "${KB_OSACOMPILE:-osacompile}" -o "$apps/$name.app" >/dev/null 2>&1 || true
  done
}

kb_computer_start() {
  local app="$1" node
  [ -n "${KB_COMPUTER_NO_START:-}" ] && return 0
  node="$(kb_computer_node)"
  case "$(kb_computer_os)" in
    darwin) "${KB_LAUNCHCTL:-launchctl}" kickstart -k "gui/$(id -u)/$(kb_computer_label)" >/dev/null 2>&1 || true ;;
    *)      nohup "$node" "$app/helper.js" run >/dev/null 2>&1 & ;;
  esac
}

# The answer: yes with a code, no, or empty (not asked: an update, or a computer with no screen).
# Sets KB_COMPUTER_RESULT to connected, installed (yes, but no pairing yet), refreshed (already
# paired: brought up to date) or skipped.
kb_wire_computer() {
  local answer code repo app node out rc
  answer="$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z' | tr -d ' ')"
  code="$(printf '%s' "${2:-}" | tr -d ' \t\r\n"'"'"'`')"
  repo="${3:-}"
  KB_COMPUTER_RESULT=skipped
  if [ "$answer" != yes ]; then
    if [ -z "$answer" ] && kb_computer_paired; then
      app="$(kb_install_computer_helper "$repo")" || return 0
      kb_computer_register_login "$app"; kb_computer_menu "$app"; kb_computer_start "$app"
      ok "your assistant's browser: the helper on this computer is up to date"
      KB_COMPUTER_RESULT=refreshed
    fi
    return 0
  fi
  say "Your assistant's browser on this computer"
  app="$(kb_install_computer_helper "$repo")" || return 0
  kb_computer_menu "$app"
  KB_COMPUTER_RESULT=installed
  if ! kb_computer_code_ok "$code"; then
    warn "your assistant's browser: no connection code was given. Ask your assistant in Telegram: connect my computer, then run: godspeed-browser connect"
    return 0
  fi
  node="$(kb_computer_node)"
  out="$("$node" "$app/helper.js" pair "$code" --name "$(hostname 2>/dev/null || echo computer)" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "your assistant's browser: $out Then ask your assistant for a new code and run: godspeed-browser connect"
    return 0
  fi
  kb_computer_register_login "$app"
  kb_computer_start "$app"
  ok "your assistant's browser: paired. Your assistant can now use Godspeed Chrome on this computer for the sites you log into there. Pause it with: godspeed-browser pause"
  KB_COMPUTER_RESULT=connected
}

# Stop lending this computer's browser and remove the helper. Godspeed Chrome's profile, with the
# logins in it, goes too unless the first argument is keep-profile.
kb_computer_remove() {
  local keep="${1:-}" home node
  home="$(kb_computer_home)"
  node="$(kb_computer_node)"
  if [ -n "$node" ] && [ -f "$home/app/helper.js" ]; then
    if [ "$keep" = keep-profile ]; then "$node" "$home/app/helper.js" uninstall --keep-profile >/dev/null 2>&1
    else "$node" "$home/app/helper.js" uninstall >/dev/null 2>&1; fi
  fi
  case "$(kb_computer_os)" in
    darwin)
      "${KB_LAUNCHCTL:-launchctl}" bootout "gui/$(id -u)/$(kb_computer_label)" >/dev/null 2>&1 || true
      rm -f "${KB_COMPUTER_LAUNCHAGENTS:-$HOME/Library/LaunchAgents}/$(kb_computer_label).plist"
      rm -rf "${KB_COMPUTER_APPS:-$HOME/Applications/Godspeed Mission Control}"/*"assistant's browser.app" \
             "${KB_COMPUTER_APPS:-$HOME/Applications/Godspeed Mission Control}/Pages my assistant opened.app" \
             "${KB_COMPUTER_APPS:-$HOME/Applications/Godspeed Mission Control}/Stop lending this computer's browser.app"
      ;;
    *) rm -f "${KB_COMPUTER_AUTOSTART:-${XDG_CONFIG_HOME:-$HOME/.config}/autostart}/godspeed-computer.desktop" ;;
  esac
  rm -f "$HOME/.local/bin/godspeed-browser"
  rm -rf "$home/app"
  [ "$keep" = keep-profile ] || rm -rf "$home"
  return 0
}
