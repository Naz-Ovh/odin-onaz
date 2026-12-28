#+build !linux
package main

import "core:fmt"
import "core:os"

// main says why this benchmark does not run here: it measures with Linux system calls.
main :: proc() {
	fmt.eprintln("this benchmark runs on Linux only")
	os.exit(1)
}
