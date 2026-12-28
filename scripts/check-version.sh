#!/usr/bin/env bash
# Verify VERSION is a strict SemVer subset (Lekha-style) and >= the highest
# such git tag, and that docs/changelog/<VERSION>.md exists and is non-empty.
#
# Grammar (VERSION itself never carries a "v" prefix):
#   MAJOR.MINOR.PATCH[-(alpha|beta|pre|canary)[.<id>]]
#   MAJOR/MINOR/PATCH and a numeric <id>: no leading zeros ("0" is allowed),
#   each <= 9223372036854775807 (signed 64-bit max; bigger values would
#   overflow bash arithmetic). An alphanumeric <id> is [0-9A-Za-z-]+ with at
#   least one non-digit. Git tags may add one leading "v" ("v1.2.3").
# Non-SemVer git tags are ignored; a tag ahead of VERSION is a downgrade.
# All string compares and ranges run under LC_ALL=C (byte/ASCII order).
set -euo pipefail
export LC_ALL=C

MAX_I64=9223372036854775807

match_tag=""
match_tag_given=0
while [ $# -gt 0 ]; do
	case "$1" in
		--match-tag)
			if [ $# -lt 2 ]; then
				printf 'error: --match-tag requires an argument\n' >&2
				exit 2
			fi
			match_tag="$2"
			match_tag_given=1
			shift 2
			;;
		-h|--help)
			printf 'usage: %s [--match-tag <tag>]\n' "$0"
			exit 0
			;;
		*)
			printf 'error: unknown argument: %s\n' "$1" >&2
			exit 2
			;;
	esac
done

# Rough shape; leading zeros and overflow of the parts are checked in
# parse_semver. Groups: 1=major 2=minor 3=patch 4="-word[.id]" 5=word 6=".id" 7=id
SEMVER_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(alpha|beta|pre|canary)(\.([0-9A-Za-z-]+))?)?$'

