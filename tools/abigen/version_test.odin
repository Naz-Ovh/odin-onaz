package main

import "core:strings"
import "core:testing"
import onaz_version "onaz:version"

@(private)
ROOT_VERSION_FILE :: #load("../../VERSION", string)

@(test)
test_current_matches_root_version :: proc(t: ^testing.T) {
	expected := strings.trim_space(ROOT_VERSION_FILE)
	testing.expect_value(t, onaz_version.current(), expected)
	testing.expect_value(t, expected, strings.trim_space(expected))
	testing.expect(t, len(expected) > 0)
}

@(test)
test_run_cli_version_commands :: proc(t: ^testing.T) {
	testing.expect(t, run_cli([]string{"version"}))
	testing.expect(t, run_cli([]string{"--version"}))
	testing.expect(t, run_cli([]string{"--", "version"}))
	testing.expect(t, !version_args([]string{"version", "extra"}))
	testing.expect(t, !version_args([]string{}))
	testing.expect(t, !run_cli([]string{}))
}
