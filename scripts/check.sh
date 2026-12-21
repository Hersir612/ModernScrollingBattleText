#!/usr/bin/env bash
# LuaJIT 2.1 parse-check всего дерева src/ (тот же рантайм, что в Allods).
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
while IFS= read -r -d '' f; do
	if ! luajit -bl "$f" /dev/null >/dev/null 2>err.tmp; then
		echo "SYNTAX ERROR: $f"
		cat err.tmp
		fail=1
	fi
done < <(find "$root/src" -name '*.lua' -print0)
rm -f err.tmp
if [ "$fail" -eq 0 ]; then echo "OK: all Lua files parse"; fi
exit $fail
