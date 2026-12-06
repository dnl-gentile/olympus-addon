#!/usr/bin/env bash
# Exercise the actual index guard; fixtures never touch a user's checkout.
set -euo pipefail
private_root=$(cd "$(dirname "$0")/.." && pwd)
private_fixture=$(mktemp -d)
trap 'rm -rf "$private_fixture"' EXIT
mkdir -p "$private_fixture/scripts" "$private_fixture/Olympus" "$private_fixture/tests"
cp "$private_root/scripts/check-private-paths.sh" "$private_fixture/scripts/"
git -c init.defaultBranch=fixture init -q "$private_fixture"
printf 'public bridge\n' > "$private_fixture/Olympus/LayoutStudio.lua"
printf 'public contract\n' > "$private_fixture/tests/layout-studio.lua"
git -C "$private_fixture" add Olympus tests
bash "$private_fixture/scripts/check-private-paths.sh" > "$private_fixture/result"
for private_case in \
	'tools/fxlab/OlympusFxLab/StudioEditor.lua' \
	'tools/fxlab-studio/StudioModel.lua' \
	'OlympusFxLab/StudioEditor.lua' \
	'olympus-fxlab-studio/README.md' \
	'Tools/FXLab/StudioEditor.lua' \
	'OlympusFxLab-1.1.zip' \
	'docs/download/OlympusFxLab-private.zip'; do
	mkdir -p "$(dirname "$private_fixture/$private_case")"
	printf 'private fixture, not actual editor source\n' > "$private_fixture/$private_case"
	git -C "$private_fixture" add -f -- "$private_case"
	if bash "$private_fixture/scripts/check-private-paths.sh" > "$private_fixture/result" 2>&1; then
		printf 'Private source guard accepted forced addition: %s\n' "$private_case" >&2
		exit 1
	fi
	grep -Fq "$private_case" "$private_fixture/result"
	git -C "$private_fixture" rm --cached -q -- "$private_case"
	# The guard ignores local-only copies; it never deletes or reads them.
	bash "$private_fixture/scripts/check-private-paths.sh" > "$private_fixture/result"
	test -f "$private_fixture/$private_case"
done
printf 'Private source guard: public bridge allowed; 7 forced private paths refused; local copies preserved.\n'