# True if decimal string $1 exceeds MAX_I64 (string compare, no arithmetic).
exceeds_max() {
	local s="$1"
	if [ ${#s} -gt 19 ]; then
		return 0
	fi
	if [ ${#s} -eq 19 ] && [[ "$s" > "$MAX_I64" ]]; then
		return 0
	fi
	return 1
}

# Parse a strict version (no "v" prefix) into PV_MAJ PV_MIN PV_PAT PV_PRE.
# Returns 1 when invalid: bad shape, leading zero/too-large core number, or a
# numeric prerelease id with a leading zero or overflowing MAX_I64.
parse_semver() {
	local s="$1"
	if ! [[ "$s" =~ $SEMVER_RE ]]; then
		return 1
	fi
	local maj="${BASH_REMATCH[1]}" min="${BASH_REMATCH[2]}" pat="${BASH_REMATCH[3]}"
	local pre_full="${BASH_REMATCH[4]:-}" id="${BASH_REMATCH[7]:-}"
	if exceeds_max "$maj" || exceeds_max "$min" || exceeds_max "$pat"; then
		return 1
	fi
	if [ -n "$id" ] && [[ "$id" =~ ^[0-9]+$ ]]; then
		if [ ${#id} -gt 1 ] && [[ "$id" == 0* ]]; then
			return 1
		fi
		if exceeds_max "$id"; then
			return 1
		fi
	fi
	PV_MAJ=$((10#$maj))
	PV_MIN=$((10#$min))
	PV_PAT=$((10#$pat))
	PV_PRE="${pre_full#-}"
}

repo_root="$(git rev-parse --show-toplevel 2>/dev/null)" || {
	printf 'error: not inside a git repository\n' >&2
	exit 1
}
version_file="$repo_root/VERSION"

if [ ! -f "$version_file" ]; then
	printf 'error: VERSION file not found at %s\n' "$version_file" >&2
	exit 1
fi

# Reject embedded NUL bytes first: bash strings cannot hold NUL, so
# $(cat) would silently drop them. Then reject multiple trailing
# newlines: $(cat) strips them all, so compare byte sizes (the LC_ALL=C
# above makes ${#version} a byte count). One trailing LF, CRLF, lone CR,
# or no trailing newline is allowed; any other whitespace (leading,
# internal, extra lines) stays in $version and fails the strict parse.
if [ $(( $(tr -cd '\000' <"$version_file" | wc -c) )) -gt 0 ]; then
	printf 'error: VERSION contains a NUL byte\n' >&2
	exit 1
fi
version="$(cat -- "$version_file")"
version_size=$(( $(wc -c <"$version_file") ))
if [ $((version_size - ${#version})) -gt 1 ]; then
	printf 'error: VERSION has multiple trailing newlines\n' >&2
	exit 1
fi
version="${version%$'\r'}"
if ! parse_semver "$version"; then
	printf 'error: invalid VERSION %q (expected MAJOR.MINOR.PATCH[-(alpha|beta|pre|canary)[.<id>]], no leading zeros, numbers <= %s)\n' "$version" "$MAX_I64" >&2
	exit 1
fi
ver_maj=$PV_MAJ
ver_min=$PV_MIN
ver_pat=$PV_PAT
ver_pre="$PV_PRE"

changelog_file="$repo_root/docs/changelog/$version.md"
if [ ! -f "$changelog_file" ]; then
	printf 'error: missing changelog file: docs/changelog/%s.md\n' "$version" >&2
	exit 1
fi
if ! grep -q '[^[:space:]]' -- "$changelog_file"; then
	printf 'error: missing or empty changelog file: docs/changelog/%s.md\n' "$version" >&2
	exit 1
fi

# Returns 0 if prerelease string A > B under SemVer 2.0.0 rules.
prerelease_gt() {
	local a="$1" b="$2"
	if [ "$a" = "$b" ]; then
		return 1
	fi
	if [ -z "$a" ]; then
		return 0
	fi
	if [ -z "$b" ]; then
		return 1
	fi
	local -a pa pb
	IFS='.' read -r -a pa <<<"$a"
	IFS='.' read -r -a pb <<<"$b"
	local len=0
	if [ ${#pa[@]} -lt ${#pb[@]} ]; then
		len=${#pa[@]}
	else
		len=${#pb[@]}
	fi
	local i ia ib a_num b_num
	for ((i = 0; i < len; i++)); do
		ia="${pa[$i]}"
		ib="${pb[$i]}"
		if [ "$ia" = "$ib" ]; then
			continue
		fi
		a_num=0
		b_num=0
		[[ "$ia" =~ ^[0-9]+$ ]] && a_num=1
		[[ "$ib" =~ ^[0-9]+$ ]] && b_num=1
		if [ "$a_num" -eq 1 ] && [ "$b_num" -eq 1 ]; then
			[ $((10#$ia)) -gt $((10#$ib)) ]
			return
		fi
		if [ "$a_num" -eq 1 ]; then
			return 1
		fi
		if [ "$b_num" -eq 1 ]; then
			return 0
		fi
		[[ "$ia" > "$ib" ]]
		return
	done
	[ ${#pa[@]} -gt ${#pb[@]} ]
}

# Returns 0 if version A > version B under SemVer 2.0.0 rules.
semver_gt() {
	local a_maj=$1 a_min=$2 a_pat=$3 a_pre=$4
	local b_maj=$5 b_min=$6 b_pat=$7 b_pre=$8
	if [ "$a_maj" -ne "$b_maj" ]; then
		[ "$a_maj" -gt "$b_maj" ]
		return
	fi
	if [ "$a_min" -ne "$b_min" ]; then
		[ "$a_min" -gt "$b_min" ]
		return
	fi
	if [ "$a_pat" -ne "$b_pat" ]; then
		[ "$a_pat" -gt "$b_pat" ]
		return
	fi
	prerelease_gt "$a_pre" "$b_pre"
}

if [ "$match_tag_given" -eq 1 ]; then
	norm_tag="${match_tag#v}"
	if ! parse_semver "$norm_tag"; then
		printf 'error: invalid tag %q (expected [v]MAJOR.MINOR.PATCH[-(alpha|beta|pre|canary)[.<id>]], no leading zeros, numbers <= %s)\n' "$match_tag" "$MAX_I64" >&2
		exit 1
	fi
	if [ "$norm_tag" != "$version" ]; then
		printf 'error: tag %q does not match VERSION %q\n' "$match_tag" "$version" >&2
		exit 1
	fi
fi

# Capture the tag list first so a `git tag -l` failure propagates
# (a process-substitution failure would be lost).
if ! tags="$(git tag -l)"; then
	printf 'error: git tag -l failed\n' >&2
	exit 1
fi

highest_tag=""
hi_maj=0
hi_min=0
hi_pat=0
hi_pre=""

while IFS= read -r tag; do
	[ -n "$tag" ] || continue
	norm="${tag#v}"
	if parse_semver "$norm"; then
		t_maj=$PV_MAJ
		t_min=$PV_MIN
		t_pat=$PV_PAT
		t_pre="$PV_PRE"
		if [ -z "$highest_tag" ] || semver_gt "$t_maj" "$t_min" "$t_pat" "$t_pre" "$hi_maj" "$hi_min" "$hi_pat" "$hi_pre"; then
			highest_tag="$tag"
			hi_maj=$t_maj
			hi_min=$t_min
			hi_pat=$t_pat
			hi_pre="$t_pre"
		fi
	fi
done <<<"$tags"

if [ -z "$highest_tag" ]; then
	printf 'version ok: VERSION=%s (no SemVer git tags)\n' "$version"
	exit 0
fi

if semver_gt "$hi_maj" "$hi_min" "$hi_pat" "$hi_pre" "$ver_maj" "$ver_min" "$ver_pat" "$ver_pre"; then
	printf 'error: highest git tag %s is ahead of VERSION %s; bump VERSION\n' "$highest_tag" "$version" >&2
	exit 1
fi

printf 'version ok: VERSION=%s >= highest tag %s\n' "$version" "$highest_tag"
