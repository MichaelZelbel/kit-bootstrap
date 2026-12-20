#!/usr/bin/env bash
# =============================================================================
# publish-kit.sh — put a built kit in front of buyers, in one command.
#
#   bash publish-kit.sh <tarball> <gist-id> <install.sh>
#
# e.g.
#   bash publish-kit.sh dist/hermes-ops-kit-v1.0.7.tar.gz \
#        fec343846a03592daaa083bf061f5e36 dist/install.sh
#
# (An old fourth argument, the unlisted path segment of the former download
# server, is still accepted and ignored, so an old command line keeps working.)
#
# WHY THIS EXISTS
#
# Publishing a kit used to be four things done by hand: build the tarball,
# upload it, edit install.sh, and paste install.sh into a public gist. Every one
# of those is a copy, and copies drift. By 2026-08-06 all three kits had drifted
# somewhere:
#
#   - the Hermes reset script sent buyers to the OPENCLAW installer
#   - the Hermes install.sh in git was pinned to v1.0.4 while the gist and the
#     download were on v1.0.6, so the next release would have pasted the old
#     fingerprint back over a working gist and broken every buyer
#   - the OpenClaw install.sh in git named v1.10.16 with a fingerprint for a
#     tarball that existed nowhere; the live product was v1.10.15
#
# None of those were visible from inside the repo, because the repo was never
# the thing buyers touched. So this script does all four steps from one source
# of truth, and then CHECKS THE BUYER'S PATH: it downloads from the published
# URL and compares the fingerprint to what the published gist demands. If those
# two disagree, buyers are broken, and it says so and exits non-zero.
#
# WHERE THE TARBALLS GO: into the kit's own secret install gist, next to its
# install.sh. Nothing a customer touches lives on the maintainer's servers
# (R-055 / D-329). A secret gist serves a binary intact, but only git can put
# one there (`gh gist create` refuses binaries), so this script clones the gist,
# swaps the tarball, and pushes. KIT_URL is the gist's raw URL pinned to the
# revision that added the tarball, so a later release (which removes the old
# tarball from the gist's current files) never breaks a buyer on an older link.
#
# It is safe to run twice.
# =============================================================================

set -euo pipefail

# --check walks the buyer's path and changes NOTHING. Use it to answer "are my
# customers fine right now?" without cutting a release. Publishing repairs drift
# as a side effect, which is right for a release and useless as an alarm: on
# 2026-08-06 all three kits had drifted and nothing had noticed for weeks,
# because the only way to look was to publish.
#
#   bash publish-kit.sh --check <gist-id>
#
CHECK_ONLY=0
if [ "${1:-}" = "--check" ]; then
  CHECK_ONLY=1
  GIST_ID="${2:?usage: publish-kit.sh --check <gist-id>}"
fi

if [ "$CHECK_ONLY" -eq 0 ]; then
  TARBALL="${1:?usage: publish-kit.sh <tarball> <gist-id> <install.sh>}"
  GIST_ID="${2:?missing gist id}"
  INSTALL_SH="${3:?missing path to install.sh}"
  if [ -n "${4:-}" ]; then echo "note: the 4th argument is ignored (tarballs now live in the gist)." >&2; fi
fi

log()  { printf "\033[1;34m[publish]\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m[stop]\033[0m %s\n" "$*" >&2; exit 1; }
command -v gh >/dev/null || die "The GitHub CLI is needed to read the gist."

# The download URL of an installer, from either shape of the KIT_URL line.
installer_url() {
  sed -n -e 's/^KIT_URL="\${KIT_URL:-\([^"}]*\)}".*/\1/p' -e 's/^KIT_URL="\([^"$]*\)".*/\1/p' | head -n1
}

# The installer is the file named install.sh; failing that the one file that is
# not a tarball. The gist also holds the tarball, which can sort first, so
# "first file" would be wrong.
pick_installer() {
  local names n=0 pick="" f
  names="$(gh api "gists/$1" --jq '.files | keys[]')" || return 1
  if printf '%s\n' "$names" | grep -Fqx 'install.sh'; then echo install.sh; return 0; fi
  while IFS= read -r f; do
    case "$f" in *.tar.gz) ;; "") ;; *) n=$((n+1)); pick="$f" ;; esac
  done <<< "$names"
  [ "$n" -eq 1 ] || return 1
  echo "$pick"
}

