#!/usr/bin/env bash
# Isolated tests for scripts/check-version.sh, scripts/install-hooks.sh,
# .githooks/* and the just recipes, in throwaway git repos created with
# mktemp under build/.tmp only (never a fixed path, nothing else clobbered;
# the mktemp directory is removed on exit).
# Run: bash scripts/check-version-test.sh
set -uo pipefail

SRC_ROOT="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
mkdir -p "$SRC_ROOT/build/.tmp" || exit 1
TMPROOT="$(mktemp -d "$SRC_ROOT/build/.tmp/check-version-test.XXXXXX")" || exit 1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
SCRATCH="$TMPROOT/repo"
trap 'rm -rf "$TMPROOT"' EXIT
PASS=0
FAIL=0
LAST_OUT=""

pass() { PASS=$((PASS + 1)); printf 'ok %d - %s\n' "$((PASS + FAIL))" "$1"; }
fail() {
	FAIL=$((FAIL + 1))
	printf 'not ok %d - %s\n  rc/out: %s\n' "$((PASS + FAIL))" "$1" "$LAST_OUT"
}

# assert_run <name> <expect: ok|fail> <command...>
assert_run() {
	local name="$1" expect="$2"
	shift 2
	LAST_OUT="$("$@" 2>&1)"
	local rc=$?
	if [ "$expect" = ok ] && [ $rc -eq 0 ]; then
		pass "$name"
	elif [ "$expect" = fail ] && [ $rc -ne 0 ]; then
		pass "$name (rc=$rc)"
	else
		fail "$name"
	fi
}

assert_eq() { # <name> <actual> <expected>
	if [ "$2" = "$3" ]; then
		LAST_OUT=""
		pass "$1"
	else
		LAST_OUT="actual=$2 expected=$3"
		fail "$1"
	fi
}

new_repo() {
	cd "$TMPROOT" || exit 99
	rm -rf "$SCRATCH" || exit 99
	mkdir -p "$SCRATCH/docs/changelog" || exit 99
	cd "$SCRATCH" || exit 99
	git init -q -b main || exit 99
	git config user.email test@example.invalid
	git config user.name "Version Test"
	git config commit.gpgsign false
	cp -r "$SRC_ROOT/scripts" "$SRC_ROOT/.githooks" "$SRC_ROOT/justfile" .
	printf 'seed\n' >seed.txt
	git add -A
	git commit -qm seed
}

# set_version <version-string> [printf-format-extra]
set_version() { printf '%s\n' "$1" >VERSION; }

# set_changelog <version> <mode: ok|empty|ws|missing>
set_changelog() {
	local file="docs/changelog/$1.md"
	case "$2" in
		ok) printf '# %s\n\nnotes\n' "$1" >"$file" ;;
		empty) : >"$file" ;;
		ws) printf ' \t\n\n' >"$file" ;;
		missing) rm -f "$file" ;;
	esac
}

check() { bash scripts/check-version.sh "$@"; }

assert_version() { # <name> <version> <expect> [tags...]
	local name="$1" ver="$2" expect="$3"
	shift 3
	new_repo
	set_version "$ver"
	set_changelog "$ver" ok
	local t
	for t in "$@"; do git tag "$t"; done
	assert_run "$name" "$expect" check
}

assert_version "valid 1.0.0, no tags" 1.0.0 ok
assert_version "valid 0.0.0" 0.0.0 ok
assert_version "valid 1.2.3-alpha" 1.2.3-alpha ok
assert_version "valid 1.2.3-alpha.1" 1.2.3-alpha.1 ok
assert_version "valid 1.2.3-beta.0" 1.2.3-beta.0 ok
assert_version "valid 1.2.3-pre.x-y-z" 1.2.3-pre.x-y-z ok
assert_version "valid 1.2.3-canary.42" 1.2.3-canary.42 ok
assert_version "valid MAX_I64 core" 9223372036854775807.0.0 ok
assert_version "valid MAX_I64 prerelease id" 1.0.0-alpha.9223372036854775807 ok

