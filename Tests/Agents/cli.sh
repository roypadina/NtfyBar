#!/bin/bash
set -euo pipefail

# Check isolation before starting the packaged program in either shell.
: "${NTFYBAR_HOME:?Set NTFYBAR_HOME to an existing directory inside the real temp folder}"
[[ -d "$NTFYBAR_HOME" ]] || exit 2
home="$(cd -P -- "$NTFYBAR_HOME" && pwd -P)"
temp="$(cd -P -- "$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)" && pwd -P)"
case "$home" in
    "$temp"/*|/private/tmp/*) ;;
    *) printf '%s\n' 'NTFYBAR_HOME must be inside the real temp folder.' >&2; exit 2 ;;
esac
app="${1:?Pass the absolute path to the packaged NtfyBar executable}"
[[ "$app" = /* && -x "$app" && "${app##*/}" = NtfyBar ]] || exit 2
fixture="$(/usr/bin/mktemp -d "$home/cli-check.XXXXXXXX")"
data="$fixture/data"
fake="$fixture/home"
marker="$fake/Library/Application Support/NtfyBar/config.json"
mkdir -p "$data" "${marker%/*}" "$fake/.config/ntfybar"
printf 'do not read or change\n' > "$marker"
printf 'do not read or change\n' > "$fake/.config/ntfybar/config.json"
ln -s "$app" "$fixture/ntfybar"

check_shell() {
    local shell="$1" rc
    run() {
        /usr/bin/env -i HOME="$fake" CFFIXED_USER_HOME="$fake" PATH=/usr/bin:/bin TMPDIR="$temp/" NTFYBAR_HOME="$data" \
            "$shell" -f -c 'exec "$@"' cli "$@"
    }

    run "$app" --help > "$fixture/out"
    /usr/bin/grep -F 'Usage: ntfybar' "$fixture/out"
    run "$app" --version > "$fixture/out"
    /usr/bin/grep -E '^[0-9]+\.[0-9]+\.[0-9]+' "$fixture/out"
    run "$app" status --json > "$fixture/out"
    /usr/bin/grep -F '"running": false' "$fixture/out"
    rc=0
    run "$app" plugins list --json > "$fixture/out" 2> "$fixture/err" || rc=$?
    [[ "$rc" = 3 && ! -s "$fixture/out" ]]
    /usr/bin/grep -F '"code":"not-running"' "$fixture/err"
    rc=0
    run "$app" topics show missing --json > "$fixture/out" 2> "$fixture/err" || rc=$?
    [[ "$rc" = 1 && ! -s "$fixture/out" ]]
    /usr/bin/grep -F '"error":' "$fixture/err"
    rc=0
    run "$app" status --bogus --json > "$fixture/out" 2> "$fixture/err" || rc=$?
    [[ "$rc" = 2 && ! -s "$fixture/out" ]]
    /usr/bin/grep -F '"code":"usage"' "$fixture/err"
    run "$fixture/ntfybar" > "$fixture/out"
    /usr/bin/grep -F 'Usage: ntfybar' "$fixture/out"
}

check_shell /bin/zsh
check_shell /bin/bash
[[ "$(/bin/cat "$marker")" = 'do not read or change' ]]
[[ "$(/bin/cat "$fake/.config/ntfybar/config.json")" = 'do not read or change' ]]
