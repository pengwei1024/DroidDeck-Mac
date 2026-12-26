#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $1 == devices ]]; then
    printf 'List of devices attached\nABC device product:test model:Pixel_8 transport_id:1\nXYZ unauthorized usb:43\n'
    exit 0
fi
[[ $1 == -s && $2 == ABC ]] || exit 90
if [[ $3 == push || $3 == pull ]]; then
    [[ -t 2 ]] || exit 91
    printf '\r[ 37%%] transferring\033[K' >&2
    if [[ $3 == push ]]; then from="$4"; to="$PWD$5"; else from="$PWD$4"; to="$5"; fi
    [[ "$from" == "$PWD/"* && "$to" == "$PWD/"* && "$to" != */../* ]] || exit 92
    if [[ -f slow-transfer ]]; then touch "$to"; exec sleep 15; fi
    if [[ -f bad-transfer ]]; then touch "$to"; exit 0; fi
    cp -RP "$from" "$to"
    if [[ $3 == push && -d "$to" ]]; then
        # Modern adb push may omit every empty directory, including the root.
        find "$to" -depth -type d -empty -delete
        if [[ -f corrupt-child ]]; then : > "$to/file198"; fi
    fi
    exit 0
fi
[[ $3 == shell && $4 == -T ]] || exit 90
# Test-only fixture. Invoke the same remote shell command against a private scratch tree.
export PATH="$PWD/bin:$PATH"
cmd="${5//\/sdcard/$PWD/sdcard}"
cmd="${cmd//\/storage\//$PWD/storage/}"
exec /bin/sh -c "$cmd"
