#!/bin/bash
# Runs every engine test, four at a time. Real deletion stays inside a
# sandboxed throwaway home, see app/engine/tests/test_engine.py.
set -euo pipefail
cd "$(dirname "$0")/../engine/tests"
logs=$(mktemp -d)
# One process per test: they do not share anything.
names=()
while IFS= read -r n; do names+=("$n"); done < <(/usr/bin/env python3 -c '
import re
c = ""
for l in open("test_engine.py"):
    m = re.match(r"class (\w+)\(Box\)", l)
    if m: c = m.group(1)
    m = re.match(r"    def (test_\w+)", l)
    if m: print(c + "." + m.group(1))')
# Four at a time: under heavy load Mole's open-file checks get unsure and it keeps
# files, which is right for users but makes a test fail.
export logs
printf '%s\n' "${names[@]}" | xargs -P 4 -I{} /bin/bash -c '
    if /usr/bin/env python3 -W ignore test_engine.py "$1" > "$logs/$1" 2>&1; then echo "ok    $1"; else
        echo "FAIL  $1"; cat "$logs/$1"; exit 1; fi' _ {}
