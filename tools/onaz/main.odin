// Entrypoint and top-level command dispatch for the onaz CLI.
package main

import "core:fmt"
import "core:os"
import onaz_version "onaz:version"

USAGE :: `onaz - Offline documentation and manual tool for the Onaz collection

Usage:
  onaz help | --help | -h
  onaz version | --version
  onaz docs [command] [args...]
  onaz man  [command] [args...]

Docs commands (also available under man):
  index                      Print the documentation home index (default)
  details <key>...           Print pages, packages, or llms files by key or alias
  pkg [filter]               List package groups or show one package
  packages [filter]          Alias for pkg
  search <query...>          Search pages and packages
  llms.txt                   Print the concise llms.txt index
  llms-full.txt              Print the complete llms.txt manual
  validate [--content-dir <dir>]
  check-examples [--content-dir <dir>]
  export [--content-dir <dir>] [--site-dir <dir>]
         [--llms-dir <dir>]
  codegen [--content-dir <dir>] [--out <path>]
  symbol <package>.<name>      Print one symbol entry read from lib/
  symbols <package> [--missing]
  check-symbols                Fail when checked packages lack comments

Read commands accept --content-dir <dir> to load live YAML instead of the
embedded catalog. Without it, the CLI reads no files from disk.
`

main :: proc() {
	code := run_cli(os.args[1:])
	if code != 0 {
		os.exit(code)
	}
}

// run_cli dispatches top-level commands and returns the process exit code.
@(require_results)
run_cli :: proc(args: []string) -> int {
	if len(args) == 0 {
		print_help()
		return 0
	}
	switch args[0] {
	case "help", "--help", "-h":
		print_help()
		return 0
	case "version", "--version":
		fmt.println("onaz", onaz_version.current())
		return 0
	case "docs", "man":
		return run_docs(args[1:])
	case:
		fmt.eprintfln("onaz: unknown command %s (try: onaz help)", args[0])
		return 2
	}
}

// print_help writes the concise CLI usage text.
print_help :: proc() {
	fmt.print(USAGE)
}
