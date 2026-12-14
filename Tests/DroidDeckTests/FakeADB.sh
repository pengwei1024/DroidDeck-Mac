#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $1 == devices ]]; then
    printf 'List of devices attached\nABC device product:test model:Pixel_8 transport_id:1\nXYZ unauthorized usb:43\n'
    exit 0
fi
[[ $1 == -s && $2 == ABC && $3 == shell && $4 == -T ]] || exit 90
# Test-only fixture. Invoke the same remote shell command against a private scratch tree.
export PATH="$PWD/bin:$PATH"
exec /bin/sh -c "$5"
