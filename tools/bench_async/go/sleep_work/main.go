// Sleep-work case: format a text, then sleep.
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

func formatSum(id int) uint64 {
	text := fmt.Sprintf("user-%d score=%.3f", id, float64(id)*0.5+0.25)
	var sum uint64
	for i := 0; i < len(text); i++ {
		sum += uint64(text[i])
	}
	return sum
}

func sleepingWork(id int, sleepMs int, out chan<- uint64) {
	sum := formatSum(id)
	time.Sleep(time.Duration(sleepMs) * time.Millisecond)
	out <- sum
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	tasks := flag.Int("tasks", 100000, "goroutines")
	sleepMs := flag.Int("sleep-ms", 1000, "sleep per goroutine in ms")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick {
		if !seen["tasks"] {
			*tasks = 2000
		}
		if !seen["sleep-ms"] {
			*sleepMs = 10
		}
	}
	if *tasks < 0 || *sleepMs < 0 {
		fmt.Fprintln(os.Stderr, "sleep_work: bad --tasks or --sleep-ms value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	chans := make([]chan uint64, *tasks)
	for i := 0; i < *tasks; i++ {
		chans[i] = make(chan uint64, 1)
		go sleepingWork(i, *sleepMs, chans[i])
	}
	var checksum uint64
	for i := 0; i < *tasks; i++ {
		checksum += <-chans[i]
	}
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=sleep_work checksum=%d threads=%d quick=%d tasks=%d sleep_ms=%d vmhwm_kib=%d os_threads=%d\n",
		checksum, *threads, boolInt(*quick), *tasks, *sleepMs, vmhwmKib, osThreads)
}
