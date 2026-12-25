// Synthetic fixtures and onaz:encoding/njson fixture structs for run.cjs.
package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"

@(private) TINY_SIZES := [?]int{32, 128, 512, 1024}

Header :: struct {
	name:  string `json:"name"`,
	value: string `json:"value"`,
}

Rate_Limit :: struct {
	rps:   f64 `json:"rps"`,
	burst: int `json:"burst"`,
}

Service_Limits :: struct {
	cpu_millis:         int `json:"cpu_millis"`,
	memory_mb:          int `json:"memory_mb"`,
	max_connections:    int `json:"max_connections"`,
	request_timeout_ms: int `json:"request_timeout_ms"`,
}

Tls_Config :: struct {
	enabled:     bool     `json:"enabled"`,
	cert_path:   string   `json:"cert_path"`,
	key_path:    string   `json:"key_path"`,
	min_version: string   `json:"min_version"`,
	ciphers:     []string `json:"ciphers"`,
}

Upstream :: struct {
	name:      string   `json:"name"`,
	url:       string   `json:"url"`,
	weight:    f64      `json:"weight"`,
	timeout_ms: int      `json:"timeout_ms"`,
	retries:   int      `json:"retries"`,
	headers:   []Header `json:"headers"`,
}

Network_Config :: struct {
	listen_host: string     `json:"listen_host"`,
	listen_port: u16        `json:"listen_port"`,
	tls:         Tls_Config `json:"tls"`,
	upstreams:   []Upstream `json:"upstreams"`,
}

Logging_Config :: struct {
	level:       string   `json:"level"`,
	format:      string   `json:"format"`,
	sample_rate: f64      `json:"sample_rate"`,
	fields:      []string `json:"fields"`,
}

Endpoint :: struct {
	path:       string     `json:"path"`,
	method:     string     `json:"method"`,
	auth:       bool       `json:"auth"`,
	rate_limit: Rate_Limit `json:"rate_limit"`,
	handlers:   []string   `json:"handlers"`,
}

Health_Check :: struct {
	path:                string `json:"path"`,
	interval_ms:         int    `json:"interval_ms"`,
	timeout_ms:          int    `json:"timeout_ms"`,
	unhealthy_threshold: int    `json:"unhealthy_threshold"`,
}

Feature_Flag :: struct {
	name:    string `json:"name"`,
	enabled: bool   `json:"enabled"`,
}

Nested_Config :: struct {
	service_name:  string         `json:"service_name"`,
	version:       string         `json:"version"`,
	replicas:      int            `json:"replicas"`,
	enabled:       bool           `json:"enabled"`,
	limits:        Service_Limits `json:"limits"`,
	network:       Network_Config `json:"network"`,
	logging:       Logging_Config `json:"logging"`,
	endpoints:     []Endpoint     `json:"endpoints"`,
	health_check:  Health_Check   `json:"health_check"`,
	feature_flags: []Feature_Flag `json:"feature_flags"`,
}

// Same fields and tags in reverse declaration order, for order-independence checks.
Nested_Config_Reversed :: struct {
	feature_flags: []Feature_Flag `json:"feature_flags"`,
	health_check:  Health_Check   `json:"health_check"`,
	endpoints:     []Endpoint     `json:"endpoints"`,
	logging:       Logging_Config `json:"logging"`,
	network:       Network_Config `json:"network"`,
	limits:        Service_Limits `json:"limits"`,
	enabled:       bool           `json:"enabled"`,
	replicas:      int            `json:"replicas"`,
	version:       string         `json:"version"`,
	service_name:  string         `json:"service_name"`,
}

Flat_Record :: struct {
	id:     i64    `json:"id"`,
	name:   string `json:"name"`,
	active: bool   `json:"active"`,
	score:  f64    `json:"score"`,
	tag:    string `json:"tag"`,
}

Bench_Entry :: struct {
	id:       i64    `json:"id"`,
	name:     string `json:"name"`,
	host:     string `json:"host"`,
	port:     u16    `json:"port"`,
	weight:   f64    `json:"weight"`,
	enabled:  bool   `json:"enabled"`,
	protocol: string `json:"protocol"`,
}

