#!/usr/bin/env bash
# LuaJIT 2.1 parse-check всего дерева src/ (тот же рантайм, что в Allods).
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
while IFS= read -r -d '' f; do
	if ! listing=$(luajit -bl "$f" 2>&1); then
		echo "SYNTAX ERROR: $f"
		printf '%s\n' "$listing"
		fail=1
	# Inspect compiled references so comments and test harnesses stay out of E.1.
	elif grep -Eq '(GGET|TGETS|KSTR).*; "x?pcall"$' <<<"$listing"; then
		echo "E.1: forbidden protected call in $f"
		fail=1
	fi
done < <(find "$root/src" -name '*.lua' -print0)
if [ "$fail" -eq 0 ]; then echo "OK: all Lua files parse"; fi
exit $fail
