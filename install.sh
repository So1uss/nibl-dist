#!/bin/bash
# Nibl installer — downloads the ready-made app (no source code) and sets it up.
#   curl -fsSL https://raw.githubusercontent.com/So1uss/nibl-dist/main/install.sh | bash
#   … | bash -s -- --uninstall
#   … | bash -s -- --fresh       (remove every old Nibl, then install the current one)
# Options (environment): NIBL_REPO=owner/name   NIBL_ZIP=/path/or/url.zip (for testing)
#   NIBL_APP="Nibl Dev.app"  with NIBL_ZIP: install the Nibl Dev test copy instead of Nibl
set -euo pipefail

REPO="${NIBL_REPO:-So1uss/nibl-dist}"
APP_NAME="${NIBL_APP:-Nibl Dev.app}"   # since 0.5.0 everyone runs Nibl Dev (it updates itself); NIBL_APP=Nibl.app for the old app
say()  { printf '\033[38;2;94;230;223m▌\033[0m %s\n' "$*"; }
fail() { printf '\033[38;2;255;107;139m✖ %s\033[0m\n' "$*" >&2; exit 1; }

target_dir() {
  if [ -n "${NIBL_DEST:-}" ]; then mkdir -p "$NIBL_DEST"; echo "$NIBL_DEST"; return; fi
  if [ -w /Applications ]; then echo /Applications; else mkdir -p "$HOME/Applications"; echo "$HOME/Applications"; fi
}

uninstall() {
  say "Removing Nibl…"
  pkill -x Nibl 2>/dev/null || true
  for d in /Applications "$HOME/Applications"; do rm -rf "$d/Nibl.app" "$d/Nibl Dev.app"; done
  local term="$HOME/.nibl/term"

  # Shell theme: the rc files go back to how they were, Terminal.app to its old profile
  [ -x "$term/bin/nibl" ] && bash "$term/bin/nibl" uninstall --quiet >/dev/null 2>&1 || true

  # The Claude Code mod, if the app installed it (a copy from anywhere else stays)
  for d in "$HOME/.claude" "$HOME/.claude-personal"; do
    [ -f "$d/settings.json" ] && grep -q "\"$term\"" "$d/settings.json" || continue
    if command -v claude >/dev/null; then
      CLAUDE_CONFIG_DIR="$d" claude plugin uninstall nibl@nibl >/dev/null 2>&1 || true
      CLAUDE_CONFIG_DIR="$d" claude plugin marketplace remove nibl >/dev/null 2>&1 || true
    fi
  done

  # Settings files: drop Nibl's agent hooks, the mod's entries, and put back the
  # status line and Claude Code theme Nibl replaced; keep everything else
  for f in "$HOME/.claude/settings.json" "$HOME/.claude-personal/settings.json" "$HOME/.codex/hooks.json"; do
    [ -f "$f" ] || continue
    /usr/bin/osascript -l JavaScript - "$f" "$term" <<'JS' >/dev/null 2>&1 || true
function run(argv) {
  ObjC.import('Foundation');
  const [path, term] = argv;
  const read = p => { const t = $.NSString.stringWithContentsOfFileEncodingError(p, $.NSUTF8StringEncoding, null); return t.isNil() ? null : t.js; };
  const text = read(path);
  if (text === null) return;
  const j = JSON.parse(text);
  let changed = false;

  const h = j.hooks || {};
  if (JSON.stringify(h).includes('nibl-hook')) {
    for (const ev of Object.keys(h)) {
      h[ev] = h[ev].map(e => ({ ...e, hooks: (e.hooks || []).filter(x => !String(x.command || '').includes('nibl-hook')) }))
                   .filter(e => e.hooks.length);
      if (!h[ev].length) delete h[ev];
    }
    if (Object.keys(h).length) j.hooks = h; else delete j.hooks;
    changed = true;
  }

  const m = j.extraKnownMarketplaces && j.extraKnownMarketplaces.nibl;
  if (m && m.source && m.source.path === term) {
    delete j.extraKnownMarketplaces.nibl;
    if (!Object.keys(j.extraKnownMarketplaces).length) delete j.extraKnownMarketplaces;
    if (j.enabledPlugins) delete j.enabledPlugins['nibl@nibl'];
    changed = true;
  }

  if (j.statusLine && String(j.statusLine.command || '').includes('/.nibl/term/statusline.sh')) {
    const prev = read(term + '/state/prev-statusline.json');
    if (prev) j.statusLine = JSON.parse(prev); else delete j.statusLine;
    changed = true;
  }

  if (j.theme === 'custom:nibl') {
    const prev = read(term + '/state/prev-theme');
    if (prev) j.theme = prev; else delete j.theme;
    changed = true;
  }

  if (!changed) return;   // nothing of Nibl's: leave the file as it is
  $(JSON.stringify(j, null, 2) + '\n').writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
}
JS
  done
  for d in "$HOME/.claude" "$HOME/.claude-personal"; do rm -f "$d/themes/nibl.json"; done

  rm -rf "$HOME/.nibl/app" "$term" "$HOME/.nibl/bin/nibl-term"
  rmdir "$HOME/.nibl/bin" 2>/dev/null || true
  defaults delete dev.nibl.app >/dev/null 2>&1 || true
  defaults delete dev.nibl.app.dev >/dev/null 2>&1 || true
  say "Nibl removed. Your notes stay in ~/.nibl/notes.md, the bar settings in ~/.config/nibl."
  [ "${NIBL_FRESH:-}" = 1 ] || exit 0
}