Bench_Config :: struct {
	version: string        `json:"version"`,
	threads: int           `json:"threads"`,
	entries: []Bench_Entry `json:"entries"`,
}


@(private, require_results)
build_bench_config :: proc(alloc: runtime.Allocator) -> Bench_Config {
	cfg := Bench_Config{
		version = "2.1.0",
		threads = 16,
		entries = make([]Bench_Entry, 1000, alloc),
	}
	for i in 0 ..< 1000 {
		cfg.entries[i] = Bench_Entry{
			id       = i64(1000 + i),
			name     = fmt.aprintf("mirror-node-%04d", i, allocator = alloc),
			host     = fmt.aprintf("cdn%02d.example.org", i % 32, allocator = alloc),
			port     = u16(8000 + (i % 1000)),
			weight   = 1.25 + f64(i % 10) * 0.5,
			enabled  = (i % 3) != 0,
			protocol = "https" if (i % 2) == 0 else "http3",
		}
	}
	return cfg
}

@(private, require_results)
build_nested_config :: proc(alloc: runtime.Allocator, small := false) -> Nested_Config {
	upstream_count := 1 if small else 8
	endpoint_count := 1 if small else 32
	flag_count := 1 if small else 8
	cfg := Nested_Config{
		service_name = "checkout-gateway",
		version = "2.4.1",
		replicas = 6,
		enabled = true,
		limits = Service_Limits{2000, 4096, 50000, 3000},
	}
	ciphers := make([]string, 2, alloc)
	ciphers[0] = "TLS_AES_256_GCM_SHA384"
	ciphers[1] = "TLS_CHACHA20_POLY1305_SHA256"
	cfg.network = Network_Config{
		listen_host = "0.0.0.0",
		listen_port = 8443,
		tls = Tls_Config{
			enabled = true,
			cert_path = "/etc/checkout/tls/cert.pem",
			key_path = "/etc/checkout/tls/key.pem",
			min_version = "TLSv1.3",
			ciphers = ciphers,
		},
		upstreams = make([]Upstream, upstream_count, alloc),
	}
	for i in 0 ..< len(cfg.network.upstreams) {
		headers := make([]Header, 2, alloc)
		headers[0] = Header{"X-Service", "checkout"}
		headers[1] = Header{"X-Region", fmt.aprintf("eu-west-%d", i % 3 + 1, allocator = alloc)}
		cfg.network.upstreams[i] = Upstream{
			name = fmt.aprintf("payments-%02d", i, allocator = alloc),
			url = fmt.aprintf("https://payments-%02d.internal:8443/v2", i, allocator = alloc),
			weight = 0.25 + f64(i % 4) * 0.25,
			timeout_ms = 250 + i * 50,
			retries = i % 3,
			headers = headers,
		}
	}
	log_fields := make([]string, 4, alloc)
	log_fields[0] = "service"
	log_fields[1] = "trace_id"
	log_fields[2] = "request_id"
	log_fields[3] = "latency_ms"
	cfg.logging = Logging_Config{
		level = "info",
		format = "json",
		sample_rate = 0.1,
		fields = log_fields,
	}
	cfg.endpoints = make([]Endpoint, endpoint_count, alloc)
	methods := [?]string{"GET", "POST", "PUT", "DELETE"}
	for i in 0 ..< len(cfg.endpoints) {
		handlers := make([]string, 2, alloc)
		handlers[0] = fmt.aprintf("validate_%02d", i % 7, allocator = alloc)
		handlers[1] = fmt.aprintf("process_%02d", i % 5, allocator = alloc)
		cfg.endpoints[i] = Endpoint{
			path = fmt.aprintf("/api/v1/resource-%02d", i, allocator = alloc),
			method = methods[i % len(methods)],
			auth = (i % 3) != 0,
			rate_limit = Rate_Limit{rps = 50.0 + f64(i % 5) * 25.0, burst = 20 + i},
			handlers = handlers,
		}
	}
	cfg.health_check = Health_Check{
		path = "/healthz",
		interval_ms = 5000,
		timeout_ms = 1000,
		unhealthy_threshold = 3,
	}
	cfg.feature_flags = make([]Feature_Flag, flag_count, alloc)
	for i in 0 ..< len(cfg.feature_flags) {
		cfg.feature_flags[i] = Feature_Flag{
			name = fmt.aprintf("flag_%02d", i, allocator = alloc),
			enabled = (i % 2) == 0,
		}
	}
	return cfg
}

