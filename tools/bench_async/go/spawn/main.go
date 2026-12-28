// Spawn case: start empty goroutines one after another, then in groups, and sum the results.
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

func taskValue(v uint64, out chan<- uint64) {
	out <- v + 1
}

func main() {
	threads := flag.Int("threads", 0, "runtime threads; 0 means all")
	quick := flag.Bool("quick", false, "small sizes")
	n := flag.Int("n", 1000000, "sequential and grouped tasks")
	group := flag.Int("group", 1000, "group size")
	flag.Parse()
	seen := map[string]bool{}
	flag.Visit(func(f *flag.Flag) { seen[f.Name] = true })
	if *quick {
		if !seen["n"] {
			*n = 2000
		}
		if !seen["group"] {
			*group = 100
		}
	}
	if *n < 0 || *group < 1 {
		fmt.Fprintln(os.Stderr, "spawn: bad --n or --group value")
		os.Exit(2)
	}
	if *threads > 0 {
		runtime.GOMAXPROCS(*threads)
	}
	var checksum uint64
	for i := 0; i < *n; i++ {
		ch := make(chan uint64, 1)
		go taskValue(uint64(i), ch)
		checksum += <-ch
	}
	chans := make([]chan uint64, *group)
	done := 0
	for done < *n {
		count := *group
		if *n-done < count {
			count = *n - done
		}
		for j := 0; j < count; j++ {
			chans[j] = make(chan uint64, 1)
			go taskValue(uint64(done+j), chans[j])
		}
		for j := 0; j < count; j++ {
			checksum += <-chans[j]
		}
		done += count
	}
	vmhwmKib, osThreads := selfStatus()
	fmt.Printf("result case=spawn checksum=%d threads=%d quick=%d n=%d group=%d vmhwm_kib=%d os_threads=%d\n",
		checksum, *threads, boolInt(*quick), *n, *group, vmhwmKib, osThreads)
}