assert_version "reject leading zero major" 01.0.0 fail
assert_version "reject leading zero minor" 1.01.0 fail
assert_version "reject leading zero patch" 1.0.00 fail
assert_version "reject leading zero numeric prerelease id" 1.0.0-alpha.01 fail
assert_version "reject overflow major" 9223372036854775808.0.0 fail
assert_version "reject huge major" 999999999999999999999999999.0.0 fail
assert_version "reject overflow prerelease id" 1.0.0-alpha.9223372036854775808 fail
assert_version "reject v-prefixed VERSION" v1.0.0 fail
assert_version "reject two-part version" 1.0 fail
assert_version "reject four-part version" 1.0.0.0 fail
assert_version "reject -rc suffix (not in subset)" 1.0.0-rc.1 fail
assert_version "reject empty prerelease id" 1.0.0-alpha. fail
assert_version "reject double-dot prerelease" 1.0.0-alpha..1 fail
assert_version "reject trailing dash" 1.0.0- fail
assert_version "reject underscore id" 1.0.0-alpha.1_2 fail
assert_version "reject empty VERSION" "" fail

# VERSION file whitespace strictness
new_repo
printf '1.0.0 extra\n' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with trailing junk after space" fail check
new_repo
printf ' 1.0.0\n' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with leading space" fail check
new_repo
printf '1.0.0\n1.0.1\n' >VERSION; set_changelog 1.0.0 ok; set_changelog 1.0.1 ok
assert_run "reject VERSION with two lines" fail check
new_repo
printf '1.0.0\r\n' >VERSION; set_changelog 1.0.0 ok
assert_run "accept VERSION with CRLF line ending" ok check
new_repo
printf '1.0.0' >VERSION; set_changelog 1.0.0 ok
assert_run "accept VERSION without trailing newline" ok check
new_repo
printf '1.0.0\n\n' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with two trailing newlines" fail check
new_repo
printf '1.0.0\r\n\r\n' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with two trailing CRLF" fail check
new_repo
printf '1.0.0\0\n' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with embedded NUL" fail check
new_repo
printf '1.0.0\n\0' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with trailing NUL" fail check
new_repo
printf '1.0.0\0junk\n' >VERSION; set_changelog 1.0.0 ok
assert_run "reject VERSION with NUL and junk" fail check

# LC_ALL=C: ASCII order puts Z (0x5A) before a (0x61), so tag alpha.a is
# ahead of VERSION alpha.Z and must be a downgrade even under a UTF-8
# locale whose collation orders differently.
new_repo
set_version 1.0.0-alpha.Z; set_changelog 1.0.0-alpha.Z ok; git tag v1.0.0-alpha.a
assert_run "SemVer compare uses LC_ALL=C ASCII order" fail env LC_ALL=en_US.UTF-8 bash scripts/check-version.sh

# git tag -l failure must propagate (shim git that fails only there)
new_repo
set_version 1.0.0; set_changelog 1.0.0 ok
real_git="$(command -v git)"
mkdir -p shim
{
	printf '#!/bin/sh\n'
	printf 'if [ "$1" = tag ] && [ "$2" = -l ]; then echo "fatal: shim tag failure" >&2; exit 128; fi\n'
	printf 'exec %s "$@"\n' "$real_git"
} >shim/git
chmod +x shim/git
assert_run "git tag -l failure propagates" fail env PATH="$SCRATCH/shim:$PATH" bash scripts/check-version.sh
new_repo
set_changelog 1.0.0 ok
assert_run "reject missing VERSION file" fail check

# Changelog requirement
new_repo
set_version 1.0.0
assert_run "reject missing changelog" fail check
set_changelog 1.0.0 empty
assert_run "reject empty changelog" fail check
set_changelog 1.0.0 ws
assert_run "reject whitespace-only changelog" fail check
set_changelog 1.0.0 ok
assert_run "accept non-empty changelog" ok check
set_changelog 1.0.0 missing
set_changelog 9.9.9 ok
set_version 1.0.0
assert_run "reject changelog for wrong version only" fail check