@(private, require_results)
build_reversed_config :: proc(cfg: Nested_Config) -> Nested_Config_Reversed {
	return Nested_Config_Reversed{
		feature_flags = cfg.feature_flags,
		health_check = cfg.health_check,
		endpoints = cfg.endpoints,
		logging = cfg.logging,
		network = cfg.network,
		limits = cfg.limits,
		enabled = cfg.enabled,
		replicas = cfg.replicas,
		version = cfg.version,
		service_name = cfg.service_name,
	}
}

@(private, require_results)
build_flat_records :: proc(alloc: runtime.Allocator, count := 1000) -> []Flat_Record {
	records := make([]Flat_Record, count, alloc)
	for i in 0 ..< len(records) {
		records[i] = Flat_Record{
			id = i64(5000 + i),
			name = fmt.aprintf("record-%04d", i, allocator = alloc),
			active = (i % 4) != 0,
			score = 12.5 + f64(i % 11) * 0.25,
			tag = fmt.aprintf("group-%02d", i % 24, allocator = alloc),
		}
	}
	return records
}

@(private, require_results)
write_fixture :: proc(dir, name: string, data: []u8, alloc: runtime.Allocator) -> bool {
	path := fmt.aprintf("%s/%s", dir, name, allocator = alloc)
	if err := os.write_entire_file(path, data); err != nil {
		fmt.eprintfln("bench_njson: cannot write %s: %v", path, err)
		return false
	}
	return true
}

@(private, require_results)
make_tiny_doc :: proc(size: int, alloc: runtime.Allocator) -> []u8 {
	prefix := `{"id":1,"ok":true,"s":"`
	suffix := `"}`
	doc := make([]u8, size, alloc)
	for i in 0 ..< len(prefix) {
		doc[i] = prefix[i]
	}
	pad := size - len(prefix) - len(suffix)
	for i in 0 ..< pad {
		doc[len(prefix) + i] = 'x'
	}
	for i in 0 ..< len(suffix) {
		doc[size - len(suffix) + i] = suffix[i]
	}
	return doc
}

@(private)
write_count_fixtures :: proc(dir: string, alloc: runtime.Allocator) -> bool {
	count_dir := fmt.aprintf("%s/count", dir, allocator = alloc)
	if err := os.make_directory_all(count_dir); err != nil && err != .Exist { return false }
	small_docs := [?]struct{name: string, text: string}{
		{"twitter.json", `{"id":1,"text":"hi\n","tags":["a","b"],"ok":true}`},
		{"citm_catalog.json", `{"event":1,"name":"x","prices":[10.5,20.5],"sold":false}`},
		{"canada.json", `{"type":"Polygon","coords":[[-75.0,45.0],[-75.5,45.5]]}`},
		{"gsoc-2018.json", `{"id":2,"org":"os","years":[2018,2019],"active":true}`},
		{"book.json", `{"title":"b","author":"a","pages":32,"ok":true}`},
		{"bench_config.json", `{"version":"2","threads":2,"entries":[{"id":1,"port":80,"ok":false}]}`},
	}
	for doc in small_docs {
		if !write_fixture(count_dir, doc.name, transmute([]u8)doc.text, alloc) { return false }
	}
	nested := build_nested_config(alloc, true)
	nbytes, nerr := json.marshal(nested, {spec = .JSON}, alloc)
	if nerr != nil || !write_fixture(count_dir, "nested_config.json", nbytes, alloc) { return false }
	reversed := build_reversed_config(nested)
	rbytes, rerr := json.marshal(reversed, {spec = .JSON}, alloc)
	if rerr != nil || !write_fixture(count_dir, "nested_config_reversed.json", rbytes, alloc) { return false }
	flat := build_flat_records(alloc, 4)
	fbytes, ferr := json.marshal(flat, {spec = .JSON}, alloc)
	if ferr != nil || !write_fixture(count_dir, "flat_records.json", fbytes, alloc) { return false }

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 1024, alloc)
	strings.write_byte(&sb, '{')
	for i in 0 ..< 8 {
		if i > 0 { strings.write_byte(&sb, ',') }
		fmt.sbprintf(&sb, `"key_%05d":%d`, i, i * 37)
	}
	strings.write_byte(&sb, '}')
	if !write_fixture(count_dir, "map_10k.json", transmute([]u8)strings.to_string(sb), alloc) { return false }

	sb = {}
	strings.builder_init_len_cap(&sb, 0, 1024, alloc)
	strings.write_byte(&sb, '[')
	for i in 0 ..< 8 {
		if i > 0 { strings.write_byte(&sb, ',') }
		fmt.sbprintf(&sb, `"s%05d\n\t\"q\"\\\u00e9\u4e2d\uD83D\uDE00"`, i)
	}
	strings.write_byte(&sb, ']')
	if !write_fixture(count_dir, "escaped_strings.json", transmute([]u8)strings.to_string(sb), alloc) { return false }

	for size in TINY_SIZES {
		tiny := make_tiny_doc(size, alloc)
		name := fmt.aprintf("tiny_%d.json", size, allocator = alloc)
		if !write_fixture(count_dir, name, tiny, alloc) { return false }
	}
	return true
}

