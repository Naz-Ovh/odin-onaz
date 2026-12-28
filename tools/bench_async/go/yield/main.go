// Yield case: many goroutines each give up the CPU many times and return a fixed sum.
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

func yieldingValue(seed uint64, yields int, out chan<- uint64) {
	acc := seed + 1
	for j := 0; j < yields; j++ {
		runtime.Gosched()
		acc += uint64(j)
	}
	out <- acc
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	tasks := flag.Int("tasks", 1000, "goroutines")
	yields := flag.Int("yields", 1000, "Gosched calls per goroutine")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick {
		if !seen["tasks"] {
			*tasks = 100
		}
		if !seen["yields"] {
			*yields = 100
		}
	}
	if *tasks < 0 || *yields < 0 {
		fmt.Fprintln(os.Stderr, "yield: bad --tasks or --yields value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	chans := make([]chan uint64, *tasks)
	for i := 0; i < *tasks; i++ {
		chans[i] = make(chan uint64, 1)
		go yieldingValue(uint64(i), *yields, chans[i])
	}
	var checksum uint64
	for i := 0; i < *tasks; i++ {
		checksum += <-chans[i]
	}
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=yield checksum=%d threads=%d quick=%d tasks=%d yields=%d vmhwm_kib=%d os_threads=%d\n",
		checksum, *threads, boolInt(*quick), *tasks, *yields, vmhwmKib, osThreads)
}