# Downgrade / tag precedence
assert_version "VERSION equal to v-tag ok" 1.0.0 ok v1.0.0
assert_version "VERSION equal to bare tag ok" 1.0.0 ok 1.0.0
assert_version "VERSION above tag ok" 1.2.0 ok v1.0.0
assert_version "downgrade vs v-tag rejected" 0.9.0 fail v1.0.0
assert_version "downgrade vs minor bump rejected" 1.0.0 fail v1.0.1
assert_version "release VERSION above prerelease tag" 1.0.0 ok v1.0.0-canary.2
assert_version "prerelease VERSION below release tag rejected" 1.0.0-alpha fail v1.0.0
assert_version "prerelease id ordering alpha.2 > alpha.1" 1.0.0-alpha.2 ok v1.0.0-alpha.1
assert_version "prerelease id ordering alpha.1 < alpha.2 tag" 1.0.0-alpha.1 fail v1.0.0-alpha.2
assert_version "prerelease word ordering beta > alpha" 1.0.0-beta ok v1.0.0-alpha.9
assert_version "non-SemVer tags ignored" 1.0.0 ok nightly v1.2 release-2099-01-01
assert_version "leading-zero tag ignored in scan (not strict-valid)" 1.0.0 ok v01.9.9

# --match-tag
new_repo
set_version 1.0.0; set_changelog 1.0.0 ok
assert_run "--match-tag bare equal" ok check --match-tag 1.0.0
assert_run "--match-tag v-prefixed equal" ok check --match-tag v1.0.0
assert_run "--match-tag mismatch rejected" fail check --match-tag v1.0.1
assert_run "--match-tag older rejected" fail check --match-tag v0.9.9
assert_run "--match-tag leading-zero rejected" fail check --match-tag v01.0.0
assert_run "--match-tag overflow rejected" fail check --match-tag v9223372036854775808.0.0
assert_run "--match-tag vv rejected" fail check --match-tag vv1.0.0
assert_run "--match-tag empty rejected" fail check --match-tag ""
assert_run "--match-tag non-version rejected" fail check --match-tag nightly
LAST_OUT="$(check --match-tag 2>&1)"; rc=$?
if [ $rc -eq 2 ]; then pass "--match-tag without arg exits 2"; else fail "--match-tag without arg exits 2"; fi
LAST_OUT="$(check --bogus 2>&1)"; rc=$?
if [ $rc -eq 2 ]; then pass "unknown argument exits 2"; else fail "unknown argument exits 2"; fi
assert_run "--help exits 0" ok check --help

# Prerelease VERSION + --match-tag
new_repo
set_version 1.0.0-alpha.1; set_changelog 1.0.0-alpha.1 ok
assert_run "--match-tag prerelease with v ok" ok check --match-tag v1.0.0-alpha.1
assert_run "--match-tag prerelease mismatch rejected" fail check --match-tag 1.0.0-alpha.2

# install-hooks safety
new_repo
git config core.hooksPath /somewhere/else
assert_run "install-hooks refuses existing hooksPath" fail bash scripts/install-hooks.sh
assert_eq "existing hooksPath unchanged" "$(git config --get core.hooksPath)" "/somewhere/else"

new_repo
printf '#!/bin/sh\nexit 0\n' >.git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
assert_run "install-hooks refuses existing .git/hooks/pre-commit" fail bash scripts/install-hooks.sh
LAST_OUT="$(git config --get core.hooksPath || true)"
if [ -z "$LAST_OUT" ]; then pass "hooksPath still unset after refusal"; else fail "hooksPath still unset after refusal"; fi

new_repo
assert_run "install-hooks happy path" ok bash scripts/install-hooks.sh
assert_eq "hooksPath set to relative .githooks" "$(git config --get core.hooksPath)" ".githooks"
assert_run "install-hooks idempotent second run" ok bash scripts/install-hooks.sh

new_repo
git config core.hooksPath .githooks
assert_run "install-hooks accepts pre-set relative .githooks" ok bash scripts/install-hooks.sh

new_repo
git config core.hooksPath "$SCRATCH/.githooks"
assert_run "install-hooks normalizes legacy absolute hooksPath" ok bash scripts/install-hooks.sh
assert_eq "legacy absolute hooksPath normalized to relative" "$(git config --get core.hooksPath)" ".githooks"

