// Idle case: sleep with nothing running, then end.
package main

import (
	"flag"
	"fmt"
	"os"
	"runtime"
	"strconv"
	"strings"
	"time"
)

func boolInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func firstInt(s string) int {
	fields := strings.Fields(s)
	if len(fields) == 0 {
		return -1
	}
	n, err := strconv.Atoi(fields[0])
	if err != nil {
		return -1
	}
	return n
}

func selfStatus() (int, int) {
	data, err := os.ReadFile("/proc/self/status")
	if err != nil {
		return -1, -1
	}
	vmhwmKib := -1
	osThreads := -1
	for _, line := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(line, "VmHWM:") {
			vmhwmKib = firstInt(line[len("VmHWM:"):])
		}
		if strings.HasPrefix(line, "Threads:") {
			osThreads = firstInt(line[len("Threads:"):])
		}
	}
	return vmhwmKib, osThreads
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	timeoutMs := flag.Int("timeout-ms", 5000, "sleep this many ms")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick && !seen["timeout-ms"] {
		*timeoutMs = 200
	}
	if *timeoutMs < 0 {
		fmt.Fprintln(os.Stderr, "idle: bad --timeout-ms value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	time.Sleep(time.Duration(*timeoutMs) * time.Millisecond)
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=idle checksum=%d threads=%d quick=%d timeout_ms=%d vmhwm_kib=%d os_threads=%d\n",
		*timeoutMs, *threads, boolInt(*quick), *timeoutMs, vmhwmKib, osThreads)
}
