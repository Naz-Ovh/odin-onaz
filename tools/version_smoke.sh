#!/bin/sh
# Smoke-test exact CLI version output against the repository-root VERSION file.
# Usage: tools/version_smoke.sh <onaz-binary> <abigen-binary>
set -eu

if [ "$#" -ne 2 ]; then
	echo "usage: $0 <onaz-binary> <abigen-binary>" >&2
	exit 2
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
version_file="$script_dir/../VERSION"
version=$(cat "$version_file")
version=$(printf %s "$version" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
if [ -z "$version" ]; then
	echo "FAIL: $version_file is empty" >&2
	exit 1
fi

check_tool() {
	name=$1
	binary=$2
	expected="$name $version"
	for arg in version --version; do
		actual=$("$binary" "$arg")
		actual=${actual%"$(printf '\r')"}
		if [ "$actual" != "$expected" ]; then
			echo "FAIL: $binary $arg printed '$actual', expected '$expected'" >&2
			exit 1
		fi
		echo "ok: $binary $arg -> $actual"
	done
}

check_tool onaz "$1"
check_tool abigen "$2"
