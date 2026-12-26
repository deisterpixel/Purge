#!/bin/bash
# Runs the app's model and views against the real engine: search, preview, real
# deletion, map and history. Only inside a sandboxed throwaway home.
#   test-app-flow.sh [folder for the screenshots]
set -euo pipefail
cd "$(dirname "$0")/.."
tests="$PWD/engine/tests"
box=$(mktemp -d "$tests/tmp-box.XXXXXXXX")
trap '/bin/rm -rf "$box"' EXIT # SAFE: exact mktemp dir
h="$box/home"
mkdir -p "$box/shots" "$box/tmp" "$h"/{.Trash/Alt,Movies,Documents/Fotos,Downloads,Pictures,Music,Library/Logs,Library/Caches/org.demo.eins,Library/Caches/org.demo.zwei}
fill() { dd if=/dev/zero of="$h/$2" bs=1m count="$1" 2> /dev/null; }
fill 180 Movies/Urlaub.mov
fill 90 Movies/Interview.mov
fill 60 Documents/Fotos/raw.tif
fill 40 Pictures/p.tif
fill 30 Downloads/Alt.dmg
fill 20 .Trash/Alt/a.bin
fill 10 .Trash/b.bin
fill 15 Library/Caches/org.demo.eins/c
fill 8 Library/Caches/org.demo.zwei/c
mkdir -p "$h"/{DEV/LLM/ComfyUI/{models,output},"Library/Application Support/ComfyUI",Library/Preferences}
fill 70 DEV/LLM/ComfyUI/models/sd.safetensors
fill 2 DEV/LLM/ComfyUI/output/bild.png
fill 1 "Library/Application Support/ComfyUI/state.db"
cat > "$box/boxed-engine.sh" << BOXED
#!/bin/bash
# The app's request folder is in the system temp folder, which the sandbox locks.
export TMPDIR="$box/tmp"
work=\$(mktemp -d "$box/tmp/req.XXXXXX")
cp "\$3" "\$work/request"
set -- "\$1" "\$2" "\$work/request"
cd "$box/home" # bash puts here-doc files into the current folder when the temp folder is locked
exec /usr/bin/sandbox-exec -D "BOX=$box" -f "$tests/purge-test.sb" /bin/bash --noprofile --norc "$tests/../purge-engine.sh" "\$@" 2>> "$box/engine.log"
BOXED
swift build --build-tests
sleep 1.1 # fixtures must be older than the search
rc=0
PURGE_FLOW_BOX="$box" CFFIXED_USER_HOME="$h" TMPDIR="$box/tmp/" swift test --skip-build --filter FlowTests || rc=$?
[[ -z "${1:-}" ]] || cp "$box"/shots/*.png "$box/engine.log" "$1/"
exit "$rc"
