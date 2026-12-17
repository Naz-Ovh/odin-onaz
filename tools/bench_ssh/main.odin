// Dedicated onaz:net/ssh benchmark: in-place transport ciphers, in-memory
// key exchanges, and async net/loop SO_REUSEPORT 1-vs-N server scaling.
package bench_ssh

import "core:fmt"
import "core:os"

// Test-only Ed25519 host key from the net/ssh key vectors.
PEM_ED_NONE :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+wAAAJBtSC/xbUgv
8QAAAAtzc2gtZWQyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+w
AAAEBTr/QoyQ+W9xlJ1xzmirBCYtA+/ytpUeMKQmaURSPSkWNhfTXHhnmfLhSTMP/Njg0f
o/LrWRDnqtKmhGiwnnr7AAAAB3Rlc3QtZWQBAgMEBQY=
-----END OPENSSH PRIVATE KEY-----`

current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 {
			return 0
		}
		defer delete(data)
		needle := "VmHWM:"
		for i in 0 ..= len(data) - len(needle) {
			match := true
			for j in 0 ..< len(needle) {
				if data[i + j] != needle[j] {
					match = false
					break
				}
			}
			if !match {
				continue
			}
			k := i + len(needle)
			for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
				k += 1
			}
			v := 0
			for k < len(data) && data[k] >= '0' && data[k] <= '9' {
				v = v * 10 + int(data[k] - '0')
				k += 1
			}
			return v
		}
		return 0
	} else {
		return 0
	}
}

reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
	}
}

PEAK_COLUMN :: "VmHWM KiB"

main :: proc() {
	fmt.println("ssh benchmark: odin -o:speed, 16 KiB transport packets, in-memory KEX, async net/loop SO_REUSEPORT server")
	ok := run_cipher_benchmarks()
	if !run_kex_benchmarks() {
		ok = false
	}
	if !run_loop_benchmarks() {
		ok = false
	}
	peak := current_peak_rss_kb()
	if peak > 0 {
		fmt.printfln("Overall peak RSS (VmHWM): %d KiB (%.2f MiB)", peak, f64(peak) / 1024.0)
	} else {
		fmt.println("Overall peak RSS (VmHWM): n/a on this platform")
	}
	if !ok {
		fmt.eprintln("one or more ssh benchmark scenarios failed")
		os.exit(1)
	}
}