# ANY active hook blocks, and a refusal must not even chmod our hook files
new_repo
printf '#!/bin/sh\nexit 0\n' >.git/hooks/commit-msg; chmod +x .git/hooks/commit-msg
chmod -x .githooks/pre-commit .githooks/pre-push
assert_run "install-hooks refuses any existing non-sample hook (commit-msg)" fail bash scripts/install-hooks.sh
LAST_OUT="$(git config --get core.hooksPath || true)"
if [ -z "$LAST_OUT" ]; then pass "hooksPath still unset after any-hook refusal"; else fail "hooksPath still unset after any-hook refusal"; fi
if [ ! -x .githooks/pre-commit ] && [ ! -x .githooks/pre-push ]; then
	pass "refusal did not chmod hook files"
else
	LAST_OUT=".githooks/pre-commit or pre-push became executable"
	fail "refusal did not chmod hook files"
fi

# pre-commit integration (hooks active in this scratch repo only)
new_repo
bash scripts/install-hooks.sh >/dev/null
set_version 1.0.0; set_changelog 1.0.0 ok; git add VERSION docs/changelog/1.0.0.md
assert_run "pre-commit allows valid VERSION commit" ok git commit -qm "valid version"
head_before="$(git rev-parse HEAD)"
printf '01.0.0\n' >VERSION; git add VERSION
assert_run "pre-commit blocks invalid VERSION commit" fail git commit -qm "bad version"
assert_eq "blocked commit did not move HEAD" "$(git rev-parse HEAD)" "$head_before"
set_version 1.0.1; set_changelog 1.0.1 ok; git add VERSION docs/changelog/1.0.1.md
assert_run "pre-commit allows fixed VERSION commit" ok git commit -qm "fixed version"
set_version 1.0.2; set_changelog 1.0.2 ok; git add VERSION docs/changelog/1.0.2.md
mkdir -p subdir
assert_run "pre-commit via relative hooksPath works from subdir" ok bash -c 'cd subdir && git commit -qm "from subdir"'

# pre-push direct feed
SHA=1111111111111111111111111111111111111111
ZERO=0000000000000000000000000000000000000000
new_repo
set_version 1.0.0; set_changelog 1.0.0 ok
assert_run "pre-push branch push ok" ok bash -c "printf 'refs/heads/main $SHA refs/heads/main $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push matching v-tag ok" ok bash -c "printf 'refs/tags/v1.0.0 $SHA refs/tags/v1.0.0 $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push mismatched v-tag rejected" fail bash -c "printf 'refs/tags/v9.9.9 $SHA refs/tags/v9.9.9 $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push leading-zero v-tag rejected" fail bash -c "printf 'refs/tags/v01.0.0 $SHA refs/tags/v01.0.0 $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push non-version tag left alone" ok bash -c "printf 'refs/tags/nightly $SHA refs/tags/nightly $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push tag deletion skips match check" ok bash -c "printf 'refs/tags/v9.9.9 $ZERO refs/tags/v9.9.9 $SHA\n' | bash .githooks/pre-push"
git tag v1.0.0
set_version 0.1.0; set_changelog 0.1.0 ok
assert_run "pre-push downgrade VERSION rejected" fail bash -c "printf 'refs/heads/main $SHA refs/heads/main $ZERO\n' | bash .githooks/pre-push"

# Tag destination is the REMOTE ref, whatever the local ref is
new_repo
set_version 1.0.0; set_changelog 1.0.0 ok
assert_run "pre-push branch->matching tag destination ok" ok bash -c "printf 'refs/heads/main $SHA refs/tags/v1.0.0 $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push branch->mismatched tag destination rejected" fail bash -c "printf 'refs/heads/main $SHA refs/tags/v9.9.9 $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push tag->branch destination not match-checked" ok bash -c "printf 'refs/tags/v9.9.9 $SHA refs/heads/main $ZERO\n' | bash .githooks/pre-push"
assert_run "pre-push branch->tag destination deletion skips match" ok bash -c "printf 'refs/heads/main $ZERO refs/tags/v9.9.9 $SHA\n' | bash .githooks/pre-push"

# just recipes (in scratch only)
new_repo
set_version 1.0.0; set_changelog 1.0.0 ok
assert_run "just check-version ok" ok just check-version
set_version 1.0.fail
assert_run "just check-version rejects invalid" fail just check-version
new_repo
assert_run "just install-hooks ok" ok just install-hooks
assert_eq "just install-hooks set hooksPath" "$(git config --get core.hooksPath)" ".githooks"
assert_run "just install-hooks idempotent" ok just install-hooks

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
