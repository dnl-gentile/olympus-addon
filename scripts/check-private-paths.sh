#!/usr/bin/env bash
# Editor implementations and their packages belong in the private workspace.
# Inspect the real Git index, including forced additions; never read file contents.
set -euo pipefail
shopt -s nocasematch
cd "$(dirname "$0")/.."
private_index=$(mktemp)
trap 'rm -f "$private_index"' EXIT
git ls-files -z > "$private_index"
private_found=false
while IFS= read -r -d '' private_path; do
	case "$private_path" in
		tools/fxlab/*|tools/fxlab-studio/*|olympusfxlab/*|olympus-fxlab-studio/*|olympusfxlab*.zip|*/olympusfxlab*.zip)
			printf 'Private editor path must not be tracked in the public addon: %s\n' "$private_path" >&2
			private_found=true ;;
	esac
done < "$private_index"
if [ "$private_found" = true ]; then exit 1; fi
printf 'Public source privacy: no private editor paths are tracked.\n'
