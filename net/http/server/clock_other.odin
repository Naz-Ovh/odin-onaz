#+build !linux
package server

import "core:time"

@(private)
wall_unix_seconds :: proc "contextless" () -> i64 {
	return time.time_to_unix(time.now())
}
