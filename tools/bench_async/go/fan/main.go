// Fan case: a binary tree of goroutines, each sums its two children.
package main

import (
	"flag"
	"fmt"
	"os"
	"runtime"
	"strconv"
	"strings"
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

func fanNode(depth int, v uint64) uint64 {
	if depth <= 0 {
		return v + 1
	}
	left := make(chan uint64, 1)
	right := make(chan uint64, 1)
	go func() { left <- fanNode(depth-1, v*2+1) }()
	go func() { right <- fanNode(depth-1, v*2+2) }()
	return <-left + <-right
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	depth := flag.Int("depth", 18, "tree depth")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick && !seen["depth"] {
		*depth = 10
	}
	if *depth < 0 {
		fmt.Fprintln(os.Stderr, "fan: bad --depth value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	checksum := fanNode(*depth, 0)
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=fan checksum=%d threads=%d quick=%d depth=%d vmhwm_kib=%d os_threads=%d\n",
		checksum, *threads, boolInt(*quick), *depth, vmhwmKib, osThreads)
}
