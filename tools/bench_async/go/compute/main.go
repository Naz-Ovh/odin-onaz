// Compute case: heavy goroutines run while a sleeper goroutine records its sleep lateness.
package main

import (
	"flag"
	"fmt"
	"os"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

const maxSamples = 100000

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

type sleeperProbe struct {
	done    atomic.Bool
	samples []int64
	count   int
}

func heavyPart(seed uint64, iters int, out chan<- uint64) {
	x := seed
	for i := 0; i < iters; i++ {
		x ^= x << 13
		x ^= x >> 7
		x ^= x << 17
	}
	out <- x
}

func sleeperRun(probe *sleeperProbe, out chan<- int) {
	for !probe.done.Load() && probe.count < len(probe.samples) {
		started := time.Now()
		time.Sleep(time.Millisecond)
		lateNs := time.Since(started).Nanoseconds() - int64(time.Millisecond)
		if lateNs < 0 {
			lateNs = 0
		}
		probe.samples[probe.count] = lateNs
		probe.count++
	}
	out <- probe.count
}

func percentile(sorted []int64, pct int) int64 {
	if len(sorted) == 0 {
		return 0
	}
	return sorted[(pct*(len(sorted)-1))/100]
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	parts := flag.Int("parts", 64, "heavy goroutines")
	iters := flag.Int("iters", 20000000, "iterations per heavy part")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick {
		if !seen["parts"] {
			*parts = 8
		}
		if !seen["iters"] {
			*iters = 200000
		}
	}
	if *parts < 0 || *iters < 0 {
		fmt.Fprintln(os.Stderr, "compute: bad --parts or --iters value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	probe := &sleeperProbe{samples: make([]int64, maxSamples)}
	sleeperCh := make(chan int, 1)
	go sleeperRun(probe, sleeperCh)
	chans := make([]chan uint64, *parts)
	for i := 0; i < *parts; i++ {
		chans[i] = make(chan uint64, 1)
		seed := (uint64(i+1) * 0x9E3779B97F4A7C15) ^ 0xA0761D6478BD642F
		go heavyPart(seed, *iters, chans[i])
	}
	var checksum uint64
	for i := 0; i < *parts; i++ {
		checksum += <-chans[i]
	}
	probe.done.Store(true)
	samplesCount := <-sleeperCh
	samples := probe.samples[:samplesCount]
	sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
	var maxNs int64
	if len(samples) > 0 {
		maxNs = samples[len(samples)-1]
	}
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=compute checksum=%d threads=%d quick=%d parts=%d iters=%d samples=%d p50_ns=%d p99_ns=%d max_ns=%d vmhwm_kib=%d os_threads=%d\n",
		checksum, *threads, boolInt(*quick), *parts, *iters, samplesCount,
		percentile(samples, 50), percentile(samples, 99), maxNs, vmhwmKib, osThreads)
}
