#!/usr/bin/env bash
# Opt-in: point this repository's git at the native hooks in .githooks/.
# Safe by construction: refuses (changing nothing, not even file modes)
# when core.hooksPath is already set to something else, or when ANY
# non-sample hook already exists in .git/hooks (setting core.hooksPath
# would shadow all of them). Re-running when already installed is a
# no-op success. The stored path is the relative ".githooks", so the
# repository can be moved without breaking the installation.
# Undo with: git config --unset core.hooksPath
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel 2>/dev/null)" || {
	printf 'error: not inside a git repository\n' >&2
	exit 1
}
desired=".githooks"

make_hooks_executable() {
	chmod +x "$repo_root/.githooks/pre-commit" "$repo_root/.githooks/pre-push"
}

for hook in pre-commit pre-push; do
	if [ ! -f "$repo_root/.githooks/$hook" ]; then
		printf 'error: missing hook file: .githooks/%s\n' "$hook" >&2
		exit 1
	fi
done

current="$(git config --get core.hooksPath || true)"
if [ -n "$current" ]; then
	if [ "$current" = "$desired" ]; then
		printf 'hooks already installed: core.hooksPath=%s\n' "$current"
		exit 0
	fi
	if [ "$current" = "$repo_root/.githooks" ]; then
		# Absolute value stored by an earlier install: normalize in place.
		make_hooks_executable
		git config --local core.hooksPath "$desired"
		printf 'hooks already installed: normalized core.hooksPath to %s\n' "$desired"
		exit 0
	fi
	printf 'error: core.hooksPath is already %q; refusing to override it\n' "$current" >&2
	printf 'hint: inspect it with: git config --get core.hooksPath\n' >&2
	exit 1
fi

# core.hooksPath is unset here, so --git-path hooks is the default dir.
hooks_dir="$(git rev-parse --git-path hooks)"
case "$hooks_dir" in
	/*) ;;
	*) hooks_dir="$PWD/$hooks_dir" ;;
esac
active=""
for entry in "$hooks_dir"/*; do
	[ -e "$entry" ] || [ -L "$entry" ] || continue
	case "$entry" in
		*.sample) continue ;;
	esac
	if [ -f "$entry" ] || [ -L "$entry" ]; then
		active="$active $entry"
	fi
done
if [ -n "$active" ]; then
	printf 'error: refusing to shadow existing hook(s):%s\n' "$active" >&2
	printf 'hint: remove or rename those hooks yourself, then re-run just install-hooks\n' >&2
	exit 1
fi

make_hooks_executable
git config --local core.hooksPath "$desired"
printf 'installed hooks: core.hooksPath=%s (pre-commit, pre-push)\n' "$desired"
printf 'undo with: git config --unset core.hooksPath\n'
