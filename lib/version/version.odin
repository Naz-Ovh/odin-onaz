// Single source of truth for the Onaz collection version.
package onaz_version

import "core:strings"

@(private)
RAW_VERSION_FILE :: #load("../../VERSION", string)

// Returns the trimmed contents of the repository-root VERSION file.
current :: proc() -> string {
	return strings.trim_space(RAW_VERSION_FILE)
}
