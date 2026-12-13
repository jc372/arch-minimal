#!/bin/bash
# Puts this checkout's installer files, and a fresh Apps & Helpers package, into a new ISO without downloading the
# live system again: build-image.sh --repack reuses build/root. Any argument (stable or rc) is passed on.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
exec bash "$here/build-image.sh" "$@" --repack