# --- check mode: read the live state, touch nothing -------------------------
if [ "$CHECK_ONLY" -eq 1 ]; then
  GIST_FILE="$(pick_installer "$GIST_ID")" || die "Cannot tell which file in the gist is the installer."
  LIVE="$(gh api "gists/$GIST_ID" --jq ".files[\"$GIST_FILE\"].content")"
  LIVE_URL="$(printf '%s' "$LIVE" | installer_url)"
  LIVE_SHA="$(printf '%s' "$LIVE" | sed -n 's/^EXPECTED_SHA="\([a-f0-9]*\)".*/\1/p')"
  LIVE_VER="$(printf '%s' "$LIVE" | sed -n 's/^KIT_VERSION="\([^"]*\)".*/\1/p')"
  echo "  gist     : $GIST_ID ($GIST_FILE), version $LIVE_VER"
  echo "  demands  : ${LIVE_SHA:0:16}..."
  echo "  downloads: $LIVE_URL"
  [ -n "$LIVE_URL" ] || die "The published installer names no download URL."
  TMP="$(mktemp)"
  curl -fsSL -o "$TMP" "$LIVE_URL" 2>/dev/null || { rm -f "$TMP"; die "BUYERS BROKEN: that URL does not download."; }
  if ! file "$TMP" | grep -q 'gzip compressed'; then
    rm -f "$TMP"; die "BUYERS BROKEN: that URL serves something that is not a tarball (an interstitial page?)."
  fi
  GOT="$(sha256sum "$TMP" | awk '{print $1}')"; rm -f "$TMP"
  [ "$GOT" = "$LIVE_SHA" ] || die "BUYERS BROKEN: the download is $GOT but the installer demands $LIVE_SHA.
   Every install aborts with a security warning until these agree."
  log "Buyers are fine: the published installer and the published download agree."
  exit 0
fi

[ -f "$TARBALL" ]    || die "No tarball at $TARBALL"
[ -f "$INSTALL_SH" ] || die "No install.sh at $INSTALL_SH"

FILE="$(basename "$TARBALL")"
SHA="$(sha256sum "$TARBALL" | awk '{print $1}')"
GIST_FILE="$(pick_installer "$GIST_ID")" || die "Cannot tell which file in the gist is the installer."
OWNER="$(gh api "gists/$GIST_ID" --jq .owner.login)"
[ -n "$OWNER" ] && [ "$OWNER" != null ] || die "Could not read the gist's owner."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
GIT_AUTH=(-c "credential.helper=" -c "credential.helper=!gh auth git-credential")

log "Cloning gist $GIST_ID"
git "${GIT_AUTH[@]}" clone -q --depth 1 "https://gist.github.com/$GIST_ID.git" "$WORK/g" || die "Could not clone the gist."
git -C "$WORK/g" config user.name  "kit-publisher"
git -C "$WORK/g" config user.email "kit-publisher@users.noreply.github.com"
git -C "$WORK/g" config commit.gpgsign false

log "Adding $FILE ($(wc -c < "$TARBALL") bytes), removing older tarballs"
git -C "$WORK/g" rm -q --ignore-unmatch -- '*.tar.gz' >/dev/null
cp "$TARBALL" "$WORK/g/$FILE"
git -C "$WORK/g" add -- "$FILE"
git -C "$WORK/g" commit -q --allow-empty -m "Add $FILE"
git "${GIT_AUTH[@]}" -C "$WORK/g" push -q origin HEAD || die "Pushing the tarball to the gist failed."
REV="$(git -C "$WORK/g" rev-parse HEAD)"
URL="https://gist.githubusercontent.com/$OWNER/$GIST_ID/raw/$REV/$FILE"

log "Pointing $INSTALL_SH at it"
# Two shapes of the download line exist: plain KIT_URL="..." and an overridable
# default KIT_URL="${KIT_URL:-...}". Keep whichever the installer uses.
if grep -q '^KIT_URL="\${KIT_URL:-' "$INSTALL_SH"; then
  sed -i "s|^KIT_URL=.*|KIT_URL=\"\${KIT_URL:-$URL}\"|" "$INSTALL_SH"
else
  sed -i "s|^KIT_URL=.*|KIT_URL=\"$URL\"|"        "$INSTALL_SH"
fi
sed -i "s|^EXPECTED_SHA=.*|EXPECTED_SHA=\"$SHA\"|" "$INSTALL_SH"
bash -n "$INSTALL_SH" || die "install.sh no longer parses after the edit."
printf '%s *%s\n' "$SHA" "$FILE" > "$(dirname "$TARBALL")/${FILE%.tar.gz}.sha256"

log "Publishing install.sh to gist $GIST_ID"
cp "$INSTALL_SH" "$WORK/g/$GIST_FILE"
git -C "$WORK/g" add -- "$GIST_FILE"
if ! git -C "$WORK/g" diff --cached --quiet; then
  git -C "$WORK/g" commit -q -m "Point the installer at $FILE"
  git "${GIT_AUTH[@]}" -C "$WORK/g" push -q origin HEAD || die "Pushing install.sh to the gist failed."
fi

# ---------------------------------------------------------------------------
# The only check that means anything: walk the buyer's path.
# Everything above can succeed while the buyer is still broken.
# ---------------------------------------------------------------------------
log "Checking what a buyer actually gets"
LIVE="$(gh api "gists/$GIST_ID" --jq ".files[\"$GIST_FILE\"].content")"
LIVE_URL="$(printf '%s' "$LIVE" | installer_url)"
LIVE_SHA="$(printf '%s' "$LIVE" | sed -n 's/^EXPECTED_SHA="\([a-f0-9]*\)".*/\1/p')"

[ "$LIVE_URL" = "$URL" ] || die "The gist points at $LIVE_URL, not the file just uploaded."
[ "$LIVE_SHA" = "$SHA" ] || die "The gist expects $LIVE_SHA, but the file is $SHA."

TMP="$(mktemp)"
# a just-pushed raw URL can take a moment to be served
for _try in 1 2 3 4; do
  curl -fsSL -o "$TMP" "$LIVE_URL" && break
  [ "$_try" -lt 4 ] || { rm -f "$TMP"; die "The published URL does not download: $LIVE_URL"; }
  sleep 3
done
file "$TMP" | grep -q 'gzip compressed' || { rm -f "$TMP"; die "The published URL served something that is not a tarball."; }
GOT="$(sha256sum "$TMP" | awk '{print $1}')"
rm -f "$TMP"
[ "$GOT" = "$LIVE_SHA" ] || die "A buyer would download $GOT but the installer demands $LIVE_SHA."

log "Published and verified end to end."
echo
echo "  version fingerprint : $SHA"
echo "  download            : $URL"
echo "  buyers run          : curl -fsSL \"https://gist.githubusercontent.com/$OWNER/$GIST_ID/raw/$GIST_FILE\" | bash"