@(private)
write_fixtures :: proc(dir: string) -> int {
	if err := os.make_directory_all(dir); err != nil && err != .Exist {
		fmt.eprintfln("bench_njson: cannot create %s: %v", dir, err)
		return 1
	}
	arena: vmem.Arena
	if err := vmem.arena_init_growing(&arena); err != nil {
		fmt.eprintln("bench_njson: fixture arena init failed")
		return 1
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	bc := build_bench_config(alloc)
	bbytes, berr := json.marshal(bc, {spec = .JSON}, alloc)
	if berr != nil || !write_fixture(dir, "bench_config.json", bbytes, alloc) { return 1 }

	nested := build_nested_config(alloc)
	nbytes, nerr := json.marshal(nested, {spec = .JSON}, alloc)
	if nerr != nil || !write_fixture(dir, "nested_config.json", nbytes, alloc) { return 1 }

	reversed := build_reversed_config(nested)
	rbytes, rerr := json.marshal(reversed, {spec = .JSON}, alloc)
	if rerr != nil || !write_fixture(dir, "nested_config_reversed.json", rbytes, alloc) { return 1 }

	flat := build_flat_records(alloc)
	fbytes, ferr := json.marshal(flat, {spec = .JSON}, alloc)
	if ferr != nil || !write_fixture(dir, "flat_records.json", fbytes, alloc) { return 1 }

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 256 * 1024, alloc)
	strings.write_byte(&sb, '{')
	for i in 0 ..< 10000 {
		if i > 0 { strings.write_byte(&sb, ',') }
		fmt.sbprintf(&sb, `"key_%05d":%d`, i, i * 37)
	}
	strings.write_byte(&sb, '}')
	if !write_fixture(dir, "map_10k.json", transmute([]u8)strings.to_string(sb), alloc) { return 1 }

	sb = {}
	strings.builder_init_len_cap(&sb, 0, 512 * 1024, alloc)
	strings.write_byte(&sb, '[')
	for i in 0 ..< 10000 {
		if i > 0 { strings.write_byte(&sb, ',') }
		fmt.sbprintf(&sb, `"s%05d\n\t\"q\"\\\u00e9\u4e2d\uD83D\uDE00"`, i)
	}
	strings.write_byte(&sb, ']')
	if !write_fixture(dir, "escaped_strings.json", transmute([]u8)strings.to_string(sb), alloc) { return 1 }

	for size in TINY_SIZES {
		tiny := make_tiny_doc(size, alloc)
		name := fmt.aprintf("tiny_%d.json", size, allocator = alloc)
		if !write_fixture(dir, name, tiny, alloc) { return 1 }
	}
	if !write_count_fixtures(dir, alloc) { return 1 }
	return 0
}

