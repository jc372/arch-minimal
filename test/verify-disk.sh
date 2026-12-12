#!/bin/bash
# verify-disk.sh record IMAGE   records the partition table and a checksum of every partition
# verify-disk.sh check IMAGE    checks that every recorded partition is still in the table, unchanged
set -euo pipefail
mode=$1 image=$2
record=${image%.img}.sha256

partitions() {   # name start_sector sectors, for each partition in the table
  sfdisk --dump "$image" | sed -n 's/^\(\S*\) : start= *\([0-9]*\), size= *\([0-9]*\),.*name="\([^"]*\)".*/\4|\2|\3/p'
}
sum() { dd if="$image" bs=512 skip="$2" count="$3" status=none | sha256sum | cut -d' ' -f1; }

case $mode in
  record)
    partitions | while IFS='|' read -r name start sectors; do
      printf '%s|%s|%s|%s\n' "$name" "$start" "$sectors" "$(sum "$name" "$start" "$sectors")"
    done >"$record"
    echo "recorded $(wc -l <"$record") partitions of $(basename "$image")"
    ;;
  check)
    status=0
    while IFS='|' read -r name start sectors checksum; do
      if ! partitions | grep -qxF "$name|$start|$sectors"; then
        echo "CHANGED: '$name' is no longer at sector $start with $sectors sectors"; status=1
      elif [[ $(sum "$name" "$start" "$sectors") != "$checksum" ]]; then
        echo "CHANGED: the contents of '$name'"; status=1
      else
        echo "unchanged: $name"
      fi
    done <"$record"
    echo "partitions now:"; partitions | sed 's/|/  /g; s/^/  /'
    exit $status
    ;;
esac
