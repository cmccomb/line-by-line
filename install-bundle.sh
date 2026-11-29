#!/bin/bash
# Read a generated archive on standard input and install its signed bundle.
set -euo pipefail
expected_version=${1:?Pass the version shown in Info.plist.}
install_dir="$HOME/Library/Screen Savers"
dest="$install_dir/Line by Line.saver"
mkdir -p "$install_dir"
stage=$(mktemp -d "$install_dir/.line-by-line.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
cat > "$stage/package.zip"
unzip -oq "$stage/package.zip" 'Line by Line.saver/*' -d "$stage"
bundle="$stage/Line by Line.saver"
plist="$bundle/Contents/Info.plist"
plist_value() {
    /usr/libexec/PlistBuddy -c "Print $1" "$2"
}
bundle_id=$(plist_value CFBundleIdentifier "$plist")
version=$(plist_value CFBundleShortVersionString "$plist")
[[ "$bundle_id" == 'com.linebyline.poetry.saver' && "$version" == "$expected_version" ]]
codesign --verify --strict "$bundle"

swap_bundles() {
    /usr/bin/python3 - "$1" "$2" <<'PY'
import ctypes
import os
import sys

rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
RENAME_SWAP = 0x00000002
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), RENAME_SWAP):
    errno = ctypes.get_errno()
    raise OSError(errno, os.strerror(errno))
PY
}

if [[ -e "$dest" || -L "$dest" ]]; then
    old_plist="$dest/Contents/Info.plist"
    [[ ! -L "$dest" && "$(plist_value CFBundleIdentifier "$old_plist")" == "$bundle_id" ]]
    old_format=$(plist_value LineByLineAssetHotReloadFormat "$old_plist" 2>/dev/null || true)
    new_format=$(plist_value LineByLineAssetHotReloadFormat "$plist" 2>/dev/null || true)
    swap_bundles "$dest" "$bundle"
    if ! codesign --verify --strict "$dest"; then
        if ! swap_bundles "$dest" "$bundle"; then
            trap - EXIT
            printf 'Previous bundle preserved at %s.\n' "$bundle" >&2
        fi
        exit 1
    fi
    if [[ -z "$old_format" || "$old_format" != "$new_format" || "${LINE_BY_LINE_RESTART_HOST:-0}" == 1 ]]; then
        legacy_host=/System/Library/Frameworks/ScreenSaver.framework/PlugIns/legacyScreenSaver.appex/Contents/MacOS/legacyScreenSaver
        while IFS= read -r pid; do
            [[ "$(/bin/ps -p "$pid" -o comm=)" == "$legacy_host" ]] || continue
            if /usr/sbin/lsof -a -p "$pid" -- "$bundle/Contents/MacOS/LineByLine" >/dev/null; then
                if ! kill -TERM "$pid" && kill -0 "$pid" 2>/dev/null; then
                    printf 'Could not refresh the old Line by Line host (%s).\n' "$pid" >&2
                fi
            fi
        done < <(/usr/bin/pgrep -u "$(id -u)" -x legacyScreenSaver)
    fi
else
    mv "$bundle" "$dest"
fi
printf '%s %s installed\n' "$(hostname -s)" "$version"