[ "${1:-}" = "--uninstall" ] && uninstall
# --fresh: remove every old Nibl (both apps, hooks, terminal kit, settings), then install the current one
if [ "${1:-}" = "--fresh" ]; then NIBL_FRESH=1; uninstall; fi

[ "$(uname)" = Darwin ] || fail "Nibl runs on macOS only."
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 15 ] || fail "Nibl needs macOS 15 or newer (you have $(sw_vers -productVersion))."
[ "$(uname -m)" = arm64 ] || fail "Nibl needs an Apple Silicon Mac."

tmp=$(mktemp -d) || fail "Couldn't create a temporary directory."
stage_root=
target=
backup=
transaction_active=0
had_old=0
cleanup() {
  local status=$? preserve_stage=0
  trap - EXIT INT TERM
  if [ "$status" -ne 0 ] && [ "$transaction_active" = 1 ]; then
    if [ "$had_old" = 1 ]; then
      if [ -e "$backup" ] || [ -L "$backup" ]; then
        rm -rf "$target"
        if ! mv "$backup" "$target"; then
          printf '✖ Could not restore the previous app; backup remains at %s\n' "$backup" >&2
          preserve_stage=1
        fi
      fi
    else
      rm -rf "$target"
    fi
  fi
  if [ -n "$stage_root" ] && [ "$preserve_stage" = 0 ]; then rm -rf "$stage_root"; fi
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [ -n "${NIBL_ZIP:-}" ]; then
  src="$NIBL_ZIP"
else
  say "Looking for the latest Nibl…"
  release_json="$tmp/release.json"
  curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" -o "$release_json" \
    || fail "Couldn't reach GitHub. Check your internet connection."
  if [ "$APP_NAME" = "Nibl Dev.app" ]; then asset_pattern='NiblDev-[^"/]+\.zip'; else asset_pattern='Nibl-[^"/]+\.zip'; fi
  src=$(grep -Eo '"browser_download_url": *"[^"]*/'"$asset_pattern"'"' "$release_json" \
        | sed -n '1s/.*"\(https[^"]*\)"/\1/p') || true
  [ -n "$src" ] || fail "No matching ZIP archive found in the latest release of $REPO."
fi
say "Downloading…"
case "$src" in
  http*) curl -fL --progress-bar "$src" -o "$tmp/nibl.zip" \
           || fail "Couldn't download the Nibl archive." ;;
  *) cp "$src" "$tmp/nibl.zip" || fail "Couldn't copy the Nibl archive." ;;
esac
[ -s "$tmp/nibl.zip" ] || fail "The downloaded archive is empty."
mkdir -p "$tmp/x"
ditto -x -k "$tmp/nibl.zip" "$tmp/x" || fail "The downloaded file isn't a valid ZIP archive."
app=$(find "$tmp/x" -maxdepth 3 -name "$APP_NAME" -type d -print | sed -n '1p')
[ -n "$app" ] || fail "The download doesn't contain $APP_NAME."

dest=$(target_dir)
say "Installing into ${dest}…"
[ -n "${NIBL_DEST:-}" ] || pkill -x Nibl 2>/dev/null || true
stage_root=$(mktemp -d "$dest/.nibl-install.XXXXXX") || fail "Couldn't prepare the installation directory."
target="$dest/$APP_NAME"
staged_app="$stage_root/$APP_NAME"
backup="$stage_root/previous.app"
ditto "$app" "$staged_app" || fail "Couldn't prepare $APP_NAME for installation."
[ -d "$staged_app" ] || fail "Couldn't prepare $APP_NAME for installation."

# Keep a same-volume backup until the replacement is fully in place. The EXIT
# handler restores it if any installation step fails or the process is stopped.
if [ -e "$target" ] || [ -L "$target" ]; then
  had_old=1
fi
transaction_active=1
if [ "$had_old" = 1 ]; then
  mv "$target" "$backup" || fail "Couldn't move the existing $APP_NAME aside."
fi
mv "$staged_app" "$target" || fail "Couldn't install the new $APP_NAME."
# Installed on purpose from the terminal: no "downloaded from the internet" block
xattr -dr com.apple.quarantine "$target" 2>/dev/null || true
transaction_active=0
rm -rf "$stage_root" || true

say "Starting Nibl — he'll show you around in the notch."
[ -n "${NIBL_NO_OPEN:-}" ] || open "$dest/$APP_NAME"
say "Done. To remove later: curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash -s -- --uninstall"
