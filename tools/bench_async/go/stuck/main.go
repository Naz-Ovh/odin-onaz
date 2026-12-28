// Stuck case: spinning goroutines must not stop the others from finishing before the exit.
package main

import (
	"flag"
	"fmt"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

const stuckTasks = 4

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

func spinForever() {
	for {
	}
}

func finishOne(finished *atomic.Int64) {
	finished.Add(1)
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	tasks := flag.Int("tasks", 1000, "finishing goroutines")
	timeoutMs := flag.Int("timeout-ms", 5000, "exit after this many ms")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick {
		if !seen["tasks"] {
			*tasks = 100
		}
		if !seen["timeout-ms"] {
			*timeoutMs = 200
		}
	}
	if *tasks < 0 || *timeoutMs < 0 {
		fmt.Fprintln(os.Stderr, "stuck: bad --tasks or --timeout-ms value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	var finished atomic.Int64
	for i := 0; i < stuckTasks; i++ {
		go spinForever()
	}
	for i := 0; i < *tasks; i++ {
		go finishOne(&finished)
	}
	time.Sleep(time.Duration(*timeoutMs) * time.Millisecond)
	done := finished.Load()
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=stuck checksum=%d threads=%d quick=%d tasks=%d stuck=%d timeout_ms=%d finished=%d vmhwm_kib=%d os_threads=%d\n",
		done, *threads, boolInt(*quick), *tasks, stuckTasks, *timeoutMs, done, vmhwmKib, osThreads)
	if done == int64(*tasks) {
		os.Exit(0)
	}
	os.Exit(3)
}
