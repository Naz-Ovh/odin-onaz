package main

import docs_ir "../docs_ir"

@(private)
_docs_ir_arr_1 := [?]string{
	"index",
}

@(private)
_docs_ir_arr_2 := [?]string{
	"paradigm",
	"quickstart",
	"ui",
	"net",
	"db",
	"encoding",
	"crypto",
	"pack",
	"benchmarks",
	"agents",
}

@(private)
_docs_ir_arr_3 := [?]string{
	"Caller-owned memory: storage is passed in slabs, buffers or arenas; library packages never use context.temp_allocator.",
	"Sans-I/O by default: protocol, parser and codec cores own no sockets, threads or clocks; thin drivers connect them to onaz:net/loop or core:net.",
	"Immediate-style calls over a retained tree: each build mutates the retained UI tree, and one layout, hit-test and paint pass runs per frame.",
	"Explicit frame handshakes: dispatch, frame_begin, build, frame_end, present and context_present_ack; build returns are provisional until commit.",
	"Zero idle cost: block on OS events, allocate work state on demand, and release it when done.",
	"Data-oriented layout: flat arrays, tagged unions and enums over OOP or vtables, with compile-time platform boundaries.",
	"Native per-OS features: Win32 and IOCP on Windows; Wayland only on Linux; no GTK, Qt, SDL, Electron or WebView.",
	"Measured gates: just check, just test, just check-cross and just check-wasm cover every package.",
}

@(private)
_docs_ir_arr_4: [10]docs_ir.Card_Item

@(private)
_docs_ir_arr_5: [8]docs_ir.Tree_Node

@(private)
_docs_ir_arr_6: [4]docs_ir.Tree_Node

@(private)
_docs_ir_arr_7: [3]docs_ir.Tree_Node

@(private)
_docs_ir_arr_8: [6]docs_ir.Tree_Node

@(private)
_docs_ir_arr_9: [16]docs_ir.Block

@(private)
_docs_ir_arr_10 := [?]string{
	"architecture",
	"rules",
}

@(private)
_docs_ir_arr_11 := [?]string{
	"overview",
	"quickstart",
	"ui",
	"net",
	"db",
	"agents",
}

@(private)
_docs_ir_arr_12 := [?]string{
	"Allocating procs accept allocator := context.allocator and pair resources with an immediate defer.",
	"I/O buffers are fixed and reused; no heap allocation per received packet.",
	"Make T{} a valid initial state; support zero-init contexts and handles.",
	"Enable mem.Tracking_Allocator under when ODIN_DEBUG during development.",
	"Wipe secrets with mem.zero_explicit after use; packages clear their own temporary key material.",
}

@(private)
_docs_ir_arr_13 := [?]string{
	"Cross the core/driver boundary once per buffer, never per byte.",
	"Make no copies and no allocation per event; events borrow the receive buffer until the next feed.",
	"Benchmark each core alone and through each driver.",
	"The existing TLS packages own their socket; a sans-I/O TLS core is crypto/tls (TLS 1.3).",
}

@(private)
_docs_ir_arr_14 := [?]string{
	"dispatch: host events are dispatched against the last committed rects before frame_begin; input never touches a half-built frame.",
	"frame_begin: bind the surface, device size and permille scale, then build with widget calls.",
	"frame_end: returns (committed, err); on success it commits the tree and paints damage rects; on failure it rolls back and leaves the previous tree, rects, damage and strings untouched.",
	"present: the host presents the surface; frame_end itself never presents.",
	"ack: call context_present_ack after presenting (true) or cancelling the buffer (false) before the next dispatch or frame_begin.",
}

@(private)
_docs_ir_arr_15: [4]docs_ir.Do_Dont_Item

@(private)
_docs_ir_arr_16: [1]docs_ir.Block

@(private)
_docs_ir_arr_17: [1]docs_ir.Block

@(private)
_docs_ir_arr_18: [1]docs_ir.Block

@(private)
_docs_ir_arr_19: [1]docs_ir.Block

@(private)
_docs_ir_arr_20: [4]docs_ir.Accordion_Item

@(private)
_docs_ir_arr_21 := [?]string{
	"Approach",
	"Typical model",
	"How Onaz differs",
}

@(private)
_docs_ir_arr_22 := [?]string{
	"Dear ImGui",
	"Immediate-mode calls usually feed an internal draw list, with state and rendering conventions supplied by the library or its backends.",
	"Onaz calls also build from scratch each frame, but the result is a retained tree with staged/committed frames, caller-owned slabs, a headless core and damage-only paint into a caller canvas. Side effects wait for commit.",
}

@(private)
_docs_ir_arr_23 := [?]string{
	"Retained GUI toolkits",
	"The toolkit owns the widget tree, object model, event loop and often the windowing stack.",
	"Onaz retains the tree internally but the caller owns storage, the loop, theme and surface. Widget calls are immediate-style, layout/hit-test/focus run once per frame, and there are no vtables or hidden threads.",
}

@(private)
_docs_ir_arr_24 := [?]string{
	"Odin standard library",
	"Provides general building blocks and platform primitives such as core:net, core:encoding/json and core:crypto.",
	"Onaz adds collection packages over those primitives: sans-I/O protocol cores with async and blocking drivers, pure-Odin encoders and crypto, a headless UI core, and native per-OS backends selected at compile time.",
}

@(private)
_docs_ir_arr_25 := [?][]string{
	_docs_ir_arr_22[:],
	_docs_ir_arr_23[:],
	_docs_ir_arr_24[:],
}

@(private)
_docs_ir_arr_26 := [?]string{
	"Term",
	"Meaning",
}

@(private)
_docs_ir_arr_27 := [?]string{
	"Node",
	"One retained UI entry stored in the caller-owned nodes slab, addressed by a generational handle during a frame.",
}

@(private)
_docs_ir_arr_28 := [?]string{
	"Frame",
	"One begin-to-end build of the UI tree, ending in a commit or rollback.",
}

@(private)
_docs_ir_arr_29 := [?]string{
	"Commit",
	"The successful outcome of frame_end that swaps staged storage and publishes the new tree and painted rects.",
}

@(private)
_docs_ir_arr_30 := [?]string{
	"Damage",
	"A set of device-pixel rectangles that changed and must be repainted or presented.",
}

@(private)
_docs_ir_arr_31 := [?]string{
	"Host",
	"The application-side code that owns the event loop, dispatch, surface presentation and acknowledgement.",
}

@(private)
_docs_ir_arr_32 := [?]string{
	"Overlay",
	"A floating control painted by onaz:ui/overlay over a committed base frame, such as menus, selects, popovers and popups.",
}

@(private)
_docs_ir_arr_33 := [?]string{
	"Scale in permille",
	"The frame scale where 1000 means 1x, used to convert logical pixels to device pixels.",
}

@(private)
_docs_ir_arr_34 := [?]string{
	"Token",
	"A caller-owned colour or metric field in onaz:ui/theme that widgets read instead of hard-coding values.",
}

@(private)
_docs_ir_arr_35 := [?][]string{
	_docs_ir_arr_27[:],
	_docs_ir_arr_28[:],
	_docs_ir_arr_29[:],
	_docs_ir_arr_30[:],
	_docs_ir_arr_31[:],
	_docs_ir_arr_32[:],
	_docs_ir_arr_33[:],
	_docs_ir_arr_34[:],
}

@(private)
_docs_ir_arr_36: [36]docs_ir.Block

@(private)
_docs_ir_arr_37 := [?]string{
	"install",
	"setup",
}

@(private)
_docs_ir_arr_38 := [?]string{
	"overview",
	"paradigm",
	"benchmarks",
}

@(private)
_docs_ir_arr_39 := [?]string{
	"just check: type-check every package for the host OS with the strict vet flags.",
	"just test: run every package test with the strict vet flags and ODIN_TEST_FAIL_ON_BAD_MEMORY=true.",
	"just check-cross: type-check every package for windows_amd64 and darwin_arm64.",
	"just check-wasm: type-check the named WASM-safe pure packages for js_wasm32 with -no-entry-point, excluding test files and native-only file helpers.",
}

@(private)
_docs_ir_arr_40: [2]docs_ir.Block

@(private)
_docs_ir_arr_41: [2]docs_ir.Block

@(private)
_docs_ir_arr_42: [2]docs_ir.Block

@(private)
_docs_ir_arr_43: [3]docs_ir.Tab_Item

@(private)
_docs_ir_arr_44: [22]docs_ir.Block

@(private)
_docs_ir_arr_45: [3]docs_ir.Page

@(private)
_docs_ir_arr_46 := [?]string{
	"widgets",
	"theme",
}

@(private)
_docs_ir_arr_47 := [?]string{
	"paradigm",
	"net",
	"benchmarks",
}

@(private)
_docs_ir_arr_48 := [?]string{
	"Text is supplied by the host through ui.Text_Iface in device pixels; the core scales theme.font_size first.",
	"Storage is fixed at init: nodes slab, equal-length strings_a/strings_b ping-pong halves, damage rects and optional measure/paragraph caches.",
	"Steady-state layout uses no heap allocation; nothing is freed by the core, and context_reset rewinds storage for reuse.",
	"Optional caller-owned animations use a fixed side pool, Config.anims and context_tick; nil storage keeps the settled look.",
	"Accessibility is opt-in with a preorder A11y_Node snapshot, frame diffs and a11y_invoke actions; the zero value costs nothing.",
	"Overlays live in sibling subpackages and are painted by the host over the committed base frame.",
}

@(private)
_docs_ir_arr_49 := [?]string{
	"All tokens stay overridable after init/init_dark: bg, surface, text, muted, accent, accent_text, border, hover, pressed, focus, selection, track, thumb, disabled, plus optional extended tokens such as border_bottom, disabled_bg, danger_bg/danger_text/danger_border and UIS refresh tokens.",
	"theme.set_accent derives accent_text through theme.on_accent_ink (white or black, whichever contrasts more); theme.contrast_ratio exposes the WCAG ratio.",
	"No widget hard-codes a colour or size; unset optional tokens fall back to border/surface/text.",
}

@(private)
_docs_ir_arr_50 := [?]string{
	"dispatch host events (pointer/key/text/wheel/IME) against the last committed rects before frame_begin.",
	"frame_begin -> widget calls -> frame_end returns (committed, err). Build returns are provisional; a rolled-back frame leaves previous tree, rects, damage and committed strings untouched.",
	"frame_end paints damage rects into the surface and arms an acknowledgement gate; it never presents.",
	"context_present_ack(true) after presenting releases the gate; context_present_ack(false) retains all unpresented damage; true after a paint error retains only failed rects.",
	"When switching to a fresh/cleared buffer (new surface, resize realloc, first frame), call context_damage_all before frame_begin; context_theme_changed does the same after theme mutations.",
	"context_next_frame_at returns (at_ms, active); (0, false) means idle with no timer armed.",
	"frame_begin accepts the scale in permille (1000 = 1x); scale_px converts logical pixels to device pixels rounding halves up with minimum 1.",
}

@(private)
_docs_ir_arr_51: [3]docs_ir.Do_Dont_Item

@(private)
_docs_ir_arr_52: [26]docs_ir.Block

@(private)
_docs_ir_arr_53 := [?]string{
	"http",
	"ws",
	"loop",
	"ssh",
}

@(private)
_docs_ir_arr_54 := [?]string{
	"paradigm",
	"crypto",
	"benchmarks",
}

@(private)
_docs_ir_arr_55 := [?]string{
	"Cross the core/driver boundary once per buffer, never per byte.",
	"Make no copies and no allocation per event; copy only when the callback must keep bytes beyond its borrow.",
	"Benchmark each core alone and through each driver.",
	"Existing TLS packages own a socket; a sans-I/O TLS core is onaz:crypto/tls (TLS 1.3), with onaz:crypto/tls12 as the socket-shaped TLS 1.2 client.",
}

@(private)
_docs_ir_arr_56 := [?]string{
	"The backend owns descriptors, readiness, wakeup, timers and syscalls; the core owns generation checks, callbacks, writes, deadlines and reclamation.",
	"loop_wakeup and loop_defer are the only cross-thread entry points; wakeups coalesce and the bounded defer queue holds 256 FIFO jobs.",
	"on_data receives a mutable borrow of the loop's 512 KiB buffer with 32 bytes of padding on both sides; write batches in a 16 KiB cork during the callback.",
	"listen supports reuse_port; accepted connections inherit TCP_NODELAY. listen_unix and connect_unix handle AF_UNIX stream paths on supported platforms.",
	"Idle sockets hold no queue memory; storage_bytes reports native record, aligned stride and total loop storage for budgeting.",
	"Idle RAM is 64.10 B/endpoint measured over 10,000 connections (64 B slot, 64 B stride; 91.88 B/endpoint including the loop).",
}

@(private)
_docs_ir_arr_57: [23]docs_ir.Block

@(private)
_docs_ir_arr_58 := [?]string{
	"sql",
	"sqlite",
	"postgres",
	"mysql",
	"turso",
}

@(private)
_docs_ir_arr_59 := [?]string{
	"encoding",
	"benchmarks",
}

@(private)
_docs_ir_arr_60 := [?]string{
	"Tagged unions, zero vtables: Conn is union { ^postgres.Conn, ^mysql.Conn, ^sqlite.DB, ^turso.Conn }; Stmt and Row are manual tagged unions and Rows/Struct_Plan carry native variants. No procedure-pointer table or virtual dispatch exists.",
	"One switch per real-work call: exec, exec_params, prepare, step, bind_params, tx_*, with_transaction, query_all, query_all_struct, query_one_struct and scan_* each dispatch on their tagged driver once.",
	"Borrowed rows: low-tier Row views read column text/blob slices straight from native statement buffers for the current row; bytes copy only when the caller asks for *_owned.",
	"Placeholder translation once: PostgreSQL SQL with portable ? rewrites to $1, $2, ... once at prepare time (or once per one-shot call because the blocking driver has no persistent statement handle). MySQL, SQLite and Turso receive SQL unchanged.",
	"No temp allocator: library code uses explicit allocators and defer frees; context.temp_allocator never appears.",
}

@(private)
_docs_ir_arr_61 := [?]string{
	"VFS is a tagged union over Memory_VFS and File_VFS: no procedure-pointer tables and no foreign code.",
	"Commit protocol writes a SQLite-format rollback journal, syncs it, writes dirty pages, syncs the database, then removes the journal.",
	"Not yet implemented: WAL commit mode, partial/expression/DESC indexes, triggers, views, ON CONFLICT upserts, INSERT ... SELECT, RETURNING, and column constraint enforcement beyond rowid and explicit secondary-index conflicts.",
}

@(private)
_docs_ir_arr_62 := [?]string{
	"Borrowed slices in core Event are valid only until the next core_feed call.",
	"A per-loop lock-free Pool uses fixed arrays, LIFO idle reuse, FIFO waiters, generational handles, PgBouncer-style policies and lifetime jitter; checkout/return takes no OS call, lock or allocation.",
	"Async_Conn and Async_Pool run over onaz:net/loop with TCP and Unix sockets, optional TLS, DISCARD ALL reset on release and caller-supplied now_ms.",
}

@(private)
_docs_ir_arr_63: [20]docs_ir.Block

@(private)
_docs_ir_arr_64 := [?]string{
	"yaml",
	"toml",
	"protobuf",
	"zstd",
}

@(private)
_docs_ir_arr_65 := [?]string{
	"db",
	"crypto",
	"benchmarks",
}

@(private)
_docs_ir_arr_66 := [?]string{
	"YAML 1.2 Core Schema: bools are only true/True/TRUE and false/False/FALSE; nulls are null/Null/NULL/~ and empty plain values; integers are decimal, 0o octal or 0x hex; floats cover 1., .5, exponents, .inf and .nan. yes, no, on and off remain strings.",
	"Explicit tags win (!!str 123 is a string; !!int abc fails with .Tag); %TAG handles and verbatim !<tag:yaml.org,2002:...> tags are resolved.",
	"Duplicate keys fail with .Dup_Key unless allow_dup_keys is set. Tabs used as indentation, undefined aliases, empty anchors/aliases, NUL/C0 controls, invalid escapes/surrogates, non-1 %YAML major versions and nesting/alias/size limits are rejected.",
	"Parse_Opts defaults: allow_dup_keys false, max_depth 1000, max_alias_nodes 1_000_000, max_size 0 (no limit). Error carries code, line, col, offset and msg.",
	"Marshal and unmarshal are Go-style with yaml:\"name\", yaml:\"name,omitempty\" and yaml:\"-\" tags; strings that would read back as another type are quoted and multi-line strings use literal blocks.",
	"edit_scalar(src, keypath, replacement, allocator) replaces one scalar value while preserving comments, indentation, quoting elsewhere, anchors, tags, flow layout, CRLF endings and other bytes.",
}

@(private)
_docs_ir_arr_67 := [?]string{
	"Low-level parse/document_destroy returns a DOM with zero-copy table keys, dotted-path seek, multiline inline tables and TOML 1.1 optional-seconds datetimes such as 07:32.",
	"Unmarshal_Error reports kind, line, column, message and error path; format-preserving editing is available through the package's scalar editor.",
}

@(private)
_docs_ir_arr_68 := [?]string{
	"High tier: zstd.decompress, decompress_with_dict, compress and compress_bound allocate or evaluate output with the supplied allocator.",
	"Low tier: reusable zstd.Decoder and zstd.Encoder; decompress_into writes into caller buffers, decoder_reset keeps configuration and buffers, and compress_into reuses one encoder with no per-call heap allocation.",
	"Streaming: decompress_stream consumes and writes chunks until done; compress_stream_begin/write/end emits 128 KiB blocks and reports Output_Too_Small while retaining pending state.",
	"Encoder_Config sets level (0 selects DEFAULT_LEVEL 3), checksum and window_log (0 selects 20 = 1 MiB; values clamp to 17..23).",
}

@(private)
_docs_ir_arr_69: [22]docs_ir.Block

@(private)
_docs_ir_arr_70 := [?]string{
	"vault",
	"tls",
	"secp256k1",
}

@(private)
_docs_ir_arr_71 := [?]string{
	"net",
	"encoding",
	"benchmarks",
}

@(private)
_docs_ir_arr_72 := [?]string{
	"keystore_encrypt(secret, password, opts = KEYSTORE_DEFAULT, allocator) creates a v3 JSON keystore. KEYSTORE_DEFAULT uses scrypt N=262144, r=8, p=1; KEYSTORE_LIGHT is exclusively for tests and examples.",
	"keystore_decrypt authenticates before decrypting; wrong passwords and altered ciphertext return Invalid_Mac. The optional address field is unauthenticated metadata ignored during decryption; encryption emits the correct lowercase address.",
	"seal and open implement the Onaz binary format with explicit Argon2id costs; seal generates salt and nonce. Header v1 is ONZV, version 1, three little-endian u32 Argon2id parameters (KiB, passes, lanes), a 16-byte salt, AEAD id 1 and a 24-byte nonce; the entire header is AAD, followed by ciphertext and a 16-byte tag.",
	"scrypt ROMix is capped at 256 MiB and work at N*r*p <= 2^26; PBKDF2 keystore iterations are capped at 10 million and salt at 1024 bytes.",
	"Low-level API: keystore_parse, keystore_mac, scrypt, pbkdf2_sha256, header_encode, header_parse and derive_key.",
}

@(private)
_docs_ir_arr_73 := [?]string{
	"Client API: client_init, client_start_handshake, client_feed, client_encrypt, client_close_notify, client_reset, client_state, client_negotiated_cipher, client_negotiated_alpn and client_channel_binding_exporter (RFC 9266 tls-exporter).",
	"Client_Config carries server_name (SNI and hostname verification), alpn, insecure_skip_verify (false by default), optional verify_cert and verify_user_data. Without a custom verifier, core:crypto/x509 verifies the leaf chain against system roots through core:crypto/cert_store, including hostname, validity window and server-auth EKU.",
	"Supported suites: TLS_AES_128_GCM_SHA256, TLS_AES_256_GCM_SHA384 and TLS_CHACHA20_POLY1305_SHA256. Key exchange uses X25519 and secp256r1 including HelloRetryRequest with cookie; CertificateVerify accepts Ed25519, ECDSA P-256/P-384 and RSA-PSS.",
	"client_feed returns (consumed, written, Event, Error); event data borrows recv_buf until the next feed call. Need_More_Data is normal while awaiting bytes. Every record written into send_buf must be flushed.",
	"The handshake hot path uses caller-owned buffers with no heap allocation; certificate parsing and verification may allocate with context.allocator on the cold path. client_reset zeroes all keys and secrets.",
}

@(private)
_docs_ir_arr_74 := [?]string{
	"ECDHE-ECDSA and ECDHE-RSA with AES-128-GCM-SHA256, AES-256-GCM-SHA384 and ChaCha20-Poly1305-SHA256; groups X25519 and P-256; extended master secret (RFC 7627) when accepted; ALPN http/1.1.",
	"Session resumption is available through client_handshake_with_cache with a caller-owned Session_Cache bounded at 128 entries (oldest-used eviction, lowercased host + port keys, ticket lifetime honoured). Secrets and tickets are zeroed on eviction, replacement, expiry and destroy.",
	"No CBC, RC4, RSA key exchange, compression or client certificates (an empty Certificate is sent when asked); secure renegotiation is refused; alarm lengths from the wire are checked before use.",
}

@(private)
_docs_ir_arr_75: [23]docs_ir.Block

@(private)
_docs_ir_arr_76 := [?]string{
	"packaging",
	"installer",
}

@(private)
_docs_ir_arr_77 := [?]string{
	"overview",
	"ui",
}

@(private)
_docs_ir_arr_78 := [?]string{
	"Compose-style .yml: pack.load_yaml_file or pack.load_yaml_bytes backed by onaz:encoding/yaml, destroyed with pack.loaded_config_destroy.",
	"Unified pack.Config in Odin code: run_linux, run_windows, run_bash and run_pwsh, with reports released by pack.run_report_destroy.",
	"Low-level builders: import onaz:pack/linux, onaz:pack/windows, onaz:pack/squashfs or onaz:pack/core directly.",
}

@(private)
_docs_ir_arr_79 := [?]string{
	"Package",
	"Purpose",
}

@(private)
_docs_ir_arr_80 := [?]string{
	"onaz:pack",
	"Unified Config, YAML compose loader, file/folder/icon collector, run_linux, run_windows, run_bash and run_pwsh.",
}

@(private)
_docs_ir_arr_81 := [?]string{
	"onaz:pack/core",
	"SHA-256/SHA-1/MD5 hashes, 9-hex build_id, POSIX tar/ar/cpio, compression, ELF glibc detection, /usr tree builder and JSON manifests.",
}

@(private)
_docs_ir_arr_82 := [?]string{
	"onaz:pack/squashfs",
	"Pure-Odin SquashFS v4.0 writer using zlib through core:compress/deflate.",
}

@(private)
_docs_ir_arr_83 := [?]string{
	"onaz:pack/linux",
	"Direct Linux builders: .deb, .rpm, Arch .pkg.tar.zst, .tar.zst/.tar.gz, .run, .AppImage and install.sh.",
}

@(private)
_docs_ir_arr_84 := [?]string{
	"onaz:pack/windows",
	"Direct Windows .msi builder (MS-CFB v3, MS-CAB v1.3 MSZIP, MSI tables, dialogs, optional MsiEmbeddedUI), PowerShell 7 install.ps1 and windows-manifest.json.",
}

@(private)
_docs_ir_arr_85 := [?]string{
	"onaz:pack/setup_ui",
	"Customizable two-column graphical installer window (680x460) and embeddable wizard built purely on onaz:ui, onaz:ui/theme, onaz:gfx/canvas and onaz:app.",
}

@(private)
_docs_ir_arr_86 := [?][]string{
	_docs_ir_arr_80[:],
	_docs_ir_arr_81[:],
	_docs_ir_arr_82[:],
	_docs_ir_arr_83[:],
	_docs_ir_arr_84[:],
	_docs_ir_arr_85[:],
}

@(private)
_docs_ir_arr_87 := [?]string{
	"Platform",
	"Output",
	"Builder",
	"Tool dependencies / notes",
}

@(private)
_docs_ir_arr_88 := [?]string{
	"Linux",
	".deb for Debian/Ubuntu",
	"pack/linux",
	"None; pure Odin ar + tar + gzip (dpkg -i, apt install ./pkg.deb).",
}

@(private)
_docs_ir_arr_89 := [?]string{
	"Linux",
	".rpm for Fedora/RHEL/openSUSE",
	"pack/linux",
	"None; pure Odin v4 RPM + CPIO newc + gzip (dnf/zypper/rpm).",
}

@(private)
_docs_ir_arr_90 := [?]string{
	"Linux",
	"Arch/CachyOS .pkg.tar.zst",
	"pack/linux",
	"System zstd only (pacman -U).",
}

@(private)
_docs_ir_arr_91 := [?]string{
	"Linux",
	"Portable .tar.zst or .tar.gz",
	"pack/linux",
	"zstd for .tar.zst; none for .tar.gz.",
}

@(private)
_docs_ir_arr_92 := [?]string{
	"Linux",
	"Self-extracting .run",
	"pack/linux",
	"None at build; runtime needs gzip + tar. Can bundle custom setup exe or built-in POSIX installer.",
}

@(private)
_docs_ir_arr_93 := [?]string{
	"Linux",
	".AppImage",
	"pack/linux + pack/squashfs",
	"None; caller supplies a type-2 runtime binary, SquashFS v4 is pure Odin.",
}

@(private)
_docs_ir_arr_94 := [?]string{
	"Linux",
	"install.sh online installer",
	"pack/linux",
	"None; configurable download URL, distro auto-detect, SHA-256 verify, --uninstall.",
}

@(private)
_docs_ir_arr_95 := [?]string{
	"Windows",
	".msi plus optional windows-manifest.json",
	"pack/windows",
	"None; pure Odin MS-CFB v3 + MSZIP CAB + MSI tables, deterministic on Linux, Windows and macOS; no WiX, MSI SDK or COM.",
}

@(private)
_docs_ir_arr_96 := [?]string{
	"Windows",
	"install.ps1 online installer",
	"pack/windows",
	"PowerShell 7; configurable download URL, SHA-256 verification, uninstall.",
}

@(private)
_docs_ir_arr_97 := [?]string{
	"Cross-platform",
	"Graphical setup window or embeddable wizard",
	"pack/setup_ui",
	"Built on onaz:ui, onaz:ui/theme, onaz:gfx/canvas and onaz:app; zero OS APIs. Try just setup-demo [--dark|--installed|--fail].",
}

@(private)
_docs_ir_arr_98 := [?][]string{
	_docs_ir_arr_88[:],
	_docs_ir_arr_89[:],
	_docs_ir_arr_90[:],
	_docs_ir_arr_91[:],
	_docs_ir_arr_92[:],
	_docs_ir_arr_93[:],
	_docs_ir_arr_94[:],
	_docs_ir_arr_95[:],
	_docs_ir_arr_96[:],
	_docs_ir_arr_97[:],
}

@(private)
_docs_ir_arr_99: [12]docs_ir.Block

@(private)
_docs_ir_arr_100: [6]docs_ir.Page

@(private)
_docs_ir_arr_101 := [?]string{
	"perf",
	"performance",
}

@(private)
_docs_ir_arr_102 := [?]string{
	"net",
	"db",
	"encoding",
	"quickstart",
}

@(private)
_docs_ir_arr_103 := [?]string{
	"Tool",
	"What it measures",
}

@(private)
_docs_ir_arr_104 := [?]string{
	"bench_loop",
	"net/loop: RAM per idle connection, echo messages/s over TCP loopback",
}

@(private)
_docs_ir_arr_105 := [?]string{
	"bench_http",
	"net/http/parse alone (no I/O), then net/http read_head through a loopback socket",
}

@(private)
_docs_ir_arr_106 := [?]string{
	"bench_http_server",
	"net/http/server on net/loop: requests/s with keep-alive and pipelining, RAM per idle connection, SO_REUSEPORT scaling",
}

@(private)
_docs_ir_arr_107 := [?]string{
	"bench_ws",
	"net/ws/codec alone (no I/O): frame parse, unmask, permessage-deflate",
}

@(private)
_docs_ir_arr_108 := [?]string{
	"bench_ws_server",
	"net/ws/server on net/loop: echo, pub/sub fan-out, RAM per idle connection",
}

@(private)
_docs_ir_arr_109 := [?]string{
	"bench_encoding",
	"encoding/toml, encoding/yaml and core:encoding/json on the same 1,000-entry document",
}

@(private)
_docs_ir_arr_110 := [?][]string{
	_docs_ir_arr_104[:],
	_docs_ir_arr_105[:],
	_docs_ir_arr_106[:],
	_docs_ir_arr_107[:],
	_docs_ir_arr_108[:],
	_docs_ir_arr_109[:],
}

@(private)
_docs_ir_arr_111 := [?]string{
	"Measurement",
	"Result",
}

@(private)
_docs_ir_arr_112 := [?]string{
	"Parser alone, response/browser (367 bytes)",
	"129.83 ns/op, 2695.9 MB/s",
}

@(private)
_docs_ir_arr_113 := [?]string{
	"Full read through loopback socket, head/browser",
	"2510.5 ns/response, 5021.08 us total for 2000 responses",
}

@(private)
_docs_ir_arr_114 := [?]string{
	"Parser share of full read",
	"5.2%",
}

@(private)
_docs_ir_arr_115 := [?]string{
	"Allocations per head read (browser / cdn20)",
	"1 / 1",
}

@(private)
_docs_ir_arr_116 := [?]string{
	"Parse request/small",
	"20.68 ns/op, 1706.2 MB/s",
}

@(private)
_docs_ir_arr_117 := [?]string{
	"Parse request/browser",
	"157.79 ns/op, 3221.4 MB/s",
}

@(private)
_docs_ir_arr_118 := [?]string{
	"Parse response/cdn20",
	"269.96 ns/op, 2607.1 MB/s",
}

@(private)
_docs_ir_arr_119 := [?][]string{
	_docs_ir_arr_112[:],
	_docs_ir_arr_113[:],
	_docs_ir_arr_114[:],
	_docs_ir_arr_115[:],
	_docs_ir_arr_116[:],
	_docs_ir_arr_117[:],
	_docs_ir_arr_118[:],
}

@(private)
_docs_ir_arr_120 := [?]string{
	"Measurement",
	"Result",
}

@(private)
_docs_ir_arr_121 := [?]string{
	"Idle connections (10,000)",
	"RSS 2,396,160 -> 3,678,208 B; 128.20 B/pair; 64.10 B/endpoint",
}

@(private)
_docs_ir_arr_122 := [?]string{
	"Slot and stride",
	"slot 64 B, stride 64 B",
}

@(private)
_docs_ir_arr_123 := [?]string{
	"Loop total including bookkeeping",
	"1,837,544 B; 91.88 B/endpoint including loop",
}

@(private)
_docs_ir_arr_124 := [?]string{
	"TCP loopback echo, 64 B, 1 connection, inflight 16",
	"2,794,950 messages/s (median of 5)",
}

@(private)
_docs_ir_arr_125 := [?]string{
	"TCP loopback echo, 4096 B, 1 connection, inflight 16",
	"514,076 messages/s (median of 5)",
}

@(private)
_docs_ir_arr_126 := [?]string{
	"TCP loopback echo, 64 B, 100 connections, inflight 1",
	"195,541 messages/s (median of 5)",
}

@(private)
_docs_ir_arr_127 := [?][]string{
	_docs_ir_arr_121[:],
	_docs_ir_arr_122[:],
	_docs_ir_arr_123[:],
	_docs_ir_arr_124[:],
	_docs_ir_arr_125[:],
	_docs_ir_arr_126[:],
}

@(private)
_docs_ir_arr_128 := [?]string{
	"Loops",
	"Client threads",
	"Conns",
	"Pipeline",
	"Requests/s",
	"Speedup",
	"VmRSS KiB",
}

@(private)
_docs_ir_arr_129 := [?]string{
	"1",
	"1",
	"100",
	"1",
	"274121",
	"1.00x",
	"4976",
}

@(private)
_docs_ir_arr_130 := [?]string{
	"1",
	"1",
	"100",
	"16",
	"2360023",
	"1.00x",
	"4976",
}

@(private)
_docs_ir_arr_131 := [?]string{
	"2",
	"2",
	"100",
	"1",
	"401184",
	"1.46x",
	"6112",
}

@(private)
_docs_ir_arr_132 := [?]string{
	"2",
	"2",
	"100",
	"16",
	"3751973",
	"1.59x",
	"6112",
}

@(private)
_docs_ir_arr_133 := [?]string{
	"4",
	"4",
	"100",
	"1",
	"584556",
	"2.13x",
	"8384",
}

@(private)
_docs_ir_arr_134 := [?]string{
	"4",
	"4",
	"100",
	"16",
	"5788482",
	"2.45x",
	"8524",
}

@(private)
_docs_ir_arr_135 := [?]string{
	"8",
	"8",
	"100",
	"1",
	"547165",
	"2.00x",
	"10000",
}

@(private)
_docs_ir_arr_136 := [?]string{
	"8",
	"8",
	"100",
	"16",
	"5335427",
	"2.26x",
	"13280",
}

@(private)
_docs_ir_arr_137 := [?][]string{
	_docs_ir_arr_129[:],
	_docs_ir_arr_130[:],
	_docs_ir_arr_131[:],
	_docs_ir_arr_132[:],
	_docs_ir_arr_133[:],
	_docs_ir_arr_134[:],
	_docs_ir_arr_135[:],
	_docs_ir_arr_136[:],
}

@(private)
_docs_ir_arr_138 := [?]string{
	"Measurement",
	"Result",
}

@(private)
_docs_ir_arr_139 := [?]string{
	"parse+unmask, 64 B messages",
	"7.149 GB/s (payload touched)",
}

@(private)
_docs_ir_arr_140 := [?]string{
	"parse+unmask, 4 KiB messages",
	"28.506 GB/s (payload touched)",
}

@(private)
_docs_ir_arr_141 := [?]string{
	"parse+unmask, 1 MiB messages",
	"12.561 GB/s (payload touched)",
}

@(private)
_docs_ir_arr_142 := [?]string{
	"permessage-deflate round trip, 64 B",
	"206,444 round trips/s",
}

@(private)
_docs_ir_arr_143 := [?]string{
	"permessage-deflate round trip, 4096 B",
	"93,500 round trips/s",
}

@(private)
_docs_ir_arr_144 := [?]string{
	"permessage-deflate round trip, 1 MiB",
	"606 round trips/s",
}

@(private)
_docs_ir_arr_145 := [?]string{
	"Parse header only, 64 B",
	"106,383,997 frames/s",
}

@(private)
_docs_ir_arr_146 := [?][]string{
	_docs_ir_arr_139[:],
	_docs_ir_arr_140[:],
	_docs_ir_arr_141[:],
	_docs_ir_arr_142[:],
	_docs_ir_arr_143[:],
	_docs_ir_arr_144[:],
	_docs_ir_arr_145[:],
}

@(private)
_docs_ir_arr_147 := [?]string{
	"Measurement",
	"Result",
}

@(private)
_docs_ir_arr_148 := [?]string{
	"Idle RSS, 1000 connections",
	"before 16,433,152 B, during 16,461,824 B; delta 28,672 B; 28 B/conn",
}

@(private)
_docs_ir_arr_149 := [?]string{
	"Pub/sub fan-out",
	"1000 subscribers, 1024 rounds, burst 64, 1,024,000 deliveries in 157 ms",
}

@(private)
_docs_ir_arr_150 := [?]string{
	"Pub/sub publish rate",
	"6491 publishes/s",
}

@(private)
_docs_ir_arr_151 := [?]string{
	"Pub/sub delivery rate",
	"6,491,252 deliveries/s",
}

@(private)
_docs_ir_arr_152 := [?]string{
	"Echo, 64 B, 100 connections",
	"166,045 msgs/s",
}

@(private)
_docs_ir_arr_153 := [?][]string{
	_docs_ir_arr_148[:],
	_docs_ir_arr_149[:],
	_docs_ir_arr_150[:],
	_docs_ir_arr_151[:],
	_docs_ir_arr_152[:],
}

@(private)
_docs_ir_arr_154 := [?]string{
	"Operation",
	"Throughput",
	"Time per op",
	"Input size",
}

@(private)
_docs_ir_arr_155 := [?]string{
	"yaml.parse (DOM)",
	"268.62 MB/s",
	"0.491 ms/op",
	"135 KB, 100 iters",
}

@(private)
_docs_ir_arr_156 := [?]string{
	"yaml.unmarshal (arena)",
	"183.36 MB/s",
	"0.720 ms/op",
	"135 KB, 100 iters",
}

@(private)
_docs_ir_arr_157 := [?]string{
	"yaml.marshal (arena)",
	"268.00 MB/s",
	"0.492 ms/op",
	"135 KB, 100 iters",
}

@(private)
_docs_ir_arr_158 := [?]string{
	"toml.parse (DOM)",
	"230.79 MB/s",
	"0.559 ms/op",
	"132 KB, 100 iters",
}

@(private)
_docs_ir_arr_159 := [?]string{
	"toml.unmarshal (arena)",
	"141.74 MB/s",
	"0.911 ms/op",
	"132 KB, 100 iters",
}

@(private)
_docs_ir_arr_160 := [?]string{
	"toml.marshal (arena)",
	"240.83 MB/s",
	"0.536 ms/op",
	"132 KB, 100 iters",
}

@(private)
_docs_ir_arr_161 := [?]string{
	"json.unmarshal (arena)",
	"79.61 MB/s",
	"1.502 ms/op",
	"122 KB, 100 iters",
}

@(private)
_docs_ir_arr_162 := [?]string{
	"json.marshal (arena)",
	"53.71 MB/s",
	"2.226 ms/op",
	"122 KB, 100 iters",
}

@(private)
_docs_ir_arr_163 := [?][]string{
	_docs_ir_arr_155[:],
	_docs_ir_arr_156[:],
	_docs_ir_arr_157[:],
	_docs_ir_arr_158[:],
	_docs_ir_arr_159[:],
	_docs_ir_arr_160[:],
	_docs_ir_arr_161[:],
	_docs_ir_arr_162[:],
}

@(private)
_docs_ir_arr_164 := [?]string{
	"Baseline run dated 2026-12-16: commit 58bfa30, clean apart from docs; Odin dev-2026-12-nightly:709b1cf built with -o:speed.",
	"Machine: Intel Core i3-10100 (4 cores, 8 threads, 3.6 GHz), 22 GiB RAM, Linux 7.3.0.",
	"The machine was not idle (desktop session open, load average 1.4, 15 GiB RAM in use). Each tool ran once, and the tools take medians where they say so; treat small differences as noise.",
	"The SO_REUSEPORT scaling table was recorded separately on 2026-12-17; the benchmark document rule is to add each new run as a new dated section at the top and never edit an old run.",
}

@(private)
_docs_ir_arr_165: [23]docs_ir.Block

@(private)
_docs_ir_arr_166 := [?]string{
	"llm",
	"ai",
	"cli",
}

@(private)
_docs_ir_arr_167 := [?]string{
	"paradigm",
	"overview",
	"quickstart",
	"ui",
}

@(private)
_docs_ir_arr_168 := [?]string{
	"Command",
	"What it does",
}

@(private)
_docs_ir_arr_169 := [?]string{
	"onaz docs",
	"Renders the documentation home: site name and tagline, sections with page titles, keys and briefs, and package groups with package entries.",
}

@(private)
_docs_ir_arr_170 := [?]string{
	"onaz docs details <key>",
	"Renders one page as a terminal manual: title, brief, key, slug, folder, doc path, URL, aliases, see links and all blocks, headings, code, callouts, tabs, steps, tables, file trees, cards, accordions, do/don't pairs and package group references. Accepts page keys or aliases.",
}

@(private)
_docs_ir_arr_171 := [?]string{
	"onaz docs pkg <name>",
	"Renders one package by import path, path or name (case-insensitive): group, status, platforms, WASM-safety flag, depends, guide, highlights, API summary and example.",
}

@(private)
_docs_ir_arr_172 := [?]string{
	"onaz docs search <q>",
	"Case-insensitive search across page title, key, slug, brief and aliases, and package name, import path, path, brief and highlights.",
}

@(private)
_docs_ir_arr_173 := [?]string{
	"llms.txt",
	"Concise index emitted from the catalog: site metadata, Docs links with URLs and briefs, and Packages grouped with import paths and briefs.",
}

@(private)
_docs_ir_arr_174 := [?]string{
	"llms-full.txt",
	"Complete manual for LLM ingestion: every section and page rendered as a terminal manual followed by the package reference.",
}

@(private)
_docs_ir_arr_175 := [?][]string{
	_docs_ir_arr_169[:],
	_docs_ir_arr_170[:],
	_docs_ir_arr_171[:],
	_docs_ir_arr_172[:],
	_docs_ir_arr_173[:],
	_docs_ir_arr_174[:],
}

@(private)
_docs_ir_arr_176 := [?]string{
	"Data before speed: never lose or corrupt data; persistent state is crash-safe (write, flush, rename); untrusted sizes/offsets/ranges use checked arithmetic and explicit bounds checks; never silently truncating cast; never discard an error in network, parser, storage or filesystem code.",
	"Core/backend isolation: core packages (protocols, parsers, codecs, database engines, UI model) are OS-agnostic with no foreign imports, no OS APIs and no _linux.odin/_windows.odin files. Portable core:os, core:time, core:mem and core:net are allowed. OS code lives only in one backend package per OS; the core never imports or calls a backend.",
	"Sans-I/O by default, except where truly not needed. Select backends at compile time with file suffixes or #+build tags, never procedure-pointer tables; cross the boundary with big pieces of work (one event batch, one buffer, one present per frame).",
	"Zero idle cost and RAM ceiling: block on OS events (epoll on Linux, IOCP/message loop on Windows), never poll or sleep-loop; allocate work state on demand and release when done with vmem.arena_destroy; measure resident memory instead of estimating it.",
	"Native per-OS features: Windows uses Win32/IOCP/its own TLS and fonts where they serve; Linux is Wayland only, never X11; never add GTK, Qt, SDL, Electron or WebView, and never bundle one OS's libraries onto another.",
	"No distro assumptions: on Linux load only libraries every desktop distro ships, lazily with core:dynlib; never rely on distro packages, paths or package managers.",
	"Explicit allocators and arenas: group lifetimes with core:mem/virtual arenas; library packages never use context.temp_allocator; allocating procs accept allocator := context.allocator and pair resources with an immediate defer; reuse fixed I/O buffers with no heap allocation per packet; enable mem.Tracking_Allocator under when ODIN_DEBUG.",
	"Modern 2026 Odin only: target odin dev-2026-12+; use new core:os (explicit allocator, returns os.Error; never core:os/old or (data, bool)); use #+build, #+private and #+vet, never //+; ban do and using statements and params (using on struct fields only).",
	"Data-oriented flat layouts: flat contiguous storage ([]T, [dynamic]T, #soa, core:container/small_array, ring buffers) and generational index handles; no raw pointers into resized arrays or linked lists; use tagged unions or enums with exhaustive switch, not OOP or vtables.",
	"Explicit errors and valid zero-init: T{} is a valid initial state; return named (value, Error) or (value, bool) and propagate with or_return, or_else, or_break, or_continue; mark fallible or allocating procs @(require_results); no hidden control flow or allocations.",
	"Concurrency: threads only where measured to help; prefer bounded queues and short-held locks; never hold a lock across blocking I/O; atomics carry a comment stating ordering and why it is correct and must pass -vet-atomic-access.",
	"Bounds and raw memory: #no_bounds_check, transmute, raw [^]T and pointer arithmetic only on a measured hot path, each with a comment proving bounds, alignment, lifetime and aliasing; validate length, alignment and endianness before reinterpreting bytes.",
	"Style: Ada_Case types; snake_case procs, vars, fields and packages; SCREAMING_SNAKE_CASE constants; hard tabs; trailing commas on multiline literals; no unnecessary semicolons; keep switches exhaustive (#partial switch only when intentional). Files split by responsibility with a 300-550 line sweet spot and 800-line hard cap (100 per proc); tests live in sibling *_test.odin files.",
	"Vet and test gate: every change passes just check (odin check with -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors) and just test (odin test with the same flags plus -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true). Release builds use -o:speed -lto:thin -min-link-libs. Never delete tests or weaken asserts, and never claim an unrun check passed.",
	"Strict C FFI: isolate foreign bindings in dedicated backend files, convert cstring and [^]T to Odin string and []T at the boundary, prefer proc contextless callbacks.",
	"Verify local stdlib and stay flat: never guess core: or vendor: signatures; check /usr/local/Odin/core/ and /usr/local/Odin/vendor/. Keep packages flat and single-purpose and build only what the plan specifies.",
}

@(private)
_docs_ir_arr_177: [2]docs_ir.Block

@(private)
_docs_ir_arr_178: [1]docs_ir.Block

@(private)
_docs_ir_arr_179: [1]docs_ir.Block

@(private)
_docs_ir_arr_180: [1]docs_ir.Block

@(private)
_docs_ir_arr_181: [1]docs_ir.Block

@(private)
_docs_ir_arr_182: [1]docs_ir.Block

@(private)
_docs_ir_arr_183: [1]docs_ir.Block

@(private)
_docs_ir_arr_184: [1]docs_ir.Block

@(private)
_docs_ir_arr_185: [8]docs_ir.Accordion_Item

@(private)
_docs_ir_arr_186: [13]docs_ir.Block

@(private)
_docs_ir_arr_187: [2]docs_ir.Page

@(private)
_docs_ir_arr_188: [3]docs_ir.Section

@(private)
_docs_ir_arr_189 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_190 := [?]string{
	"onaz:gfx/canvas",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_191 := [?]string{
	"Staged and committed frames with rollback and one hit-test, focus, and layout pass.",
	"Zero OS code, foreign imports, or heap allocation: all storage is caller-owned.",
	"Keyboard, mouse, IME, clipboard, accessibility, animation, undo, virtualization, and a broad widget set.",
}

@(private)
_docs_ir_arr_192: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_193 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_194 := [?]string{
	"onaz:gfx/canvas",
}

@(private)
_docs_ir_arr_195 := [?]string{
	"Precision Compact light and dark defaults covering surfaces, accents, borders, typography, and spacing.",
	"WCAG contrast helpers and set_accent derive readable ink and accent variants.",
	"Optional token accessors fall back to older themes so prior Theme values stay valid.",
}

@(private)
_docs_ir_arr_196: [4]docs_ir.Api_Item

@(private)
_docs_ir_arr_197 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_198 := [?]string{
	"onaz:gfx/canvas",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_199 := [?]string{
	"Dropdowns, selects, rich context menus with submenus, checkable items, shortcuts, and icons.",
	"Anchored info popovers and centred modal popups with keyboard and pointer navigation.",
	"Zero allocation and borrowing string config; modal input never clicks through.",
}

@(private)
_docs_ir_arr_200: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_201 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_202 := [?]string{
	"onaz:gfx/canvas",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_203 := [?]string{
	"Arm, tick, hide, and next_deadline_ms state machine avoids polling.",
	"Placement prefers the requested side, flips at edges, and clamps inside an 8px margin.",
	"Word-wraps via the caller text interface with no allocation or OS code.",
}

@(private)
_docs_ir_arr_204: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_205 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_206 := [?]string{
	"onaz:gfx/canvas",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_207 := [?]string{
	"Fixed inline message and action buffers make stack-formatted strings safe without allocation.",
	"Six-toast stack with configurable corners, durations, expiry ticks, and deadline reporting.",
	"Pointer input only consumes clicks on visible toast action or dismiss buttons.",
}

@(private)
_docs_ir_arr_208: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_209 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_210 := [?]string{
	"onaz:gfx/canvas",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_211 := [?]string{
	"Caller-filled content rect supports layout-then-paint or paint-after-frame workflows.",
	"Modal backdrop consumption, Escape and backdrop dismissal, keyboard focus cycling, and optional context binding.",
	"Zero allocation and flat Precision Compact painting.",
}

@(private)
_docs_ir_arr_212: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_213 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_214 := [?]string{
	"onaz:gfx/canvas",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_215 := [?]string{
	"ImGui-style hue wheel and rotating saturation-value triangle with antialiased rims.",
	"Optional alpha pill, current-color chip, hex and RGBA readouts, and preset swatches.",
	"Inline or floating popover mode with drag capture and keyboard/pointer input.",
}

@(private)
_docs_ir_arr_216: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_217: [7]docs_ir.Package_Spec

@(private)
_docs_ir_arr_218 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_219 := [?]string{
	"onaz:gfx/canvas",
	"onaz:platform",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_220 := [?]string{
	"Ready-made run loop or custom step loop with zero idle CPU when no animation or deadline is armed.",
	"Single monotonic millisecond clock domain shared by event stamps and UI animations.",
	"Portable platform-to-UI key, button, modifier, cursor, and event translation with no OS APIs.",
}

@(private)
_docs_ir_arr_221: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_222 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_223 := [?]string{
	"Clipped rects, rounded corners, antialiased shapes and strokes, path fills, gradients, and blend modes.",
	"Zero-allocation blitting and scaled blits with sampling modes and corner masks.",
	"Bounded damage accumulation for partial redraws over caller-owned pixel buffers.",
}

@(private)
_docs_ir_arr_224: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_225 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_226 := [?]string{
	"onaz:gfx/canvas",
}

@(private)
_docs_ir_arr_227 := [?]string{
	"Pure Odin PNG/JPEG sniffing and decoding with dimension limits checked before decode.",
	"Area-average Fit or Cover thumbnails and one-call decode_thumbnail.",
	"Outputs packed premultiplied ARGB pixels directly usable by onaz:gfx/canvas.",
}

@(private)
_docs_ir_arr_228: [4]docs_ir.Api_Item

@(private)
_docs_ir_arr_229 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_230 := [?]string{
	"onaz:gfx/canvas",
}

@(private)
_docs_ir_arr_231 := [?]string{
	"Portable UAX #9 bidi, script itemization, cluster/run construction, paragraph layout, and hit testing.",
	"Shaping and rasterization backends over fontconfig/FreeType/HarfBuzz on Linux, DirectWrite on Windows, and CoreText on macOS.",
	"Caller-registered file or memory fonts and styled spans with per-run size, weight, italic, color, family, and alignment.",
}

@(private)
_docs_ir_arr_232: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_233 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_234 := [?]string{
	"onaz:platform/linux/wayland",
	"onaz:platform/linux/xkb",
}

@(private)
_docs_ir_arr_235 := [?]string{
	"Multi-window platform contract with generational window handles, physical/logical sizing, input, IME, clipboard, file drop, and external waits.",
	"Frame_Buffers ownership state machine for acquire, submit, cancel, release, pool retirement, and reclaim.",
	"Compile-time selected backends: Linux Wayland, Win32, and AppKit, with no global state.",
}

@(private)
_docs_ir_arr_236: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_237 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_238 := [?]string{
	"onaz:platform",
	"onaz:platform/linux/dbus",
	"onaz:ui",
}

@(private)
_docs_ir_arr_239 := [?]string{
	"Lazy snapshot pools allocate only after the OS screen reader asks.",
	"Maps UI roles, states, actions, values, text, and selection to platform accessibility protocols.",
	"Zero cost when accessibility is not enabled; opt-in live AT-SPI tests.",
}

@(private)
_docs_ir_arr_240: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_241 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_242 := [?]string{
	"onaz:platform",
	"onaz:platform/linux/dbus",
}

@(private)
_docs_ir_arr_243 := [?]string{
	"One Request/Result API over xdg-desktop-portal on Linux, IFileDialog on Windows, and NSOpenPanel/NSSavePanel on macOS.",
	"Optional Platform binding wakes the normal event loop via external waits or wake calls without polling.",
	"Owned path results, cancellable picks, and detailed OS error mapping.",
}

@(private)
_docs_ir_arr_244: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_245 := [?]string{
	"linux",
}

@(private)
_docs_ir_arr_246 := [?]string{
	"Bounds-checked message builder, event reader, and protocol opcodes for core and extension interfaces.",
	"Socket connection, registry bind helpers, and event queue with error values.",
	"Portable wire codec still compiles on non-Linux where connection operations report No_Display.",
}

@(private)
_docs_ir_arr_247: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_248 := [?]string{
	"linux",
}

@(private)
_docs_ir_arr_249 := [?]string{
	"Little-endian D-Bus wire writer/reader with variants, arrays, dicts, structs, and owned value trees.",
	"AUTH EXTERNAL and Hello connection flow, serial-matched calls and replies, signals, match rules, and name requests.",
	"Server object registration with Properties, Introspectable, and pending dispatch; portable stub on non-Linux.",
}

@(private)
_docs_ir_arr_250: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_251 := [?]string{
	"linux",
}

@(private)
_docs_ir_arr_252 := [?]string{
	"Loads libxkbcommon lazily through core:dynlib with no link-time dependency.",
	"Keymap from Wayland fd or layout names, keysym and UTF-8 text per keycode, modifiers, locks, and layout groups.",
	"Dead-key compose support with best-effort locale table installation.",
}

@(private)
_docs_ir_arr_253: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_254: [10]docs_ir.Package_Spec

@(private)
_docs_ir_arr_255 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_256 := [?]string{
	"Flat socket table with listener, connect, write, timeout, job, and wakeup operations.",
	"Blocks in the native OS wait with zero polling and coalesces cross-thread wakeups.",
	"Contexts hold immutable per-socket callbacks over a shared receive buffer.",
}

@(private)
_docs_ir_arr_257: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_258 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_259 := [?]string{
	"Non-blocking connect polled with platform wait primitives instead of blocking in connect(2).",
	"dial_host resolves and staggers attempts across candidate addresses with a cancellation token.",
	"Works without OS-specific APIs through core:net plus platform wait helpers.",
}

@(private)
_docs_ir_arr_260: [3]docs_ir.Api_Item

@(private)
_docs_ir_arr_261 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_262 := [?]string{
	"Event-loop friendly query state machine that emits encoded sends and consumes replies or timeouts.",
	"System resolver config parsing for resolv.conf, hosts, and platform default nameservers.",
	"Happy Eyeballs address ordering and request/response matching without allocation in the state machine.",
}

@(private)
_docs_ir_arr_263: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_264 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_265 := [?]string{
	"onaz:crypto/tls12",
	"onaz:net/dial",
	"onaz:net/http/parse",
}

@(private)
_docs_ir_arr_266 := [?]string{
	"One-call get, post, put, patch, delete, and JSON helpers plus a full streaming request API.",
	"TLS 1.3 first with automatic TLS 1.2 fallback, optional proxies, redirects, ranges, gzip/deflate decoding, cookies, and connection pooling.",
	"Streaming body reader with bounded buffers and a low-level Conn tier.",
}

@(private)
_docs_ir_arr_267: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_268 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_269 := [?]string{
	"Strict RFC 9112 request, response, and header parsing directly over the caller buffer.",
	"Incremental chunked body decoding with resume context and no allocation or I/O.",
	"Header lookup and Content-Length validation helpers; malformed input returns precise status values.",
}

@(private)
_docs_ir_arr_270: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_271 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_272 := [?]string{
	"onaz:net/http/parse",
	"onaz:net/loop",
}

@(private)
_docs_ir_arr_273 := [?]string{
	"High-level serve or low-level server_init, server_listen, and loop integration.",
	"In-place request parsing with keep-alive, pipelining, 100-continue, chunked bodies, and backpressure.",
	"Router exact and wildcard matching, streaming responses, timeouts, and WebSocket upgrade handoff hooks.",
}

@(private)
_docs_ir_arr_274: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_275 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_276 := [?]string{
	"onaz:net/http",
	"onaz:net/http/parse",
	"onaz:net/ws/codec",
}

@(private)
_docs_ir_arr_277 := [?]string{
	"Owns the HTTP upgrade handshake, client masking, frame codec, UTF-8 validation, Pong replies, and close handshake.",
	"Text, binary, ping, close, and subprotocol support over onaz:net/http transport setup.",
	"Reuses the shared RFC 6455 codec with the async client and server.",
}

@(private)
_docs_ir_arr_278: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_279 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_280 := [?]string{
	"Incremental frame feed state machine with masking, fragmentation, control interleaving, and UTF-8 validation.",
	"Permessage-deflate negotiation, compression, and decompression over core:compress/deflate.",
	"Handshake header writers and validators over parsed HTTP header slices.",
}

@(private)
_docs_ir_arr_281: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_282 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_283 := [?]string{
	"onaz:net/http/parse",
	"onaz:net/loop",
	"onaz:net/ws/codec",
}

@(private)
_docs_ir_arr_284 := [?]string{
	"Shared connection core for server and client roles with in-place unmasking and fragmented sends.",
	"Flat topic pub/sub with shared-frame publish queueing and per-connection backpressure caps.",
	"Idle and close timeouts, handshake limits, permessage-deflate options, and clean loop hook restoration.",
}

@(private)
_docs_ir_arr_285: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_286 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_287 := [?]string{
	"onaz:net/http",
	"onaz:net/ws",
}

@(private)
_docs_ir_arr_288 := [?]string{
	"Request and response helpers with owned JSON bodies and strict error decoding.",
	"HTTP, WebSocket, mock, and custom transports behind one tagged union.",
	"Subscription queue and notification parsing shared by the chain RPC packages.",
}

@(private)
_docs_ir_arr_289: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_290 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_291 := [?]string{
	"onaz:crypto/bcrypt_pbkdf",
	"onaz:net/loop",
}

@(private)
_docs_ir_arr_292 := [?]string{
	"Protocol core with no sockets, threads, clocks, or foreign calls; blocking and loop drivers add transport.",
	"OpenSSH public/private key parsing, host-key checking, password, public-key, and keyboard-interactive auth.",
	"Session, direct-tcpip, exec/shell/pty requests, global forwarding helpers, and ssh-agent request codecs.",
}

@(private)
_docs_ir_arr_293: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_294 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_295 := [?]string{
	"onaz:net/ssh",
}

@(private)
_docs_ir_arr_296 := [?]string{
	"Portable packet codec and O(1) slot pipeline request matching with zero heap allocation per request or feed.",
	"Blocking and async drivers over SSH channels plus a portable file-server adapter with optional sandbox root.",
	"Pipelined upload/download file and recursive directory transfers with progress statistics.",
}

@(private)
_docs_ir_arr_297: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_298 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_299 := [?]string{
	"onaz:net/http",
}

@(private)
_docs_ir_arr_300 := [?]string{
	"Gateway discovery on Linux via /proc routes, Windows via GetIpForwardTable2, and macOS via sysctl route dump.",
	"PCP, NAT-PMP, and UPnP IGDv1/IGDv2 map, delete, and query operations over UDP and onaz:net/http.",
	"Pure-state renewal scheduler with exponential backoff, lease tracking, and failure recording.",
}

@(private)
_docs_ir_arr_301: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_302: [13]docs_ir.Package_Spec

@(private)
_docs_ir_arr_303 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_304 := [?]string{
	"onaz:db/mysql",
	"onaz:db/postgres",
	"onaz:db/sqlite",
	"onaz:db/turso",
}

@(private)
_docs_ir_arr_305 := [?]string{
	"Tagged-union Conn, Stmt, Row, Rows, and Struct_Plan with one switch per real-work call and zero vtables.",
	"Portable ? placeholders translated once for PostgreSQL, dialect quoting helpers, and typed low-tier bindings.",
	"Transactions with savepoints, strict Struct_Plan scanning, Maybe fields, and db struct tags across every driver.",
}

@(private)
_docs_ir_arr_306: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_307 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_308 := [?]string{
	"Read/write memory and file VFS, crash-safe rollback-journal pager, B-tree tables and secondary indexes, and WAL-free schema catalog.",
	"Zero-allocation SQL tokenizer, flat AST parser, VDBE virtual machine, query compiler, and prepared statements.",
	"High-tier exec, transactions with nested savepoints, bound parameters, strict struct scanning, and O(log N) rowid/index seeks.",
}

@(private)
_docs_ir_arr_309: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_310 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_311 := [?]string{
	"onaz:crypto/tls",
	"onaz:net/loop",
}

@(private)
_docs_ir_arr_312 := [?]string{
	"Protocol 3.2 startup negotiation, SCRAM-SHA-256/-PLUS, MD5, cleartext auth, SSL/TLS, and binary/text codecs.",
	"Blocking core:net driver plus async net/loop driver and lock-free per-loop connection pool policy.",
	"Extended-query helpers, transactions with isolation options, savepoints, zero-reflection struct scanning, and sanitizers.",
}

@(private)
_docs_ir_arr_313: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_314 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_315 := [?]string{
	"onaz:compress/zstd",
	"onaz:crypto/tls",
	"onaz:net/loop",
}

@(private)
_docs_ir_arr_316 := [?]string{
	"Handshake v10, mysql_native_password, caching_sha2_password, MariaDB ed25519 auth, TLS, and zlib/zstd compressed framing.",
	"Low-tier sans-I/O Core, blocking high-tier connect/exec/query_all, and async Async_Conn with pooling on the loop.",
	"Binary prepared parameters, transactions with isolation/read-only modes, savepoints, strict struct scanning, and sanitizers.",
}

@(private)
_docs_ir_arr_317: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_318 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_319 := [?]string{
	"Separate SQLite-compatible engine with WAL scanning/append/checkpoint, memory and file IO, and write pager.",
	"B-tree reads and writes, SQL lexer/parser/AST, query planner, statement VM, and prepared statements.",
	"High-tier open, exec, parameterized queries, nested savepoints, sanitizers, and strict struct scanning.",
}

@(private)
_docs_ir_arr_320: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_321: [5]docs_ir.Package_Spec

@(private)
_docs_ir_arr_322 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_323 := [?]string{
	"TLS 1.3 handshake, key schedule, record framing, AEAD, certificate verification, ALPN, and channel binding.",
	"Sans-I/O client_feed state machine with no sockets, threads, or OS handles.",
	"Package name onaz_tls avoids collision with stdlib core:crypto/tls; includes RFC vectors and optional OpenSSL interop.",
}

@(private)
_docs_ir_arr_324: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_325 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_326 := [?]string{
	"Blocking handshake and send/recv/close over an already-connected TCP socket via core:crypto.",
	"Client-side session resumption with a bounded thread-safe Session_Cache that wipes evicted secrets.",
	"Mirrors the core:crypto/tls socket shape so callers can try TLS 1.3 then fall back to 1.2.",
}

@(private)
_docs_ir_arr_327: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_328 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_329 := [?]string{
	"Deterministic RFC 6979 ECDSA signing with strict low-S verification and recoverable signatures.",
	"Secret/public key handling, BIP-32 secret and public tweaks, and ECDH over SHA-256 of the compressed point.",
	"Native Linux, Windows, macOS archives plus a js_wasm32 relocatable object built by the provided scripts.",
}

@(private)
_docs_ir_arr_330: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_331 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_332 := [?]string{
	"onaz:text/unicode_norm",
}

@(private)
_docs_ir_arr_333 := [?]string{
	"Generates 12, 15, 18, 21, or 24-word English mnemonics from core:crypto randomness.",
	"NFKD normalization, exact single-space validation, entropy round-trips, and embedded official 2048-word list.",
	"Wipes intermediate secrets and never embeds secret values in errors.",
}

@(private)
_docs_ir_arr_334: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_335 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_336 := [?]string{
	"onaz:crypto/ripemd160",
	"onaz:crypto/secp256k1",
	"onaz:encoding/base58",
}

@(private)
_docs_ir_arr_337 := [?]string{
	"Master keys from seeds, CKD child derivation, and BIP-44 path parsing including hardened and non-hardened steps.",
	"EVM account key helper, public key neutering, fingerprints, and 78-byte extended key serialization.",
	"String serialization and non-allocating buffer formatting with key_wipe for secret disposal.",
}

@(private)
_docs_ir_arr_338: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_339 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_340 := [?]string{
	"onaz:crypto/ripemd160",
}

@(private)
_docs_ir_arr_341 := [?]string{
	"HMAC-SHA-512 Ed25519 master keys, hardened child derivation, and path parsing matching BIP-32 rules.",
	"Solana and Sui account helpers, 32-byte and 33-byte SLIP-0010 public keys, and fingerprints.",
	"Key wiping and tests against SLIP-0010 vectors and pinned Solana/Sui mnemonic accounts.",
}

@(private)
_docs_ir_arr_342: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_343 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_344 := [?]string{
	"One-shot hash and hash160 plus incremental init/update/final context.",
	"Implemented from the published pseudocode with no C bindings.",
	"Fixed 20-byte Digest and 64-byte block size.",
}

@(private)
_docs_ir_arr_345: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_346 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_347 := [?]string{
	"Standard Blowfish key schedule and 8-byte block encrypt/decrypt.",
	"Salted Eksblowfish expansion used by OpenSSH bcrypt_pbkdf.",
	"No OS dependencies or C bindings; zero-init Cipher is valid.",
}

@(private)
_docs_ir_arr_348: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_349 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_350 := [?]string{
	"onaz:crypto/blowfish",
}

@(private)
_docs_ir_arr_351 := [?]string{
	"OpenSSH striped output layout and XOR accumulation across rounds.",
	"Zero-allocation derive_into path plus allocating derive helper.",
	"Compatible with OpenSSH private-key decryption and bounded to OpenSSH limits.",
}

@(private)
_docs_ir_arr_352: [2]docs_ir.Api_Item

@(private)
_docs_ir_arr_353 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_354 := [?]string{
	"onaz:chain/evm/types",
	"onaz:crypto/secp256k1",
}

@(private)
_docs_ir_arr_355 := [?]string{
	"Web3 Secret Storage v3 keystore encrypt/decrypt with scrypt or PBKDF2 and authenticated MAC verification.",
	"Binary ONZV vault seal/open with Argon2id and XChaCha20-Poly1305, explicit cost parameters, and header AAD.",
	"Crash-safe private save_file with fsync and atomic rename; file helpers compile out on js/wasm.",
}

@(private)
_docs_ir_arr_356: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_357: [10]docs_ir.Package_Spec

@(private)
_docs_ir_arr_358 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_359 := [?]string{
	"onaz:encoding/codec",
}

@(private)
_docs_ir_arr_360 := [?]string{
	"Strict YAML 1.2 Core Schema scalar resolution with duplicate-key rejection and anchor/alias support.",
	"Flat node IDs with on-demand value access, canonical or style-preserving emitter, events, and JSON conversion.",
	"Reflection marshal/unmarshal and format-preserving scalar editing; file helpers excluded from js/wasm.",
}

@(private)
_docs_ir_arr_361: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_362 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_363 := [?]string{
	"onaz:encoding/codec",
}

@(private)
_docs_ir_arr_364 := [?]string{
	"TOML 1.1 parsing including dotted keys, arrays of tables, inline tables, datetimes, and multi-line strings.",
	"Arena-backed Document DOM with table_get lookup plus canonical TOML and JSON emitters.",
	"Reflection marshal/unmarshal with struct tags, map support, custom hooks, and a procedural Builder; file helpers excluded from js/wasm.",
}

@(private)
_docs_ir_arr_365: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_366 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_367 := [?]string{
	"Reflection field caches, struct tag parsing, and nullable pointer/union/Maybe unwrapping.",
	"Checked numeric narrowing, map-entry collection with key sorting, and bit-set reads.",
	"Error paths and shared Unmarshal_Error kinds used by TOML and YAML.",
}

@(private)
_docs_ir_arr_368: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_369 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_370 := [?]string{
	"onaz:encoding/codec",
}

@(private)
_docs_ir_arr_371 := [?]string{
	"Low-tier Encoder/Decoder for tags, varints, fixed widths, lengths, packed fields, sub-decoders, and strict validation.",
	"High-tier reflection marshal/unmarshal from Odin structs with pb struct tags and proto3 default omission.",
	"33-bit field number bounds, strict UTF-8 checks, overflow detection, and bounded recursion depth.",
}

@(private)
_docs_ir_arr_372: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_373 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_374 := [?]string{
	"Byte, string, bool, integer, and nested-list encoding over a reusable dynamic buffer.",
	"Strict canonical decoding with bounded depth, short/long form validation, and zero-copy payload views.",
	"One-shot helpers and whole-payload validate; independent of EVM types.",
}

@(private)
_docs_ir_arr_375: [11]docs_ir.Api_Item

@(private)
_docs_ir_arr_376 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_377 := [?]string{
	"Exact leading-zero handling and 32-bit limb conversion for Bitcoin alphabet encoding.",
	"Base58Check with double-SHA256 checksum verification.",
	"Allocating and caller-buffer *_into helpers plus safe maximum length calculators.",
}

@(private)
_docs_ir_arr_378: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_379 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_380 := [?]string{
	"Reflection marshal/unmarshal for structs, enums, tuples, options, sequences, strings, and ULEB128 lengths.",
	"Low-level Encoder/Decoder with strict boolean, option, ULEB128, UTF-8, and sequence limits.",
	"Depth and length caps plus canonical trailing-byte rejection.",
}

@(private)
_docs_ir_arr_381: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_382 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_383 := [?]string{
	"Decodes raw, RLE, compressed, skippable, and concatenated frames plus raw and formatted dictionaries.",
	"Encoder emits valid RFC 8878 frames with levels 1 to 22, content checksum option, and streaming API.",
	"Zero foreign imports and bounded table/output checks; decoder tables live inline in fixed arrays.",
}

@(private)
_docs_ir_arr_384: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_385 := [?]string{
	"linux",
	"windows",
	"darwin",
	"wasm",
}

@(private)
_docs_ir_arr_386 := [?]string{
	"onaz:encoding/njson",
}

@(private)
_docs_ir_arr_387 := [?]string{
	"Zero reflection and zero struct tags: compile-time v.field proc groups bind all integer widths (i8..i64, u8..u64, int, uint), floats (f32/f64), bool, string, slices, dynamic/fixed arrays, nested objects, and struct arrays (array_of).",
	"Valibot-style left-to-right pipes with Odin implicit enum selectors (.Required, .Trim, .Lower, .Email, .Positive, .Finite, .Unique), inline step storage on the stack, per-step/global custom messages, and .Fail_Fast or collect-all modes.",
	"Three-layer performance design: Layer 0 contextless primitives, Layer 1 zero-alloc sans-I/O *_into streaming engine over njson.Cursor, and Layer 2 OS-thread v.Pool batch driver with benchmark-calibrated single-core auto-switch.",
}

@(private)
_docs_ir_arr_388: [12]docs_ir.Api_Item

@(private)
_docs_ir_arr_389: [9]docs_ir.Package_Spec

@(private)
_docs_ir_arr_390 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_391 := [?]string{
	"U256/I256 arithmetic, conversions, formatting, and Ethereum unit parsing and formatting.",
	"Keccak-256, EIP-55 checksummed addresses, hashes, and EIP-2 low-S signature helpers.",
	"Fixed-size stack values with no heap allocation on arithmetic primitives.",
}

@(private)
_docs_ir_arr_392: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_393 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_394 := [?]string{
	"onaz:chain/evm/types",
	"onaz:crypto/secp256k1",
	"onaz:encoding/rlp",
}

@(private)
_docs_ir_arr_395 := [?]string{
	"Legacy, EIP-2930, EIP-1559, and EIP-7702 transaction types with strict EIP-2718 encode and decode.",
	"Signing preimages, transaction hashes, local secp256k1 signing, and EIP-2-enforced sender recovery.",
	"EIP-7702 authorization hashing and signing plus owned buffer destruction helpers.",
}

@(private)
_docs_ir_arr_396: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_397 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_398 := [?]string{
	"onaz:chain/evm/types",
}

@(private)
_docs_ir_arr_399 := [?]string{
	"ABI type parsing and canonicalisation, head/tail encoding, strict decoding, and abi.encodePacked.",
	"Function selectors, event topics, indexed event log decoding, and Error/Panic/custom revert decoding.",
	"Standard solc and Foundry JSON ABI parsing with tuple and array component support.",
}

@(private)
_docs_ir_arr_400: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_401 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_402 := [?]string{
	"onaz:chain/evm/types",
}

@(private)
_docs_ir_arr_403 := [?]string{
	"personal_sign and validator-data EIP-191 hashes with no heap allocation.",
	"EIP-712 encodeType, typeHash, hashStruct, domainSeparator, and signing hash over typed values.",
	"MetaMask eth_signTypedData_v4 JSON parsing and transitive dependency discovery.",
}

@(private)
_docs_ir_arr_404: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_405 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_406 := [?]string{
	"onaz:chain/evm/eip712",
	"onaz:chain/evm/tx",
	"onaz:chain/evm/types",
	"onaz:crypto/bip32",
	"onaz:crypto/bip39",
	"onaz:crypto/secp256k1",
	"onaz:crypto/vault",
}

@(private)
_docs_ir_arr_407 := [?]string{
	"Constructors from secret bytes, hex, keystore JSON, random, mnemonic, or HD account index.",
	"One dispatch surface for address lookup and signing EIP-191 messages, EIP-712 typed data, transactions, and authorizations.",
	"External signer callbacks receive complete payloads; signer storage is wiped on destroy.",
}

@(private)
_docs_ir_arr_408: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_409 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_410 := [?]string{
	"onaz:chain/evm/abi",
	"onaz:chain/evm/client",
	"onaz:chain/evm/rpc",
	"onaz:chain/evm/types",
	"onaz:text/unicode_norm",
}

@(private)
_docs_ir_arr_411 := [?]string{
	"Full ENSIP-15 name normalization with emoji, confusables, whole-script checks, and NFC.",
	"EIP-137 namehash and labelhash, ENSIP-10 DNS wire encoding, and Universal Resolver calldata builders and decoders.",
	"High-level resolve_address, reverse lookup_address, text records, and contenthash decode over the EVM client.",
}

@(private)
_docs_ir_arr_412: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_413 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_414 := [?]string{
	"onaz:chain/evm/types",
	"onaz:net/jsonrpc",
}

@(private)
_docs_ir_arr_415 := [?]string{
	"HTTP, WebSocket, mock, and custom transports behind a tagged union with no vtables.",
	"Typed methods for chain ID, balances, blocks, calls, gas, receipts, logs, fees, and raw transaction sends.",
	"Strict QUANTITY/DATA parsing, request builders, response envelopes, and WebSocket subscription support.",
}

@(private)
_docs_ir_arr_416: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_417 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_418 := [?]string{
	"onaz:chain/evm/abi",
	"onaz:chain/evm/eip712",
	"onaz:chain/evm/rpc",
	"onaz:chain/evm/signer",
	"onaz:chain/evm/tx",
	"onaz:chain/evm/types",
}

@(private)
_docs_ir_arr_419 := [?]string{
	"Fills, signs, sends, and waits for transactions with cached chain id and nonce handling.",
	"Contract calls with ABI encoding, decoding, and revert decoding plus ERC-20, ERC-721, ERC-1155, and Multicall3 helpers.",
	"EIP-1193 wallet request bridge with opt-in eth_sign controls and calldata builders.",
}

@(private)
_docs_ir_arr_420: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_421 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_422 := [?]string{
	"onaz:chain/evm/abi",
	"onaz:chain/evm/client",
	"onaz:chain/evm/eip712",
	"onaz:chain/evm/rpc",
	"onaz:chain/evm/signer",
	"onaz:chain/evm/types",
	"onaz:crypto/secp256k1",
}

@(private)
_docs_ir_arr_423 := [?]string{
	"Strict EIP-4361 ABNF parser and byte-exact formatter for every SIWE field.",
	"EIP-191 EOA verification, EIP-1271 contract signatures, and ERC-6492 counterfactual wallet verification.",
	"Domain, nonce, scheme, chain ID, and time validation with signing through the EVM signer.",
}

@(private)
_docs_ir_arr_424: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_425 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_426 := [?]string{
	"onaz:crypto/bip39",
	"onaz:crypto/slip10",
	"onaz:encoding/base58",
}

@(private)
_docs_ir_arr_427 := [?]string{
	"Pubkey, Signature, and Hash Base58 codecs, Ed25519 keypairs from seeds, SLIP-10 accounts, BIP-39 mnemonics, and CLI JSON.",
	"Legacy and v0 message compilation and serialization, signed transactions, and strict compact-u16 and verification.",
	"System, ComputeBudget, Memo, SPL TransferChecked, and associated-token-address helpers, plus PDA derivation.",
}

@(private)
_docs_ir_arr_428: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_429 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_430 := [?]string{
	"onaz:chain/solana/core",
	"onaz:encoding/base58",
	"onaz:net/jsonrpc",
}

@(private)
_docs_ir_arr_431 := [?]string{
	"High-level typed read calls, transaction sends, simulation, prioritization fees, and token account queries.",
	"Confirmation polling with commitment and timeout and WebSocket subscription support through net/jsonrpc.",
	"Re-exported HTTP, WebSocket, mock, and custom transports plus strict value parsers and request builders.",
}

@(private)
_docs_ir_arr_432: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_433 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_434 := [?]string{
	"onaz:crypto/bip39",
	"onaz:crypto/slip10",
	"onaz:encoding/base58",
	"onaz:encoding/bcs",
}

@(private)
_docs_ir_arr_435 := [?]string{
	"Ed25519 keypairs from seed, mnemonic, or suiprivkey Bech32 and 0x-hex address formatting.",
	"Sui intent message digests for TransactionData and PersonalMessage with base64 serialized signatures.",
	"BCS TransactionData V1 codec, pay_sui builder, transaction digest, and signature verification.",
}

@(private)
_docs_ir_arr_436: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_437 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_438 := [?]string{
	"onaz:chain/sui/core",
	"onaz:encoding/base58",
	"onaz:net/jsonrpc",
}

@(private)
_docs_ir_arr_439 := [?]string{
	"Typed balance, coin, object, transaction, event, and dry-run/execute calls with owned result types.",
	"One-call pay_sui_and_execute performs gas price lookup, coin selection, pay_sui, dry run, sign, and execute.",
	"HTTP, mock, and custom transports, strict parsers, request builders, and result decoders.",
}

@(private)
_docs_ir_arr_440: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_441 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_442 := [?]string{
	"onaz:crypto/bip39",
	"onaz:crypto/secp256k1",
	"onaz:crypto/slip10",
	"onaz:encoding/protobuf",
}

@(private)
_docs_ir_arr_443 := [?]string{
	"Ed25519 and ECDSA keys from seeds, DER, or Hedera mnemonic derivation paths, with signing and verification.",
	"HIP-15 account ID parsing and formatting with checksums and EVM address conversions.",
	"Protobuf-encoded TransactionBody and CryptoTransfer builders, signed transactions, SHA-384 hashes, and verification.",
}

@(private)
_docs_ir_arr_444: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_445 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_446 := [?]string{
	"onaz:chain/hedera/core",
	"onaz:net/http",
}

@(private)
_docs_ir_arr_447 := [?]string{
	"High-level endpoints for account info, balances, tokens, transactions, exchange rates, fees, network nodes, and contract call simulation.",
	"Bounded link-following paginators for paged endpoints with explicit max_pages limits.",
	"HTTP, mock, and custom transports, strict JSON decoders, URL query builders, and owned result destructors.",
}

@(private)
_docs_ir_arr_448: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_449 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_450 := [?]string{
	"onaz:chain/evm/eip712",
	"onaz:chain/evm/signer",
	"onaz:chain/evm/tx",
	"onaz:chain/evm/types",
	"onaz:chain/hedera/core",
	"onaz:chain/solana/core",
	"onaz:chain/sui/core",
	"onaz:crypto/bip32",
	"onaz:crypto/bip39",
	"onaz:crypto/secp256k1",
	"onaz:crypto/slip10",
	"onaz:crypto/vault",
}

@(private)
_docs_ir_arr_451 := [?]string{
	"One wallet for EVM, Solana, Sui, Hedera Ed25519, and Hedera ECDSA with per-chain derivation paths and address formats.",
	"BIP-39 mnemonic or single-key import, password unlock/lock/change, add/remove accounts, and optional Hedera account mappings.",
	"Message and transaction signing dispatch plus crash-safe OWAL files combining authenticated metadata and an Argon2id vault blob; file helpers excluded from js/wasm.",
}

@(private)
_docs_ir_arr_452: [10]docs_ir.Api_Item

@(private)
_docs_ir_arr_453: [16]docs_ir.Package_Spec

@(private)
_docs_ir_arr_454 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_455 := [?]string{
	"onaz:encoding/yaml",
	"onaz:pack/core",
	"onaz:pack/linux",
	"onaz:pack/windows",
}

@(private)
_docs_ir_arr_456 := [?]string{
	"One Config struct drives file, folder, and icon collection plus Linux and Windows packaging.",
	"Compose-style pack.yml loading backed by onaz:encoding/yaml and deterministic build IDs.",
	"run_linux, run_windows, run_bash, and run_pwsh update release manifests and report artifacts.",
}

@(private)
_docs_ir_arr_457: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_458 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_459 := [?]string{
	"Deterministic SHA-256, SHA-1, MD5, and 9-hex build_id computation.",
	"POSIX ustar tar, ar, and SVR4 newc cpio archive writers plus gzip, zlib, raw DEFLATE, and zstd wrappers.",
	"ELF GLIBC minimum version scanner, /usr layout builder, atomic file writer, and JSON manifest upsert.",
}

@(private)
_docs_ir_arr_460: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_461 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_462 := [?]string{
	"onaz:pack/core",
}

@(private)
_docs_ir_arr_463 := [?]string{
	"Writes little-endian SquashFS v4 images with automatic ancestor directory synthesis.",
	"128 KiB data blocks, 8 KiB metadata blocks, symlinks, executable bits, and 4 KiB trailing padding.",
	"Uses core:compress/deflate with no mksquashfs tool dependency and cross-compiles cleanly.",
}

@(private)
_docs_ir_arr_464: [1]docs_ir.Api_Item

@(private)
_docs_ir_arr_465 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_466 := [?]string{
	"onaz:pack/core",
	"onaz:pack/squashfs",
}

@(private)
_docs_ir_arr_467 := [?]string{
	"Pure-Odin .deb, .rpm, Arch .pkg.tar.zst, .tar.zst/.tar.gz, .run, and .AppImage writers.",
	"Every builder atomically updates linux-manifest.json with hashes, size, version, arch, and glibc floor.",
	"Configurable online install.sh with distro detection, SHA-256 verification, and uninstall support.",
}

@(private)
_docs_ir_arr_468: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_469 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_470 := [?]string{
	"onaz:pack/core",
}

@(private)
_docs_ir_arr_471 := [?]string{
	"Pure-Odin MS-CFB v3 container, MS-CAB v1.3 MSZIP cabinet, MSI tables, summary information, and custom actions.",
	"Built-in dialogs plus optional MsiEmbeddedUI DLL embedding, shortcuts, registry, and PATH entries.",
	"Deterministic installers built on Linux, Windows, and macOS hosts with no WiX or COM dependencies.",
}

@(private)
_docs_ir_arr_472: [3]docs_ir.Api_Item

@(private)
_docs_ir_arr_473 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_474 := [?]string{
	"onaz:app",
	"onaz:gfx/canvas",
	"onaz:platform",
	"onaz:ui",
	"onaz:ui/theme",
}

@(private)
_docs_ir_arr_475 := [?]string{
	"680x460 two-column wizard with custom draggable titlebar, step sidebar, animated progress bar, and light/dark themes.",
	"Preset run_window launcher or embeddable wizard_build and wizard_commit inside a custom UI frame loop.",
	"Zero OS APIs and zero idle CPU through onaz:app runner integration; cross-compiles to Linux, Windows, and macOS.",
}

@(private)
_docs_ir_arr_476: [7]docs_ir.Api_Item

@(private)
_docs_ir_arr_477 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_478 := [?]string{
	"Inline-cell double-buffered screen with grapheme-aware cells and minimal SGR style deltas.",
	"Zero-allocation sans-I/O input parser for keys, kitty keyboard, SGR mouse, bracketed paste, and resize events.",
	"Linux TTY driver with raw mode, guaranteed restore, signal hooks, and non-Linux Unsupported stubs.",
}

@(private)
_docs_ir_arr_479: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_480 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_481 := [?]string{
	"onaz:term",
}

@(private)
_docs_ir_arr_482 := [?]string{
	"Constraint-based horizontal and vertical layout split with Length, Min, Max, Percentage, Ratio, and Fill.",
	"Block, Paragraph, List, Table, Tabs, Gauge, Line_Gauge, Sparkline, Bar_Chart, and Scrollbar renderers.",
	"Inline text, confirm, single-select, and multi-select prompt state machines with no terminal I/O.",
}

@(private)
_docs_ir_arr_483: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_484 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_485 := [?]string{
	"Strict BEP 3 decoder and canonical encoder with duplicate-key rejection and depth cap.",
	"BEP 52 v2 and hybrid metainfo parsing/creation with piece-layer validation and info hashes computed over exact bytes.",
	"magnet urn:btih hex/base32 and urn:btmh parsing, formatting, and owned-value cleanup.",
}

@(private)
_docs_ir_arr_486: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_487 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_488 := [?]string{
	"onaz:bittorrent/bencode",
	"onaz:net/http",
}

@(private)
_docs_ir_arr_489 := [?]string{
	"HTTP(S) announce and scrape over onaz:net/http plus UDP announce and scrape with a reusable Udp_Client.",
	"Compact and dictionary peer parsing, scrape counts, and multi-info-hash scrape helpers.",
	"BEP 12 tiered tracker manager state machine with failure backoff and completed/shutdown events.",
}

@(private)
_docs_ir_arr_490: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_491 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_492 := [?]string{
	"onaz:bittorrent/bencode",
}

@(private)
_docs_ir_arr_493 := [?]string{
	"Bencoded KRPC query/response/error codec with compact nodes and peer lists for IPv4 and IPv6.",
	"XOR routing tables with k-buckets, rotating-secret token manager, bounded peer and item stores, and iterative lookups.",
	"BEP-42 node ID generation, BEP-44 get/put/sample_infohashes drivers, persistence, and rate limiting.",
}

@(private)
_docs_ir_arr_494: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_495 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_496 := [?]string{
	"HLS master/media playlist and DASH MPD parsing with segment templates, timelines, byte ranges, and encryption metadata.",
	"Media URL sniffing, panel gating, segment patterns, and sorted deduplicated video menu builders.",
	"Facebook, Instagram, TikTok, and X/Twitter page-data handlers with unified site dispatch.",
}

@(private)
_docs_ir_arr_497: [5]docs_ir.Api_Item

@(private)
_docs_ir_arr_498 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_499 := [?]string{
	"onaz:net/http",
}

@(private)
_docs_ir_arr_500 := [?]string{
	"Watch-page and player-response extraction, InnerTube client chain, itag table, and menu building.",
	"Streams, captions, Google Drive playback answers, and progress merging per itag.",
	"Hook-based JS challenge solver keeps QuickJS out of the parent package.",
}

@(private)
_docs_ir_arr_501: [3]docs_ir.Api_Item

@(private)
_docs_ir_arr_502 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_503 := [?]string{
	"onaz:download/detect/youtube",
	"onaz:js",
}

@(private)
_docs_ir_arr_504 := [?]string{
	"Wraps one QuickJS engine as a reusable Solver with memory and timeout limits re-applied per eval.",
	"Returns the evaluation result string allocated with the caller allocator and frees partial results on error.",
	"Separate subpackage so applications without QuickJS never link it; solver_create returns false without an archive.",
}

@(private)
_docs_ir_arr_505: [4]docs_ir.Api_Item

@(private)
_docs_ir_arr_506 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_507 := [?]string{
	"Bounds-checked MP4, TS, and Matroska readers and writers with in-place boxes, EBML, and PCM/ADTS/H.264 helpers.",
	"Concatenated multi-part input reader, container probe, paced writer, progress sink, and resumable checkpoints.",
	"Remuxes video plus optional audio and subtitles into MP4, TS, or MKV with substream conversion and warnings.",
}

@(private)
_docs_ir_arr_508: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_509 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_510 := [?]string{
	"onaz:gfx/image",
	"onaz:net/http",
}

@(private)
_docs_ir_arr_511 := [?]string{
	"Derives stable thumbnail URLs from YouTube and other page URLs.",
	"Size-capped HTTP fetch and 96x64 Cover decode/cache with atomic cache writes.",
	"Compact cached pixel format encode/decode and read-only cache lookup.",
}

@(private)
_docs_ir_arr_512: [6]docs_ir.Api_Item

@(private)
_docs_ir_arr_513 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_514 := [?]string{
	"Normalizes addresses, extracts file name patterns, and validates wildcard ranges like IDM's Batch Download dialog.",
	"Expands numbered 001-style or letter a-z ranges into owned item addresses with count limits.",
	"Allocation-free check path and first/second/last preview lines without expanding huge ranges.",
}

@(private)
_docs_ir_arr_515: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_516 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_517 := [?]string{
	"Caller-storage pool with inline pump or N worker threads, per-job result and progress rings, and no post-init allocation.",
	"Priorities, backpressure policies, cooperative cancellation, and one coalesced wake per batch.",
	"parallel_for helper fans work chunks across workers while preserving result ordering.",
}

@(private)
_docs_ir_arr_518: [14]docs_ir.Api_Item

@(private)
_docs_ir_arr_519 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_520 := [?]string{
	"Embedded two-level decomposition, combining-class, and composition tables generated from Unicode 17.0.0.",
	"All four UAX #15 normalization forms with Hangul algorithmic handling and quick-check fast paths.",
	"Streaming Normalizer over a caller strings.Builder plus low-level rune decomposition and composition helpers.",
}

@(private)
_docs_ir_arr_521: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_522 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_523 := [?]string{
	"Allocation-free lookups over caller-generated blob and offset/length tables with bounds-safe fallbacks.",
	"Locale tag matching, fallback chains, and OS language detection.",
	"CLDR integer plural categories, optional plural tables, and allocation-free {name} placeholder formatting.",
}

@(private)
_docs_ir_arr_524: [8]docs_ir.Api_Item

@(private)
_docs_ir_arr_525 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_526 := [?]string{
	"One runtime and global context per Engine with no std/os modules, files, network, or timers.",
	"Heap, stack, wall-clock timeout, and cancellation limits with typed Value handles and property access.",
	"Host callbacks with structured return helpers; native archives built per OS, with clean Unsupported stubs elsewhere.",
}

@(private)
_docs_ir_arr_527: [9]docs_ir.Api_Item

@(private)
_docs_ir_arr_528 := [?]string{
	"linux",
	"windows",
	"darwin",
}

@(private)
_docs_ir_arr_529 := [?]string{
	"One append-only log file per process in <data dir>/logs with size rotation, backups, start/exit lines, and no per-line allocation.",
	"Text or JSON lines, custom file/stderr outputs with independent formats, and fields attached to direct log calls.",
	"Validated file names, process labels, env switches, and redact_url for safe URL logging.",
}

@(private)
_docs_ir_arr_530: [10]docs_ir.Api_Item

@(private)
_docs_ir_arr_531: [22]docs_ir.Package_Spec

@(private)
_docs_ir_arr_532: [8]docs_ir.Package_Group

@(private)
_docs_ir_init_0 :: proc "contextless"() {
	_docs_ir_arr_4[0] = docs_ir.Card_Item{key = "paradigm", title = "Paradigm", description = "The ownership, frame, I/O and zero-idle-cost rules every Onaz package follows."}
	_docs_ir_arr_4[1] = docs_ir.Card_Item{key = "quickstart", title = "Quickstart", description = "Add Onaz to a project, run the playground, and run the repository gates."}
	_docs_ir_arr_4[2] = docs_ir.Card_Item{key = "ui", title = "UI guide", description = "onaz:ui, Precision Compact theme tokens, overlays and the frame contract."}
	_docs_ir_arr_4[3] = docs_ir.Card_Item{key = "net", title = "Network guide", description = "Sans-I/O protocol cores and drivers for loop, HTTP, WebSocket, SSH and more."}
	_docs_ir_arr_4[4] = docs_ir.Card_Item{key = "db", title = "Database guide", description = "The shared onaz:db tagged-union layer and the SQLite, PostgreSQL, MySQL and Turso drivers."}
	_docs_ir_arr_4[5] = docs_ir.Card_Item{key = "encoding", title = "Encoding guide", description = "YAML 1.2, TOML 1.1, protobuf, RLP, Base58, BCS and Zstandard."}
	_docs_ir_arr_4[6] = docs_ir.Card_Item{key = "crypto", title = "Crypto guide", description = "Vault storage, sans-I/O TLS, secp256k1 and BIP key derivation."}
	_docs_ir_arr_4[7] = docs_ir.Card_Item{key = "pack", title = "Packaging guide", description = "One packaging API for pack.yml, pack.Config and low-level Linux and Windows builders."}
	_docs_ir_arr_4[8] = docs_ir.Card_Item{key = "benchmarks", title = "Benchmarks", description = "Dated measured results for HTTP, loops, WebSocket, databases and encoders."}
	_docs_ir_arr_4[9] = docs_ir.Card_Item{key = "agents", title = "AI and agents", description = "Use the onaz CLI, llms.txt and the mandatory Odin rules with coding agents."}
	_docs_ir_arr_5[0] = docs_ir.Tree_Node{name = "ui/ and ui/theme, ui/overlay, ui/dialog, ui/toast, ui/tooltip, ui/color_picker"}
	_docs_ir_arr_5[1] = docs_ir.Tree_Node{name = "app/ and platform/ (Windows, Linux Wayland, desktop protocols)"}
	_docs_ir_arr_5[2] = docs_ir.Tree_Node{name = "gfx/canvas, gfx/image, gfx/text"}
	_docs_ir_arr_5[3] = docs_ir.Tree_Node{name = "net/loop, net/http, net/ws, net/ssh, net/sftp, net/jsonrpc, net/dns, net/dial"}
	_docs_ir_arr_5[4] = docs_ir.Tree_Node{name = "db/ and db/sqlite, db/postgres, db/mysql, db/turso"}
	_docs_ir_arr_5[5] = docs_ir.Tree_Node{name = "encoding/ (yaml, toml, protobuf, rlp, base58, bcs) and compress/zstd"}
	_docs_ir_arr_5[6] = docs_ir.Tree_Node{name = "crypto/ (vault, tls, tls12, secp256k1, bip32, bip39, slip10, ripemd160, blowfish, bcrypt_pbkdf)"}
	_docs_ir_arr_5[7] = docs_ir.Tree_Node{name = "chain/, pack/, task/, term/, text/, log/, i18n/, js/"}
	_docs_ir_arr_6[0] = docs_ir.Tree_Node{name = "benchmarks.md"}
	_docs_ir_arr_6[1] = docs_ir.Tree_Node{name = "port-plan.md"}
	_docs_ir_arr_6[2] = docs_ir.Tree_Node{name = "let-ai-learn.md"}
	_docs_ir_arr_6[3] = docs_ir.Tree_Node{name = "content/ (canonical YAML documentation catalog)"}
	_docs_ir_arr_7[0] = docs_ir.Tree_Node{name = "gate/ (just check, just test, just check-cross, just check-wasm)"}
	_docs_ir_arr_7[1] = docs_ir.Tree_Node{name = "docs_ir/ (catalog loader, validator, CLI renderers and llms.txt emitters)"}
	_docs_ir_arr_7[2] = docs_ir.Tree_Node{name = "bench_* harnesses"}
	_docs_ir_arr_8[0] = docs_ir.Tree_Node{name = "lib/", children = _docs_ir_arr_5[:]}
	_docs_ir_arr_8[1] = docs_ir.Tree_Node{name = "docs/", children = _docs_ir_arr_6[:]}
	_docs_ir_arr_8[2] = docs_ir.Tree_Node{name = "tools/", children = _docs_ir_arr_7[:]}
	_docs_ir_arr_8[3] = docs_ir.Tree_Node{name = "playground/"}
	_docs_ir_arr_8[4] = docs_ir.Tree_Node{name = "justfile"}
	_docs_ir_arr_8[5] = docs_ir.Tree_Node{name = "README.md and AGENTS.md"}
	_docs_ir_arr_9[0] = docs_ir.Heading_Block{level = 2, text = "What Onaz is"}
	_docs_ir_arr_9[1] = docs_ir.Paragraph_Block{text = "Onaz is a performance and low-RAM Odin library collection. Its packages live under `lib/` and are imported through the `onaz:` collection, so an application chooses only the packages it uses. It is not a framework: it owns no event loop and no threads, and it allocates nothing behind the caller's back."}
	_docs_ir_arr_9[2] = docs_ir.Paragraph_Block{text = "The collection spans a headless immediate-style UI core and native backends, sans-I/O networking and database protocol cores with thin drivers, configuration and binary codecs, pure-Odin compression and cryptography, and a cross-platform packager."}
	_docs_ir_arr_9[3] = docs_ir.Callout_Block{kind = .Tip, title = "Start with the paradigm", body = "Read the paradigm page before writing host or protocol code. It states the contracts that make Onaz code correct: caller-owned storage, the UI frame lifecycle, and sans-I/O cores."}
	_docs_ir_arr_9[4] = docs_ir.Heading_Block{level = 2, text = "Design pillars"}
	_docs_ir_arr_9[5] = docs_ir.Bullets_Block{items = _docs_ir_arr_3[:]}
	_docs_ir_arr_9[6] = docs_ir.Heading_Block{level = 2, text = "Quick navigation"}
	_docs_ir_arr_9[7] = docs_ir.Cards_Block{items = _docs_ir_arr_4[:]}
	_docs_ir_arr_9[8] = docs_ir.Heading_Block{level = 2, text = "Repository layout"}
	_docs_ir_arr_9[9] = docs_ir.File_Tree_Block{nodes = _docs_ir_arr_8[:]}
	_docs_ir_arr_9[10] = docs_ir.Heading_Block{level = 2, text = "Minimal build with -collection:onaz=lib"}
	_docs_ir_arr_9[11] = docs_ir.Paragraph_Block{text = "All library packages live under `lib/`, so an external project passes `-collection:onaz=<path>/lib`. Inside this repository the collection root is `lib`: `-collection:onaz=lib`."}
	_docs_ir_arr_9[12] = docs_ir.Code_Block{lang = "odin", title = "main.odin", code = "package main\n\nimport \"onaz:gfx/canvas\"\n\nmain :: proc() {\n  pixels: [64]u32\n  c := canvas.canvas_make(pixels[:], 8, 8, 8)\n  dirty: [4]canvas.Rect\n  d: canvas.Damage\n  assert(canvas.damage_init(&d, dirty[:], 8, 8) == nil)\n  assert(canvas.damage_add(&d, {2, 2, 4, 4}) == nil)\n  for r in canvas.damage_rects(&d) {\n    canvas.fill_rect(&c, r, canvas.rgba(20, 80, 200, 255))\n  }\n  assert(pixels[0] == 0 && pixels[18] != 0)\n}\n"}
	_docs_ir_arr_9[13] = docs_ir.Code_Block{lang = "sh", title = "Run from the project directory", code = "odin run . -collection:onaz=/path/to/odin-onaz/lib\n"}
	_docs_ir_arr_9[14] = docs_ir.Paragraph_Block{text = "From the Onaz repository root, a single package can be tested with `odin test lib/gfx/canvas -collection:onaz=lib`; the full gate is `just check` and `just test`. Live network tests require explicit opt-in."}
	_docs_ir_arr_9[15] = docs_ir.Callout_Block{kind = .Info, title = "Platform support varies by package", body = "Platform support is documented per package in lib/.../README.md. Linux UI hosts use Wayland only; Windows uses Win32 APIs; only applications using js need its native archive prepared on Linux."}
	_docs_ir_arr_15[0] = docs_ir.Do_Dont_Item{title = "Stage side effects until the frame commits", lang = "odin", do_code = "clicked, _ := ui.button(&ctx, \"save\", \"Save\")\nif clicked {\n  pending_save = true\n}\ncommitted, _ := ui.frame_end(&ctx)\nif committed {\n  apply_pending(&app)\n}\n", dont_code = "clicked, _ := ui.button(&ctx, \"save\", \"Save\")\nif clicked {\n  apply_pending(&app)\n}\n_ = ui.frame_end(&ctx)\n", note = "Build returns are provisional; a rolled-back frame must not apply side effects."}
}

@(private)
_docs_ir_init_1 :: proc "contextless"() {
	_docs_ir_arr_15[1] = docs_ir.Do_Dont_Item{title = "Bind caller-owned storage to the UI context", lang = "odin", do_code = "th: theme.Theme\ntheme.init(&th)\nnodes: [256]ui.Node\nstrings_a: [8192]u8\nstrings_b: [8192]u8\ndamage: [16]canvas.Rect\ncfg := ui.Config{\n  nodes = nodes[:],\n  strings_a = strings_a[:],\n  strings_b = strings_b[:],\n  damage = damage[:],\n  theme = &th,\n  text = text_iface,\n}\nctx: ui.Context\nif err := ui.context_init(&ctx, cfg); err != nil {\n  return\n}\n", dont_code = "// There is no hidden allocator or implicit OS event loop.\n// Storage, theme and text interface are caller-owned by design.\nctx: ui.Context\n_ = ui.frame_begin(&ctx, surface, 800, 600, 1000)\n", note = "The context has no valid zero configuration; pass slabs, theme and a text interface."}
	_docs_ir_arr_15[2] = docs_ir.Do_Dont_Item{title = "Pair explicit allocations with cleanup", lang = "odin", do_code = "tree, err := yaml.parse(src, yaml.OPTS_DEFAULT, alloc)\nif err.code != nil {\n  return\n}\ndefer yaml.tree_destroy(&tree)\n", dont_code = "tree, err := yaml.parse(src, yaml.OPTS_DEFAULT, alloc)\nif err.code != nil {\n  return\n}\n// Leaving the tree undestroyed leaks its flat node array.\n_ = yaml.doc_root(&tree, 0)\n", note = "Owned results are freed with the same allocator, paired immediately with defer."}
	_docs_ir_arr_15[3] = docs_ir.Do_Dont_Item{title = "Keep OS code in backend files", lang = "odin", do_code = "// Core: parse bytes; no foreign imports, no OS packages.\nconsumed, written, ev, err := transport_feed(t, recv_buf, send_buf)\n", dont_code = "// Core: do not open sockets or call OS APIs directly.\n// A thin driver on core:net or onaz:net/loop owns the socket.\nsock := open_raw_socket(...)\n", note = "Compile-time backends select OS code; the core never imports or calls a backend."}
	_docs_ir_arr_16[0] = docs_ir.Paragraph_Block{text = "This breaks rollback: if frame_end fails, the previous tree is retained while the application already mutated its state. Stage the side effect and apply it only when frame_end returns committed."}
	_docs_ir_arr_17[0] = docs_ir.Paragraph_Block{text = "After frame_end arms the acknowledgement gate, call context_present_ack(true) after presenting or (false) after discarding the buffer, before the next dispatch or frame_begin. Discarding retains all unpresented damage."}
	_docs_ir_arr_18[0] = docs_ir.Paragraph_Block{text = "Damage-driven paint assumes the presented buffer still holds the previous frame's pixels. After a new surface, resize realloc, first frame or theme change, call context_damage_all before frame_begin."}
	_docs_ir_arr_19[0] = docs_ir.Paragraph_Block{text = "The host owns the loop. Block on OS events; when context_next_frame_at returns (0, false), arm no timer. Never add poll or sleep loops."}
	_docs_ir_arr_20[0] = docs_ir.Accordion_Item{title = "Applying an effect as soon as a widget returns true", blocks = _docs_ir_arr_16[:]}
	_docs_ir_arr_20[1] = docs_ir.Accordion_Item{title = "Forgetting present acknowledgement", blocks = _docs_ir_arr_17[:]}
	_docs_ir_arr_20[2] = docs_ir.Accordion_Item{title = "Repainting incrementally into a fresh buffer", blocks = _docs_ir_arr_18[:]}
	_docs_ir_arr_20[3] = docs_ir.Accordion_Item{title = "Assuming Onaz owns an event loop or polls when idle", blocks = _docs_ir_arr_19[:]}
	_docs_ir_arr_36[0] = docs_ir.Heading_Block{level = 2, text = "Identity: a library collection, not a framework"}
	_docs_ir_arr_36[1] = docs_ir.Paragraph_Block{text = "Onaz extends Odin with independent, lightweight packages. An application imports the packages it needs and keeps ownership of its event loop, memory and presentation. It owns no event loop and no threads, and it allocates nothing behind the caller's back."}
	_docs_ir_arr_36[2] = docs_ir.Paragraph_Block{text = "Each package has one responsibility. Core packages (protocols, parsers, codecs, database engines and the UI model) are OS-agnostic and contain no foreign imports and no OS API calls. OS code lives only in one backend package per OS, selected at compile time. The application drives the host and the core; the core never imports or calls a backend."}
	_docs_ir_arr_36[3] = docs_ir.Heading_Block{level = 2, text = "Core ideas and why they exist"}
	_docs_ir_arr_36[4] = docs_ir.Heading_Block{level = 3, text = "Caller-owned memory"}
	_docs_ir_arr_36[5] = docs_ir.Paragraph_Block{text = "The caller supplies the storage a package uses: node and string slabs for the UI, fixed packet buffers for protocol cores, or virtual-memory arenas for grouped lifetimes. Library packages never use `context.temp_allocator`; only applications may, with `free_all` per event batch or frame."}
	_docs_ir_arr_36[6] = docs_ir.Bullets_Block{items = _docs_ir_arr_12[:]}
	_docs_ir_arr_36[7] = docs_ir.Heading_Block{level = 3, text = "The host owns the loop and presentation"}
	_docs_ir_arr_36[8] = docs_ir.Paragraph_Block{text = "Onaz packages do not start threads or block on hidden I/O. A blocking driver blocks only inside the caller's own proc call, and async drivers run on a caller-owned onaz:net/loop. For the UI the host dispatches platform events, asks onaz:ui to build a frame, presents the caller's pixels and acknowledges presentation."}
	_docs_ir_arr_36[9] = docs_ir.Code_Block{lang = "text", title = "Ownership and call direction", code = "app  <->  host  <->  onaz:ui  <->  onaz:gfx/canvas\n                 ^                |\n                 |                v\n            caller-owned       caller-owned\n            storage/theme      pixel surface\nplatform backends feed host events; ui never calls a backend.\n"}
	_docs_ir_arr_36[10] = docs_ir.Heading_Block{level = 3, text = "Sans-I/O cores plus thin drivers"}
	_docs_ir_arr_36[11] = docs_ir.Paragraph_Block{text = "Every protocol package has a sans-I/O core and thin drivers: an async driver on onaz:net/loop and a blocking driver on core:net. Bytes go into the core through a feed proc; bytes come out into caller-owned buffers; events borrow from the receive buffer. Core:nbio is unused."}
	_docs_ir_arr_36[12] = docs_ir.Paragraph_Block{text = "One core serves both drivers, can be tested without a network, and matches the core/backend isolation rule. The extra call layer is not a measurable cost: bench_http measures the HTTP parser at 129.8 ns against 2,510.5 ns for a full loopback read, so the parser is 5.2% of a socket read and one driver-to-core call is about 0.04% of that read."}
	_docs_ir_arr_36[13] = docs_ir.Bullets_Block{items = _docs_ir_arr_13[:]}
	_docs_ir_arr_36[14] = docs_ir.Heading_Block{level = 3, text = "Immediate-style calls over a retained tree"}
	_docs_ir_arr_36[15] = docs_ir.Paragraph_Block{text = "Widget procs such as ui.button, ui.column and ui.label are called during each build, but they mutate a retained tree owned by the ui.Context. The core performs one hit-test, focus pass, layout pass and paint into a caller-supplied canvas.Canvas. There are no widget objects with vtables and no hidden heap for the tree."}
	_docs_ir_arr_36[16] = docs_ir.Paragraph_Block{text = "Widget procs return provisional results. ui.button reports clicked on the frame a pending activation is consumed; ui.toggle returns changed only on that frame; ui.slider, ui.tabs and ui.split_pane return pending values that win over the passed value until a commit consumes them. Adopt these results after a committed frame_end."}
	_docs_ir_arr_36[17] = docs_ir.Heading_Block{level = 3, text = "Frame lifecycle: dispatch, begin, build, end, present, ack"}
	_docs_ir_arr_36[18] = docs_ir.Bullets_Block{items = _docs_ir_arr_14[:]}
	_docs_ir_arr_36[19] = docs_ir.Paragraph_Block{text = "A rolled-back frame leaves previous state intact, and pending activations or edits fire once on the next committed frame from the application's point of view. When the host switches to a fresh or cleared buffer (new surface, resize realloc, first frame), call context_damage_all before frame_begin so the whole surface is repainted. context_theme_changed does the same after theme mutations."}
	_docs_ir_arr_36[20] = docs_ir.Heading_Block{level = 3, text = "Damage-driven repaint"}
	_docs_ir_arr_36[21] = docs_ir.Paragraph_Block{text = "onaz:gfx/canvas tracks dirty rectangles with canvas.Damage. The UI adds damage only where the frame changed and paints only those rects. Passing false to context_present_ack retains all unpresented damage; a true ack after a paint error retains only the failed rects. context_damage_rects exposes the painted damage for partial host presents."}
	_docs_ir_arr_36[22] = docs_ir.Heading_Block{level = 3, text = "Zero idle cost"}
	_docs_ir_arr_36[23] = docs_ir.Paragraph_Block{text = "Work state is allocated on demand and released when done, and idle loops block on OS events rather than polling or sleeping. Linux net/loop uses epoll, eventfd and timerfd; Windows uses AFD_POLL over an IOCP port; Darwin uses kqueue with EVFILT_USER and EVFILT_TIMER. After dispatch and frame_end, context_next_frame_at returns (0, false) when idle, meaning the host should block with no timer armed; animations wake only while active."}
	_docs_ir_arr_36[24] = docs_ir.Heading_Block{level = 3, text = "Scale in permille"}
	_docs_ir_arr_36[25] = docs_ir.Paragraph_Block{text = "Layout and metrics are expressed in logical pixels and converted to device pixels at the frame scale in permille (1000 = 1x). frame_begin takes the scale; scale_px rounds halves up with a minimum of 1 device pixel, and scale_of / scale_at expose the same conversion to overlay painters."}
	_docs_ir_arr_36[26] = docs_ir.Heading_Block{level = 3, text = "Theme tokens"}
	_docs_ir_arr_36[27] = docs_ir.Paragraph_Block{text = "Theme values are caller-owned tokens in onaz:ui/theme: colours (bg, surface, text, muted, accent, accent_text, border, hover, pressed, focus, selection, track, thumb, disabled and optional extended tokens) and i32 logical size fields (font_size, pad, gap, radius, focus_ring_w, scrollbar_w). No widget hard-codes a colour or size. theme.init and theme.init_dark fill Precision Compact defaults, theme.valid validates a theme, and theme.set_accent derives accent_text for contrast."}
	_docs_ir_arr_36[28] = docs_ir.Heading_Block{level = 2, text = "Rules as do/don't pairs"}
	_docs_ir_arr_36[29] = docs_ir.Do_Dont_Block{items = _docs_ir_arr_15[:]}
	_docs_ir_arr_36[30] = docs_ir.Heading_Block{level = 2, text = "Common mistakes"}
	_docs_ir_arr_36[31] = docs_ir.Accordions_Block{items = _docs_ir_arr_20[:]}
	_docs_ir_arr_36[32] = docs_ir.Heading_Block{level = 2, text = "Coming from other libraries"}
	_docs_ir_arr_36[33] = docs_ir.Table_Block{headers = _docs_ir_arr_21[:], rows = _docs_ir_arr_25[:]}
	_docs_ir_arr_36[34] = docs_ir.Heading_Block{level = 2, text = "Glossary"}
	_docs_ir_arr_36[35] = docs_ir.Table_Block{headers = _docs_ir_arr_26[:], rows = _docs_ir_arr_35[:]}
	_docs_ir_arr_40[0] = docs_ir.Paragraph_Block{text = "Shell (bash/zsh), with `just` and Odin available. The native Wayland playground targets a Linux Wayland desktop."}
}

@(private)
_docs_ir_init_2 :: proc "contextless"() {
	_docs_ir_arr_40[1] = docs_ir.Code_Block{lang = "sh", title = "Linux commands", code = "git clone https://github.com/Naz-Ovh/odin-onaz.git\ncd odin-onaz\n\nodin run . -collection:onaz=lib\nodin run . -collection:onaz=\"$HOME/odin-onaz/lib\"\n\njust playground\njust check\njust test\njust check-cross\njust check-wasm\nONAZ_SKIP_COMPOSITOR_SMOKE=1 just test\n"}
	_docs_ir_arr_41[0] = docs_ir.Paragraph_Block{text = "PowerShell 7.4+ is required for the `justfile` recipes because it uses `-CommandWithArgs` so positional arguments reach recipes."}
	_docs_ir_arr_41[1] = docs_ir.Code_Block{lang = "powershell", title = "Windows commands", code = "git clone https://github.com/Naz-Ovh/odin-onaz.git\nSet-Location odin-onaz\n\nodin run . -collection:onaz=lib\nodin run . -collection:onaz=\"C:\\src\\odin-onaz\\lib\"\n\njust playground\njust check\njust test\njust check-cross\njust check-wasm\n$env:ONAZ_SKIP_COMPOSITOR_SMOKE = \"1\"; just test\n"}
	_docs_ir_arr_42[0] = docs_ir.Paragraph_Block{text = "Shell (bash/zsh). The playground recipe exists for macOS hosts, but the primary native UI target is Linux Wayland; package support varies by package."}
	_docs_ir_arr_42[1] = docs_ir.Code_Block{lang = "sh", title = "macOS commands", code = "git clone https://github.com/Naz-Ovh/odin-onaz.git\ncd odin-onaz\n\nodin run . -collection:onaz=lib\nodin run . -collection:onaz=\"$HOME/odin-onaz/lib\"\n\njust playground\njust check\njust test\njust check-cross\njust check-wasm\nONAZ_SKIP_COMPOSITOR_SMOKE=1 just test\n"}
	_docs_ir_arr_43[0] = docs_ir.Tab_Item{label = "Linux", blocks = _docs_ir_arr_40[:]}
	_docs_ir_arr_43[1] = docs_ir.Tab_Item{label = "Windows", blocks = _docs_ir_arr_41[:]}
	_docs_ir_arr_43[2] = docs_ir.Tab_Item{label = "macOS", blocks = _docs_ir_arr_42[:]}
	_docs_ir_arr_44[0] = docs_ir.Heading_Block{level = 2, text = "1. Clone or add Onaz"}
	_docs_ir_arr_44[1] = docs_ir.Paragraph_Block{text = "Onaz is a directory of packages under `lib/`. Use it in place or copy it into another project, keeping the directory structure so sibling `onaz:` imports resolve."}
	_docs_ir_arr_44[2] = docs_ir.Code_Block{lang = "sh", title = "Clone the repository", code = "git clone https://github.com/Naz-Ovh/odin-onaz.git\ncd odin-onaz\n"}
	_docs_ir_arr_44[3] = docs_ir.Paragraph_Block{text = "To use it from another project, keep the checkout somewhere stable and point the Odin collection at its `lib/` directory."}
	_docs_ir_arr_44[4] = docs_ir.Heading_Block{level = 2, text = "2. Build with -collection:onaz=/path/to/odin-onaz/lib"}
	_docs_ir_arr_44[5] = docs_ir.Paragraph_Block{text = "All library packages live under `lib/`, so external projects pass `-collection:onaz=<path>/lib`. From this repository itself the collection root is `lib`: `-collection:onaz=lib`."}
	_docs_ir_arr_44[6] = docs_ir.Code_Block{lang = "odin", title = "main.odin", code = "package main\n\nimport \"onaz:gfx/canvas\"\n\nmain :: proc() {\n  pixels: [64]u32\n  c := canvas.canvas_make(pixels[:], 8, 8, 8)\n  dirty: [4]canvas.Rect\n  d: canvas.Damage\n  assert(canvas.damage_init(&d, dirty[:], 8, 8) == nil)\n  assert(canvas.damage_add(&d, {2, 2, 4, 4}) == nil)\n  for r in canvas.damage_rects(&d) {\n    canvas.fill_rect(&c, r, canvas.rgba(20, 80, 200, 255))\n  }\n  assert(pixels[0] == 0 && pixels[18] != 0)\n}\n"}
	_docs_ir_arr_44[7] = docs_ir.Code_Block{lang = "sh", title = "Run from the project directory", code = "odin run . -collection:onaz=/path/to/odin-onaz/lib\n"}
	_docs_ir_arr_44[8] = docs_ir.Paragraph_Block{text = "From the Onaz repository root, a single package's test can be run with `odin test lib/gfx/canvas -collection:onaz=lib`. Only applications using `lib/js/` need to prepare its native archive on Linux; platform support varies by package."}
	_docs_ir_arr_44[9] = docs_ir.Heading_Block{level = 2, text = "3. Run the native Wayland playground"}
	_docs_ir_arr_44[10] = docs_ir.Paragraph_Block{text = "On a Linux Wayland desktop, from the repository root, `just playground` builds and opens the native inspector using the same widgets as an application. The window host is separate from the library; applications using `onaz:ui` do not import the inspector."}
	_docs_ir_arr_44[11] = docs_ir.Code_Block{lang = "sh", title = "Open a component in the playground", code = "just playground\njust playground button\njust playground text-field\njust playground color-picker\njust playground --list\n"}
	_docs_ir_arr_44[12] = docs_ir.Paragraph_Block{text = "Change properties, try Tab and Space, switch between light and dark, and reset the example. The playground is owned by this repository; it is not part of the `onaz:ui` library API."}
	_docs_ir_arr_44[13] = docs_ir.Heading_Block{level = 2, text = "4. Run the gates: just check, just test, just check-cross, just check-wasm"}
	_docs_ir_arr_44[14] = docs_ir.Paragraph_Block{text = "Gate discovery is automatic through `tools/gate`: every directory holding `.odin` files is checked, tests run only where `*_test.odin` exists, and programs are checked without `-no-entry-point` while libraries use it. The same recipes run on Linux, macOS and Windows (PowerShell 7.4+)."}
	_docs_ir_arr_44[15] = docs_ir.Bullets_Block{items = _docs_ir_arr_39[:]}
	_docs_ir_arr_44[16] = docs_ir.Code_Block{lang = "sh", title = "Run the repository gates", code = "just check\njust test\njust check-cross\njust check-wasm\n"}
	_docs_ir_arr_44[17] = docs_ir.Paragraph_Block{text = "The platform live-compositor smoke tests self-skip when `WAYLAND_DISPLAY` is unset. On a machine with a display but no focused desktop, skip them explicitly without weakening the tests."}
	_docs_ir_arr_44[18] = docs_ir.Code_Block{lang = "sh", title = "Skip live-compositor smoke tests on Linux/macOS", code = "ONAZ_SKIP_COMPOSITOR_SMOKE=1 just test\n"}
	_docs_ir_arr_44[19] = docs_ir.Heading_Block{level = 2, text = "Platform commands"}
	_docs_ir_arr_44[20] = docs_ir.Tabs_Block{items = _docs_ir_arr_43[:]}
	_docs_ir_arr_44[21] = docs_ir.Callout_Block{kind = .Info, title = "Live network tests are opt-in", body = "Some packages include live tests behind explicit defines or environment flags. The default gate runs offline unit tests and loopback tests."}
	_docs_ir_arr_45[0] = docs_ir.Page{key = "overview", slug = "index", folder = "", title = "Overview", brief = "What Onaz is, the design pillars, and where to start reading.", aliases = _docs_ir_arr_1[:], see = _docs_ir_arr_2[:], blocks = _docs_ir_arr_9[:]}
	_docs_ir_arr_45[1] = docs_ir.Page{key = "paradigm", slug = "paradigm", folder = "", title = "Paradigm", brief = "Onaz's identity, ownership model, UI frame contract, sans-I/O split and do/don't rules.", aliases = _docs_ir_arr_10[:], see = _docs_ir_arr_11[:], blocks = _docs_ir_arr_36[:]}
	_docs_ir_arr_45[2] = docs_ir.Page{key = "quickstart", slug = "quickstart", folder = "", title = "Quickstart", brief = "Clone or add Onaz to an Odin project, run the playground, and run the repository gates.", aliases = _docs_ir_arr_37[:], see = _docs_ir_arr_38[:], blocks = _docs_ir_arr_44[:]}
	_docs_ir_arr_51[0] = docs_ir.Do_Dont_Item{title = "Apply button actions after a committed frame", lang = "odin", do_code = "clicked, _ := ui.button(&ctx, \"delete\", \"Delete\")\nif clicked {\n  pending_delete = true\n}\ncommitted, _ := ui.frame_end(&ctx)\nif committed && pending_delete {\n  remove_selected(&app)\n  pending_delete = false\n}\n", dont_code = "clicked, _ := ui.button(&ctx, \"delete\", \"Delete\")\nif clicked {\n  remove_selected(&app) // side effect runs before frame_end\n}\n_ = ui.frame_end(&ctx)\n", note = "If frame_end rolls back, the tree still shows the old state while the app already changed."}
	_docs_ir_arr_51[1] = docs_ir.Do_Dont_Item{title = "Adopt slider and tab results after commit", lang = "odin", do_code = "new_val, changed := ui.slider(&ctx, \"vol\", app.volume, {min_val = 0, max_val = 100})\nif changed {\n  pending_volume = new_val\n}\ncommitted, _ := ui.frame_end(&ctx)\nif committed && changed {\n  app.volume = pending_volume\n}\n", dont_code = "new_val, changed := ui.slider(&ctx, \"vol\", app.volume, {min_val = 0, max_val = 100})\nif changed {\n  app.volume = new_val // adopts a provisional pending drag value\n}\n_ = ui.frame_end(&ctx)\n", note = "slider, tabs and split_pane return pending values that win over the passed value until a commit consumes them."}
	_docs_ir_arr_51[2] = docs_ir.Do_Dont_Item{title = "Present the surface and acknowledge", lang = "odin", do_code = "committed, _ := ui.frame_end(&ctx)\n_ = committed\nif ui.context_needs_ack(&ctx) {\n  present(surface)\n  _ = ui.context_present_ack(&ctx, true)\n}\n", dont_code = "_ = ui.frame_end(&ctx)\npresent(surface) // no acknowledgement; gate stays armed\n", note = "frame_end never presents. Call context_present_ack(true) only after the host has submitted the buffer, or false when discarding it."}
	_docs_ir_arr_52[0] = docs_ir.Heading_Block{level = 2, text = "Headless retained core: onaz:ui"}
	_docs_ir_arr_52[1] = docs_ir.Paragraph_Block{text = "onaz:ui is a portable immediate-style widget core over a retained tree: caller-owned storage, staged/committed frames with rollback, one hit-test, focus and layout pass, and painting into a caller-supplied onaz:gfx/canvas.Canvas. The core has no OS code, no windows, no task pool and no hidden allocation."}
	_docs_ir_arr_52[2] = docs_ir.Paragraph_Block{text = "Theme tokens come from the sibling subpackage onaz:ui/theme (caller-owned theme.Theme, theme.init, theme.init_dark, theme.valid). Floating panels come from onaz:ui/overlay. Widgets include layout containers (column, row, button_group, scroll_area, container, card, group_box, grid, tabs, split_pane, center, stack) and controls (label, button, icon_button, checkbox, toggle, toggle_switch, radio, slider, stepper, segmented, chip, select_button, progress, separator, spacer, text_field, search_field, number_input, text_area, combo_box, list, table, tree_view, collapsing_header, image, spinner, file_picker, menu_bar, canvas_view, settings_card, settings_row, nav_row)."}
	_docs_ir_arr_52[3] = docs_ir.Bullets_Block{items = _docs_ir_arr_48[:]}
	_docs_ir_arr_52[4] = docs_ir.Heading_Block{level = 2, text = "Precision Compact theme: onaz:ui/theme"}
	_docs_ir_arr_52[5] = docs_ir.Paragraph_Block{text = "One shared desktop style serves light and dark with identical geometry. The built-in defaults are flat near-square controls (theme.radius 2), 13px text, nominal 24px control height for single-line controls, default gap 6, 8px horizontal inset, and crisp continuous 1px borders with a slightly darker bottom tone. There is no bevel, raised, inner-line, 3D or shadow painting."}
	_docs_ir_arr_52[6] = docs_ir.Paragraph_Block{text = "The accent is deep emerald #087B47 with white ink in light and bright green #49D68B with dark ink in dark. theme.init fills light defaults and theme.init_dark fills the same metrics with dark colours; nil is a no-op. theme.valid checks every colour is a visible premultiplied canvas.Color and metrics are in bounds (font_size 8..128, pad/gap 0..128, radius 0..64, focus_ring_w 1..16, scrollbar_w 1..64). The zero Theme is invalid."}
	_docs_ir_arr_52[7] = docs_ir.Bullets_Block{items = _docs_ir_arr_49[:]}
	_docs_ir_arr_52[8] = docs_ir.Heading_Block{level = 2, text = "Full frame contract example"}
	_docs_ir_arr_52[9] = docs_ir.Code_Block{lang = "odin", title = "frame.odin", code = "package main\n\nimport \"onaz:gfx/canvas\"\nimport ui \"onaz:ui\"\nimport theme \"onaz:ui/theme\"\n\nmain :: proc() {\n  th: theme.Theme\n  theme.init(&th)\n  nodes: [256]ui.Node\n  strings_a: [8192]u8\n  strings_b: [8192]u8\n  damage: [16]canvas.Rect\n  pixels: [800 * 600]u32\n\n  ctx: ui.Context\n  cfg := ui.Config{\n    nodes = nodes[:],\n    strings_a = strings_a[:],\n    strings_b = strings_b[:],\n    damage = damage[:],\n    theme = &th,\n    text = my_text_iface,\n  }\n  if err := ui.context_init(&ctx, cfg); err != nil {\n    return\n  }\n  surface := canvas.canvas_make(pixels[:], 800, 600, 800)\n\n  // Per host event batch: dispatch first, then build+paint, then\n  // present (host), then acknowledge. See the frame lifecycle below.\n  _ = ui.frame_begin(&ctx, surface, 800, 600, 1000)\n  _ = ui.column(&ctx, \"root\", {gap = 8, pad = 8})\n  clicked, _ := ui.button(&ctx, \"go\", \"Go\")\n  if clicked {\n    // Provisional only: stage side effects in app state and apply\n    // them only when frame_end reports committed.\n    pending_go = true\n  }\n  _ = ui.end(&ctx)\n  committed, _ := ui.frame_end(&ctx)\n  if committed && pending_go {\n    apply_go()\n    pending_go = false\n  }\n  if ui.context_needs_ack(&ctx) {\n    present(surface) // host/platform submit of the back buffer\n    _ = ui.context_present_ack(&ctx, true)\n  }\n}\n"}
	_docs_ir_arr_52[10] = docs_ir.Heading_Block{level = 2, text = "Frame lifecycle and damage"}
	_docs_ir_arr_52[11] = docs_ir.Bullets_Block{items = _docs_ir_arr_50[:]}
}

@(private)
_docs_ir_init_3 :: proc "contextless"() {
	_docs_ir_arr_52[12] = docs_ir.Heading_Block{level = 2, text = "UI subpackages"}
	_docs_ir_arr_52[13] = docs_ir.Heading_Block{level = 3, text = "onaz:ui/overlay"}
	_docs_ir_arr_52[14] = docs_ir.Paragraph_Block{text = "Portable in-window overlay controls for hosts: action menus, context menus, single-choice selects, anchored info popovers and centred modal popups. Kind is Dropdown, Select, Context_Menu, Popover or Popup. A Config value carries anchor, items, menu_items, selected, title, body and confirm; the host paints the overlay over the committed base frame, anchors it with node_rect/menu_bar_item_rect, and merges its a11y snapshot and a11y_invoke calls with the base context."}
	_docs_ir_arr_52[15] = docs_ir.Heading_Block{level = 3, text = "onaz:ui/dialog"}
	_docs_ir_arr_52[16] = docs_ir.Paragraph_Block{text = "Arbitrary-content dialog frames: a centred panel with optional title bar and close button, optional modal backdrop wash, and optional primary/secondary footer around a caller-filled content rect. Defaults are 420x260 when width/height are <= 0, clamped to the canvas minus an 8px margin. dialog.open/close/is_open, dialog.input, dialog.layout, dialog.draw_frame; bind_context ties a modal dialog to a ui.Context subtree through ui.push_modal so Tab/Shift+Tab stay inside it."}
	_docs_ir_arr_52[17] = docs_ir.Heading_Block{level = 3, text = "onaz:ui/toast"}
	_docs_ir_arr_52[18] = docs_ir.Paragraph_Block{text = "Transient notification bubbles with Kind Info/Success/Warning/Error and Corner Bottom_Right/Bottom_Left/Top_Right/Top_Left. MAX_TOASTS is 6, DEFAULT_DURATION_MS is 3500, and message/action text is copied into fixed inline slot buffers (no allocation). The host owns the clock: toast.push, toast.tick, toast.next_deadline_ms for one-shot timers, toast.input and toast.draw."}
	_docs_ir_arr_52[19] = docs_ir.Heading_Block{level = 3, text = "onaz:ui/tooltip"}
	_docs_ir_arr_52[20] = docs_ir.Paragraph_Block{text = "Hover/focus tooltips with Side Auto/Top/Bottom/Left/Right. tooltip.arm starts or maintains timing (default delay 250ms), tooltip.tick promotes once, tooltip.hide dismisses, and tooltip.next_deadline_ms lets the host arm a one-shot timer. draw places the panel on the requested side, flips at canvas edges and clamps to an 8px margin; text wraps through the caller's Text_Iface."}
	_docs_ir_arr_52[21] = docs_ir.Heading_Block{level = 3, text = "onaz:ui/color_picker"}
	_docs_ir_arr_52[22] = docs_ir.Paragraph_Block{text = "HSV color picker with a hue wheel enclosing a rotating saturation/value triangle, optional vertical alpha pill, footer chip, hex/RGBA readouts and optional preset swatches. It supports inline bounds or a floating popover over a preview button with color_picker.input/draw and input_popover/draw_popover. Painting composites in premultiplied space."}
	_docs_ir_arr_52[23] = docs_ir.Heading_Block{level = 2, text = "Staged side effects: do and don't"}
	_docs_ir_arr_52[24] = docs_ir.Do_Dont_Block{items = _docs_ir_arr_51[:]}
	_docs_ir_arr_52[25] = docs_ir.Package_Group_Block{group_id = "ui"}
	_docs_ir_arr_57[0] = docs_ir.Heading_Block{level = 2, text = "Sans-I/O protocol architecture"}
	_docs_ir_arr_57[1] = docs_ir.Paragraph_Block{text = "Every Onaz protocol package has a sans-I/O core and thin drivers: an async driver on onaz:net/loop and a blocking driver on core:net. core:nbio stays unused. Bytes enter the core through a feed proc, output goes into caller-owned buffers, and events borrow from the receive buffer until the next feed."}
	_docs_ir_arr_57[2] = docs_ir.Paragraph_Block{text = "One core serves both drivers, tests without a network, and matches the core/backend isolation rule: core files import no core:net, core:os or foreign bindings. The extra call layer is not a measurable cost. In bench_http, parser-only response/browser is 129.8 ns while the full loopback read is 2,510.5 ns, so the parser is 5.2% of the read; one driver-to-core call is about 0.04% of a socket read."}
	_docs_ir_arr_57[3] = docs_ir.Bullets_Block{items = _docs_ir_arr_55[:]}
	_docs_ir_arr_57[4] = docs_ir.Heading_Block{level = 2, text = "onaz:net/loop"}
	_docs_ir_arr_57[5] = docs_ir.Paragraph_Block{text = "A single-owner TCP readiness loop; the caller supplies the thread, and each thread owns one initialized Loop at a time. Linux uses epoll, eventfd and timerfd; Windows uses AFD_POLL over an IOCP port; Darwin uses kqueue with EVFILT_USER and EVFILT_TIMER. loop_init reserves a flat table (defaults 4096 slots, 64 extension bytes); each socket carries a loop-local generational index and optional inline extension storage."}
	_docs_ir_arr_57[6] = docs_ir.Bullets_Block{items = _docs_ir_arr_56[:]}
	_docs_ir_arr_57[7] = docs_ir.Code_Block{lang = "odin", title = "loop.odin", code = "import \"core:net\"\nimport io \"onaz:net/loop\"\n\nserve :: proc() -> (err: io.Error) {\n  l: io.Loop\n  if e := io.loop_init(&l); e != nil {\n    return e\n  }\n  defer io.loop_destroy(&l)\n  ep := net.Endpoint{address = net.IP4_Loopback, port = 8080}\n  _ = io.echo_server(&l, ep) or_return\n  return io.loop_run(&l)\n}\n"}
	_docs_ir_arr_57[8] = docs_ir.Heading_Block{level = 2, text = "onaz:net/http"}
	_docs_ir_arr_57[9] = docs_ir.Paragraph_Block{text = "A reusable HTTP/1.1 client with a Go-like high-level tier (get, post, put, patch, delete, query, post_form, head, request and their _json variants) and low-level Conn/dial/send/read_head/read_body building blocks for streaming, ranges and custom connections. TLS 1.3 comes from core:crypto/tls, with a TLS 1.2 fallback on onaz:crypto/tls12 when the server refuses 1.3. Options cover redirects, decoding, body caps, ranges, proxy, a connection pool, trust roots, cancellation, cookies and Basic auth."}
	_docs_ir_arr_57[10] = docs_ir.Paragraph_Block{text = "The high-throughput server lives in onaz:net/http/server on onaz:net/loop, built on the zero-copy parser onaz:net/http/parse. Requests parse in place in the loop's shared receive buffer; only a split head copies into a bounded per-connection buffer. It supports keep-alive, pipelining, Content-Length and chunked bodies, Expect: 100-continue, chunked responses, async handlers, backpressure, timeouts, a router, Upgrade handoff and SO_REUSEPORT multi-core serving. High-level serve(endpoint, options) and low-level server_init/server_listen/ server_run cover both styles."}
	_docs_ir_arr_57[11] = docs_ir.Code_Block{lang = "odin", title = "http.odin", code = "import \"onaz:net/http\"\n\nbody, err := http.get(\"https://example.com/\")\nif err != nil {\n  return err\n}\ndefer delete(body, context.allocator)\n// use body\n"}
	_docs_ir_arr_57[12] = docs_ir.Heading_Block{level = 2, text = "onaz:net/ws and onaz:net/ws/server"}
	_docs_ir_arr_57[13] = docs_ir.Paragraph_Block{text = "onaz:net/ws is a pure-Odin RFC 6455 WebSocket client for ws:// and wss:// URLs. It owns the opening handshake, frame codec, client masking, message reassembly, UTF-8 validation, automatic Pong handling and close handshake, and reuses onaz:net/http for transport. High-level connect, send_text, send_binary, send_ping, recv and close sit over low-level frame/header/mask/handshake/UTF-8 building blocks; the shared codec lives in onaz:net/ws/codec."}
	_docs_ir_arr_57[14] = docs_ir.Paragraph_Block{text = "onaz:net/ws/server provides the async WebSocket server and client on onaz:net/loop, built on the same codec with RFC 7692 permessage-deflate, in-place unmasking, zero-copy whole-frame delivery, auto pong, close/idle timeouts, backpressure, and flat pub/sub batched through the loop post hook. listen, connect, send_text/send_binary, subscribe/unsubscribe, publish and server_publish are provided."}
	_docs_ir_arr_57[15] = docs_ir.Heading_Block{level = 2, text = "onaz:net/ssh and onaz:net/sftp"}
	_docs_ir_arr_57[16] = docs_ir.Paragraph_Block{text = "onaz:net/ssh is a pure-Odin SSH implementation. Its transport, keys, userauth, channels, forwarding requests and ssh-agent codec are OS-agnostic and sans-I/O; a blocking driver on core:net and an async onaz:net/loop driver add sockets. transport_init/transport_start/ transport_feed/transport_write_packet drive the protocol, with KEX mlkem768x25519-sha256, curve25519-sha256 and ecdh-sha2-nistp256, OpenSSH key parsing, strict KEX, chacha20-poly1305 and AES-GCM/CTR suites, and password/pubkey/keyboard-interactive auth."}
	_docs_ir_arr_57[17] = docs_ir.Paragraph_Block{text = "onaz:net/sftp is a sans-I/O SFTP v3 client and server protocol engine. Its core turns SSH channel payload bytes into SFTP packets and back with no sockets, threads, clocks or files; it runs over a blocking channel driver, an async onaz:net/loop driver or a recorded stream. It supports pipelined requests, an optional portable core:os file-backed server adapter with sandbox root, extensions such as limits@openssh.com and pipelined upload/download helpers."}
	_docs_ir_arr_57[18] = docs_ir.Heading_Block{level = 2, text = "onaz:net/jsonrpc, onaz:net/dns and onaz:net/dial"}
	_docs_ir_arr_57[19] = docs_ir.Paragraph_Block{text = "onaz:net/jsonrpc is chain-independent JSON-RPC 2.0 request building, response parsing, transport and subscription handling. client_init takes an HTTP, WebSocket, mock or custom transport; call/call_batch return raw JSON results; subscribe/unsubscribe/notification_next handle bounded notification queues. chain/evm/rpc builds Ethereum-specific methods on it."}
	_docs_ir_arr_57[20] = docs_ir.Paragraph_Block{text = "onaz:net/dns is a DNS resolver core that does no I/O plus a small blocking resolver. The allocation-free state machine drives A/AAAA queries, search/ndots, failover and TCP fallback through query_next_send, query_on_reply and query_on_timeout; the wire codec implements RFC 1035/3596/6891 with compression loop/bounds checks. resolve(host) returns addresses ordered for Happy Eyeballs."}
	_docs_ir_arr_57[21] = docs_ir.Paragraph_Block{text = "onaz:net/dial provides a timed TCP connect with per-attempt and overall deadlines, Happy-Eyeballs racing of resolved endpoints (RFC 8305), cross-thread cancellation tokens, and compile-time per-OS connect primitives. dial_tcp_timed targets one endpoint; dial_host resolves and races; dial_endpoints races a caller-ordered list."}
	_docs_ir_arr_57[22] = docs_ir.Package_Group_Block{group_id = "net"}
	_docs_ir_arr_63[0] = docs_ir.Heading_Block{level = 2, text = "Unified layer: onaz:db"}
	_docs_ir_arr_63[1] = docs_ir.Paragraph_Block{text = "onaz:db puts one small, explicit API over four database drivers: onaz:db/postgres, onaz:db/mysql, onaz:db/sqlite and onaz:db/turso. Imports are one-way: db imports the drivers, no driver imports db, and no driver file needs to change. Applications that use one engine can still call its driver directly for engine-specific features such as PostgreSQL COPY, pipelining, LISTEN/NOTIFY and pool control."}
	_docs_ir_arr_63[2] = docs_ir.Bullets_Block{items = _docs_ir_arr_60[:]}
	_docs_ir_arr_63[3] = docs_ir.Heading_Block{level = 2, text = "Strict struct scanning and transactions"}
	_docs_ir_arr_63[4] = docs_ir.Paragraph_Block{text = "Struct scanning pre-resolves tags and field offsets once per result set into a Struct_Plan(T) with no reflection or string lookup per row. Fields use db:\"name\", db:\"-\" to skip, and Maybe(T) for optional columns. Strict validation rejects NULL into non-Maybe fields (Null_Into_Non_Null), narrowing overflow (Integer_Overflow), storage-class mismatch (Type_Mismatch), invalid UTF-8 when validate_utf8 is set, and unknown/missing columns when strict_columns is set."}
	_docs_ir_arr_63[5] = docs_ir.Paragraph_Block{text = "Transactions span the tagged layer: tx_begin, tx_commit, tx_rollback, tx_savepoint, tx_release, tx_rollback_to and with_transaction (commits on nil, rolls back on error). SQLite and Turso ignore isolation/read-only options because those engines expose plain BEGIN semantics. Parameters always travel through each driver's binary/wire binding path (Param :: union { i16, i32, i64, f32, f64, bool, string, []u8 }, nil for NULL) and identifiers/literals have dialect-aware sanitizers."}
	_docs_ir_arr_63[6] = docs_ir.Code_Block{lang = "odin", title = "items.odin", code = "import \"onaz:db\"\n\nItem_Row :: struct {\n  id:   i64           `db:\"id\"`,\n  name: string        `db:\"name\"`,\n  note: Maybe(string) `db:\"note\"`,\n}\n\nload_items :: proc(c: db.Conn, allocator := context.allocator) -> ([]Item_Row, db.Error) {\n  opts := db.Scan_Options{strict_columns = true, validate_utf8 = true}\n  rows, err := db.query_all_struct(\n    Item_Row,\n    c,\n    \"SELECT id, name, note FROM items WHERE id > ?\",\n    []db.Param{db.Param(i64(0))},\n    opts,\n    allocator,\n  )\n  if err != nil {\n    return nil, err\n  }\n  return rows, nil\n}\n\n// Free with db.free_owned_structs(Item_Row, rows, allocator) when done.\n"}
	_docs_ir_arr_63[7] = docs_ir.Paragraph_Block{text = "The cross-driver benchmarks in tools/bench_db show every hot-path SQLite and Turso workload within the <= 1.00% overhead budget, with placeholder translation paid once at prepare time. Other benchmark details are recorded in the benchmarks page."}
	_docs_ir_arr_63[8] = docs_ir.Heading_Block{level = 2, text = "Direct engine drivers"}
	_docs_ir_arr_63[9] = docs_ir.Heading_Block{level = 3, text = "onaz:db/sqlite"}
	_docs_ir_arr_63[10] = docs_ir.Paragraph_Block{text = "Pure-Odin SQLite foundation spanning phases 1 through 6. Phase 1 is the sans-I/O storage stack: VFS boundary, SQLite file-format codecs, fixed-capacity read pager and B-tree cursors. Phase 2 adds a zero-allocation tokenizer, flat AST and parser; phase 3 adds schema catalog, VDBE bytecode VM, SELECT compiler and prepared statement execution. Later phases add writable VFS, crash-safe rollback-journal pager (journal sync before database writes), writable B-trees with splits and overflow, DDL/DML, transactions, savepoints, O(log N) rowid seeks, secondary index DDL/maintenance/seeks, sanitizers, bound parameters and Struct_Plan scanning."}
}

@(private)
_docs_ir_init_4 :: proc "contextless"() {
	_docs_ir_arr_63[11] = docs_ir.Bullets_Block{items = _docs_ir_arr_61[:]}
	_docs_ir_arr_63[12] = docs_ir.Heading_Block{level = 3, text = "onaz:db/postgres"}
	_docs_ir_arr_63[13] = docs_ir.Paragraph_Block{text = "Pure-Odin PostgreSQL client for PostgreSQL 18 and newer. The protocol core is OS-agnostic and sans-I/O; thin blocking (core:net) and async (onaz:net/loop) drivers add sockets and TLS (onaz:crypto/tls TLS 1.3). It requests protocol 3.2 and accepts a 3.0 downgrade; version 3.1 is reserved and older servers (< 180000) are refused. Auth covers SCRAM-SHA-256, SCRAM-SHA-256-PLUS, MD5 and cleartext. Queries cover simple, extended, pipelining, COPY in/out, LISTEN/NOTIFY, notices, server errors and cancel requests."}
	_docs_ir_arr_63[14] = docs_ir.Bullets_Block{items = _docs_ir_arr_62[:]}
	_docs_ir_arr_63[15] = docs_ir.Heading_Block{level = 3, text = "onaz:db/mysql"}
	_docs_ir_arr_63[16] = docs_ir.Paragraph_Block{text = "Pure-Odin OS-agnostic MySQL and MariaDB wire-protocol client with a sans-I/O core and thin blocking (core:net) and async (onaz:net/loop) drivers. It implements mysql_native_password, caching_sha2_password fast/full auth, MariaDB client_ed25519, text and binary result sets, multiple result sets, optional LOAD DATA LOCAL (disabled by default), TLS through onaz:crypto/tls, and zlib or onaz:compress/zstd wire compression. Binary parameters use COM_STMT_PREPARE/EXECUTE/CLOSE; sanitizers, transactions/savepoints, Struct_Plan scanning and a fixed-array per-loop Pool are included."}
	_docs_ir_arr_63[17] = docs_ir.Heading_Block{level = 3, text = "onaz:db/turso"}
	_docs_ir_arr_63[18] = docs_ir.Paragraph_Block{text = "Pure-Odin port of the Turso SQLite-compatible database engine, completely separate from onaz:db/sqlite (it never imports it and shares no code). It provides a completion-driven sans-I/O I/O boundary, SQLite-compatible file and record codecs, a WAL reader/writer/checkpoint, a WAL-aware pager with fixed page cache, read-only table/index cursors, standalone tokenizer/AST/parser, execution VM, prepared statements, writable B-trees, transactions and nested savepoints, sanitizers, bound parameters and Struct_Plan scanning. Phase 3 is in progress; sqlite3-compatible files interoperate with SQLite 3.53.4."}
	_docs_ir_arr_63[19] = docs_ir.Package_Group_Block{group_id = "db"}
	_docs_ir_arr_69[0] = docs_ir.Heading_Block{level = 2, text = "onaz:encoding/yaml"}
	_docs_ir_arr_69[1] = docs_ir.Paragraph_Block{text = "Pure-Odin, dependency-free YAML 1.2 Core Schema parser, flat DOM tree, on-demand value access, YAML emitter (canonical or style-preserving), canonical event-stream formatter and JSON converter. It follows rapidyaml's design: one flat node array linked by indices, zero-copy scalar views, line-at-a-time scanning and filtering only when a scalar needs unescaping or folding. The hot plain-scalar path uses core:simd for bulk byte scanning."}
	_docs_ir_arr_69[2] = docs_ir.Paragraph_Block{text = "Parse returns a Tree that borrows the source; scalar views from key_text, val_text, tag_text and anchor_text point into the source or tree-owned filtered storage, so keep both alive while reading. Node_Id is a distinct u32 index with NO_NODE = 0; values resolve on demand via scalar_kind, as_bool, as_int, as_uint, as_float and is_null. Output helpers include events (exact yaml-test-suite test.event format), to_json and emit with Canonical or Preserve style."}
	_docs_ir_arr_69[3] = docs_ir.Bullets_Block{items = _docs_ir_arr_66[:]}
	_docs_ir_arr_69[4] = docs_ir.Code_Block{lang = "odin", title = "yaml_example.odin", code = "import yaml \"onaz:encoding/yaml\"\n\ntree, err := yaml.parse(src, yaml.OPTS_DEFAULT, allocator)\nif err.code != nil {\n  return\n}\ndefer yaml.tree_destroy(&tree)\n\nedited, eerr := yaml.edit_scalar(src, \"server.port\", \"443\", allocator)\nif eerr.code == nil {\n  // edited is owned by allocator; only the target scalar bytes changed.\n  defer delete(edited, allocator)\n}\n"}
	_docs_ir_arr_69[5] = docs_ir.Heading_Block{level = 2, text = "onaz:encoding/toml"}
	_docs_ir_arr_69[6] = docs_ir.Paragraph_Block{text = "Pure-Odin TOML 1.1 parser, arena-backed DOM, canonical TOML/JSON emitters, procedural Builder and format-preserving scalar editor, with zero C FFI across Windows, Linux and macOS. High-level toml.unmarshal_string and toml.marshal_string decode and encode structs with toml:\"name\", toml:\",omitempty\" and toml:\"-\" tags, including Maybe(T), slices of tables, string-keyed and integer-keyed maps. Pass an arena to unmarshal so decoded strings, slices and maps free in one call."}
	_docs_ir_arr_69[7] = docs_ir.Bullets_Block{items = _docs_ir_arr_67[:]}
	_docs_ir_arr_69[8] = docs_ir.Heading_Block{level = 2, text = "onaz:encoding/protobuf"}
	_docs_ir_arr_69[9] = docs_ir.Paragraph_Block{text = "Pure-Odin Protocol Buffers proto3 wire-format codec with no .proto compiler. The low-level tier has an Encoder over [dynamic]u8 and a zero-copy Decoder cursor over borrowed bytes, with strict errors for truncated input, overlong varints, invalid field numbers or wire types, length overflow, nesting over 100 via sub_decoder, invalid UTF-8 and type mismatches. The high-level tier maps Odin structs with pb:\"n\" tags through protobuf.marshal and protobuf.unmarshal, including sint zigzag and packed repeated fields. It follows the protobuf encoding specification with Wire_Type Varint, I64, Len and I32; deprecated groups and wire types 6/7 are rejected."}
	_docs_ir_arr_69[10] = docs_ir.Heading_Block{level = 2, text = "onaz:encoding/rlp and onaz:encoding/base58"}
	_docs_ir_arr_69[11] = docs_ir.Paragraph_Block{text = "onaz:encoding/rlp is a pure-Odin Ethereum Recursive Length Prefix encoder and strict canonical decoder following the Yellow Paper Appendix B and alloy-rlp edge cases. Integer zero encodes as 0x80, never 0x00. Decoding is zero-copy and never allocates; MAX_DEPTH is 64; errors cover trailing bytes, non-canonical forms, overflow and depth. Its Encoder owns one [dynamic]u8 and supports nested list marks closed last-in-first-out."}
	_docs_ir_arr_69[12] = docs_ir.Paragraph_Block{text = "onaz:encoding/base58 is a pure-Odin Bitcoin-alphabet Base58 and Base58Check codec (the encoding behind Bitcoin addresses and BIP-32 extended keys). Leading zero bytes map to leading 1s exactly. It works on little-endian u32 limbs five Base58 digits at a time, with allocating encode/decode/check_encode/check_decode and caller-buffer *_into forms, length-bound helpers and Error values for invalid character, invalid checksum and short buffers."}
	_docs_ir_arr_69[13] = docs_ir.Heading_Block{level = 2, text = "onaz:encoding/bcs"}
	_docs_ir_arr_69[14] = docs_ir.Paragraph_Block{text = "Pure-Odin Binary Canonical Serialization for Sui and Aptos following diem/bcs. Fixed-width integers are little-endian; booleans and option tags are one byte; sequence lengths and enum variant indices are canonical ULEB128 u32 values; variable sequences and strings are length-prefixed. High-level marshal/unmarshal encode Odin structs, slices, fixed arrays, Maybe(T), unions, strings, enums and integers with strict trailing-byte, non-canonical ULEB128, invalid boolean/option/UTF-8, overflow and depth checks. Low-level Encoder/Decoder gives explicit put_*/get_* ops; container depth caps at 500."}
	_docs_ir_arr_69[15] = docs_ir.Heading_Block{level = 2, text = "onaz:compress/zstd"}
	_docs_ir_arr_69[16] = docs_ir.Paragraph_Block{text = "Pure-Odin Zstandard (RFC 8878) decoder and encoder with no foreign imports, no OS-specific files and no dependency outside Odin's core: packages. Decoding supports raw and formatted dictionaries, skippable frames and single or concatenated frames; encoding supports levels 1-4 (fast and dfast strategies). Dictionary training is out of scope."}
	_docs_ir_arr_69[17] = docs_ir.Bullets_Block{items = _docs_ir_arr_68[:]}
	_docs_ir_arr_69[18] = docs_ir.Heading_Block{level = 2, text = "WASM safety and #+build !js"}
	_docs_ir_arr_69[19] = docs_ir.Paragraph_Block{text = "Pure packages are type-checked for js_wasm32 by just check-wasm, which checks the named WASM-safe packages with -no-entry-point, strict vet flags and test files excluded through the compiler's -overlay (tests import core:testing, which pulls core:os). File helpers such as yaml.unmarshal_file and toml.unmarshal_file are native-only and excluded from js builds with #+build !js; all in-memory APIs remain available on native targets and WASM."}
	_docs_ir_arr_69[20] = docs_ir.Callout_Block{kind = .Info, title = "No hidden allocator or temp storage", body = "Allocating codecs accept an explicit allocator and return owned results to the caller; parsing trees and documents pair with their destroy procs. Library packages never use context.temp_allocator."}
	_docs_ir_arr_69[21] = docs_ir.Package_Group_Block{group_id = "encoding_compress"}
	_docs_ir_arr_75[0] = docs_ir.Heading_Block{level = 2, text = "onaz:crypto/vault"}
	_docs_ir_arr_75[1] = docs_ir.Paragraph_Block{text = "Encrypted key storage: Web3 Secret Storage v3 JSON and an Onaz binary vault using Argon2id and XChaCha20-Poly1305. Passwords and input secrets are borrowed. Callers must erase their own password, secret and returned plaintext buffers with mem.zero_explicit; returned allocated strings and byte slices belong to the caller. The package clears its temporary derived keys, scrypt working memory and cipher contexts."}
	_docs_ir_arr_75[2] = docs_ir.Bullets_Block{items = _docs_ir_arr_72[:]}
	_docs_ir_arr_75[3] = docs_ir.Paragraph_Block{text = "Native-only API save_file, load_file and MAX_BLOB_FILE_BYTES are built with #+build !js; all in-memory APIs build for js/wasm. save_file writes a private temporary file in the destination directory, flushes and syncs it, and renames it over the destination (on Linux and macOS it also syncs the directory; Windows uses Odin's MoveFileExW replacement). A directory-sync failure after rename returns Io_Error even though replacement may already have happened."}
	_docs_ir_arr_75[4] = docs_ir.Code_Block{lang = "odin", title = "vault.odin", code = "import \"core:mem\"\nimport \"onaz:crypto/vault\"\n\n// secret is [32]u8; password is borrowed.\nencoded, err := vault.keystore_encrypt(secret, password)\nif err != nil {\n  return err\n}\ndefer delete(encoded)\nmem.zero_explicit(&secret, size_of(secret))\n"}
	_docs_ir_arr_75[5] = docs_ir.Heading_Block{level = 2, text = "onaz:crypto/tls"}
	_docs_ir_arr_75[6] = docs_ir.Paragraph_Block{text = "A pure-Odin, OS-agnostic, sans-I/O TLS 1.3 client core built on core:crypto. Its package name is onaz_tls specifically so callers can also import stdlib core:crypto/tls in the same binary without colliding. It owns no sockets, threads or OS handles: callers feed received bytes and flush the bytes it writes, which fits both blocking drivers and onaz:net/loop async drivers."}
	_docs_ir_arr_75[7] = docs_ir.Bullets_Block{items = _docs_ir_arr_73[:]}
	_docs_ir_arr_75[8] = docs_ir.Heading_Block{level = 2, text = "onaz:crypto/tls12"}
	_docs_ir_arr_75[9] = docs_ir.Paragraph_Block{text = "A TLS 1.2 client in pure Odin on core:crypto for servers that do not speak TLS 1.3. It mirrors the core:crypto/tls socket shape: client_handshake runs over an already-connected blocking TCP socket, then send, recv and close handle application data and wipe key material. Certificate verification (chain, hostname, validity dates) is always on; store == nil uses operating system roots."}
	_docs_ir_arr_75[10] = docs_ir.Bullets_Block{items = _docs_ir_arr_74[:]}
	_docs_ir_arr_75[11] = docs_ir.Heading_Block{level = 2, text = "onaz:crypto/secp256k1"}
	_docs_ir_arr_75[12] = docs_ir.Paragraph_Block{text = "Odin binding over Bitcoin Core's libsecp256k1 v0.8.0: secret/public key handling, BIP-32 tweak addition, RFC 6979 deterministic ECDSA signing with strict low-S verification, recoverable signatures for Ethereum-style public key recovery, and ECDH. Recovery and ECDH modules are compiled in; Schnorr, MuSig and other upstream modules are not. Native Linux, Windows, macOS and js_wasm32 are supported."}
	_docs_ir_arr_75[13] = docs_ir.Paragraph_Block{text = "The C archive (libonaz_secp256k1.a on POSIX, .lib on Windows) and wasm32 object are generated, not shipped. Build once per copy with just secp256k1-lib (or sh lib/crypto/secp256k1/build_lib.sh on POSIX, pwsh lib/crypto/secp256k1/build_lib.ps1 on Windows); build the wasm object with just secp256k1-wasm-lib or sh lib/crypto/secp256k1/build_lib.sh wasm. If the pinned vendor directory is absent, set ONAZ_SECP256K1_DIR."}
	_docs_ir_arr_75[14] = docs_ir.Heading_Block{level = 2, text = "Key derivation and hashes"}
	_docs_ir_arr_75[15] = docs_ir.Heading_Block{level = 3, text = "onaz:crypto/bip32, bip39 and slip10"}
	_docs_ir_arr_75[16] = docs_ir.Paragraph_Block{text = "bip32 derives BIP-32/BIP-44 hierarchical deterministic keys over secp256k1 and core:crypto/hmac SHA-512. Extended keys serialize to the 78-byte payload and Base58Check xprv/xpub through onaz:encoding/base58, and fingerprints use HASH160 through onaz:crypto/ripemd160. master_from_seed, derive_path(\"m/44'/60'/0'/0/0\"), evm_account_key, to_string and from_string are provided; intermediate secrets are wiped with mem.zero_explicit."}
}

@(private)
_docs_ir_init_5 :: proc "contextless"() {
	_docs_ir_arr_75[17] = docs_ir.Paragraph_Block{text = "bip39 generates and validates 12/15/18/21/24-word English mnemonics from caller entropy or random entropy via generate, normalises mnemonic and passphrase to Unicode NFKD (with an allocation-free ASCII fast path and onaz:text/unicode_norm.nfkd), checks SHA-256 checksum and wordlist, and derives the 64-byte seed with PBKDF2-HMAC-SHA512 over 2048 rounds. It is portable and WASM-safe. The caller must wipe Seed with mem.zero_explicit."}
	_docs_ir_arr_75[18] = docs_ir.Paragraph_Block{text = "slip10 derives SLIP-0010 Ed25519 keys (hardened-only) with the same API shape as bip32 for Solana, Sui and Hedera accounts. solana_account and sui_account return the caller-owned secret and public key; raw public keys are 32 bytes and public_key_slip10 prefixes 0x00 for the 33-byte form. Fingerprints are HASH160 through onaz:crypto/ripemd160."}
	_docs_ir_arr_75[19] = docs_ir.Heading_Block{level = 3, text = "onaz:crypto/ripemd160, blowfish and bcrypt_pbkdf"}
	_docs_ir_arr_75[20] = docs_ir.Paragraph_Block{text = "ripemd160 is a pure-Odin RIPEMD-160 with streaming Context (init, update, final) and HASH160 (SHA-256 then RIPEMD-160, hash160), shared by bip32 and slip10. blowfish is pure-Odin Blowfish and Eksblowfish (init, init_salted, expand_key, encrypt_block, decrypt_block, reset wipes state) with key sizes 1..72; it exists because core:crypto has no Blowfish. bcrypt_pbkdf implements OpenSSH bcrypt_pbkdf on top of blowfish and core:crypto/sha2, with zero-allocation derive_into and allocating derive (MAX_KEY_LEN 1024), wiping temporary SHA-512 digests and Eksblowfish state; onaz:net/ssh uses it for OpenSSH private keys."}
	_docs_ir_arr_75[21] = docs_ir.Callout_Block{kind = .Warn, title = "Secret hygiene is the caller's job too", body = "Wipe secrets and derived plaintext with mem.zero_explicit on every exit path, including error paths, and avoid unnecessary value copies of key material. Native file helpers are not available on js/wasm builds."}
	_docs_ir_arr_75[22] = docs_ir.Package_Group_Block{group_id = "crypto"}
	_docs_ir_arr_99[0] = docs_ir.Heading_Block{level = 2, text = "onaz:pack"}
	_docs_ir_arr_99[1] = docs_ir.Paragraph_Block{text = "Batteries-included, single-config cross-platform packager for Odin applications. Describe the app, files/folders, icons, Linux/Windows options and online install scripts in one pack.Config value, then run run_linux(&cfg), run_windows(&cfg), run_bash(&cfg) or run_pwsh(&cfg). The packager reads binaries, walks folders, computes deterministic build IDs, builds archives/installers and updates JSON release manifests automatically."}
	_docs_ir_arr_99[2] = docs_ir.Heading_Block{level = 2, text = "Three usage tiers"}
	_docs_ir_arr_99[3] = docs_ir.Bullets_Block{items = _docs_ir_arr_78[:]}
	_docs_ir_arr_99[4] = docs_ir.Heading_Block{level = 2, text = "Quick example"}
	_docs_ir_arr_99[5] = docs_ir.Code_Block{lang = "odin", title = "pack_example.odin", code = "package main\n\nimport \"onaz:pack\"\n\nmain :: proc() {\n  // Tier 1: load a compose-style pack.yml file.\n  lc, lerr := pack.load_yaml_file(\"pack.yml\")\n  if lerr != nil {\n    return\n  }\n  defer pack.loaded_config_destroy(&lc)\n\n  lrep, lerr2 := pack.run_linux(&lc.config)\n  if lerr2 != nil {\n    return\n  }\n  defer pack.run_report_destroy(&lrep)\n\n  wrep, werr := pack.run_windows(&lc.config)\n  if werr != nil {\n    return\n  }\n  defer pack.run_report_destroy(&wrep)\n}\n"}
	_docs_ir_arr_99[6] = docs_ir.Paragraph_Block{text = "Tier 2 constructs pack.Config directly in Odin and calls the same runners. Tier 3 calls individual builders for one output format or subpackage."}
	_docs_ir_arr_99[7] = docs_ir.Heading_Block{level = 2, text = "Subpackages"}
	_docs_ir_arr_99[8] = docs_ir.Table_Block{headers = _docs_ir_arr_79[:], rows = _docs_ir_arr_86[:]}
	_docs_ir_arr_99[9] = docs_ir.Heading_Block{level = 2, text = "Platform output matrix"}
	_docs_ir_arr_99[10] = docs_ir.Table_Block{headers = _docs_ir_arr_87[:], rows = _docs_ir_arr_98[:]}
	_docs_ir_arr_99[11] = docs_ir.Paragraph_Block{text = "Every package builder also updates <out_dir>/<manifest_file> (linux-manifest.json by default) atomically with file name, SHA-256, size, version, architecture and detected ELF glibc floor. Setup window usage is either preset run_window with Wizard_Config/State/Setup_Callbacks or a custom host calling wizard_build inside the UI frame loop and wizard_commit after frame_end commits."}
	_docs_ir_arr_100[0] = docs_ir.Page{key = "ui", slug = "ui", folder = "guides", title = "UI", brief = "The headless onaz:ui core, Precision Compact theme tokens, overlays and the frame contract.", aliases = _docs_ir_arr_46[:], see = _docs_ir_arr_47[:], blocks = _docs_ir_arr_52[:]}
	_docs_ir_arr_100[1] = docs_ir.Page{key = "net", slug = "net", folder = "guides", title = "Networking", brief = "Sans-I/O protocol cores and thin drivers: loop, HTTP, WebSocket, SSH, SFTP and supporting packages.", aliases = _docs_ir_arr_53[:], see = _docs_ir_arr_54[:], blocks = _docs_ir_arr_57[:]}
	_docs_ir_arr_100[2] = docs_ir.Page{key = "db", slug = "db", folder = "guides", title = "Databases", brief = "The shared onaz:db tagged-union SQL layer and the SQLite, PostgreSQL, MySQL and Turso drivers.", aliases = _docs_ir_arr_58[:], see = _docs_ir_arr_59[:], blocks = _docs_ir_arr_63[:]}
	_docs_ir_arr_100[3] = docs_ir.Page{key = "encoding", slug = "encoding", folder = "guides", title = "Encoding and Compression", brief = "YAML 1.2, TOML 1.1, protobuf, RLP, Base58, BCS and pure-Odin Zstandard, plus WASM safety.", aliases = _docs_ir_arr_64[:], see = _docs_ir_arr_65[:], blocks = _docs_ir_arr_69[:]}
	_docs_ir_arr_100[4] = docs_ir.Page{key = "crypto", slug = "crypto", folder = "guides", title = "Cryptography", brief = "Vault storage, sans-I/O TLS, secp256k1 bindings and pure-Odin key derivation and hashes.", aliases = _docs_ir_arr_70[:], see = _docs_ir_arr_71[:], blocks = _docs_ir_arr_75[:]}
	_docs_ir_arr_100[5] = docs_ir.Page{key = "pack", slug = "pack", folder = "guides", title = "Packaging", brief = "One-config cross-platform packaging with pack.yml, pack.Config and low-level Linux and Windows builders.", aliases = _docs_ir_arr_76[:], see = _docs_ir_arr_77[:], blocks = _docs_ir_arr_99[:]}
	_docs_ir_arr_165[0] = docs_ir.Heading_Block{level = 2, text = "How to run"}
	_docs_ir_arr_165[1] = docs_ir.Paragraph_Block{text = "Build each tool with -o:speed, then run the binary. All library packages live under lib/, so the collection root is -collection:onaz=lib (older notes that say -collection:onaz=. refer to the pre-lib layout)."}
	_docs_ir_arr_165[2] = docs_ir.Code_Block{lang = "sh", title = "Build and run a benchmark tool", code = "odin build tools/<tool> -collection:onaz=lib -o:speed -out:/tmp/<tool>\n/tmp/<tool>\n"}
	_docs_ir_arr_165[3] = docs_ir.Table_Block{headers = _docs_ir_arr_103[:], rows = _docs_ir_arr_110[:]}
	_docs_ir_arr_165[4] = docs_ir.Heading_Block{level = 2, text = "Measured results"}
	_docs_ir_arr_165[5] = docs_ir.Heading_Block{level = 3, text = "Protocol split: bench_http"}
	_docs_ir_arr_165[6] = docs_ir.Paragraph_Block{text = "bench_http measures the same HTTP response head two ways: the parser alone (sans-I/O, bytes already in memory) and the full read through a loopback socket."}
	_docs_ir_arr_165[7] = docs_ir.Table_Block{headers = _docs_ir_arr_111[:], rows = _docs_ir_arr_119[:]}
	_docs_ir_arr_165[8] = docs_ir.Heading_Block{level = 3, text = "Loop memory and throughput: bench_loop"}
	_docs_ir_arr_165[9] = docs_ir.Table_Block{headers = _docs_ir_arr_120[:], rows = _docs_ir_arr_127[:]}
	_docs_ir_arr_165[10] = docs_ir.Heading_Block{level = 3, text = "HTTP server scaling: bench_http_server"}
	_docs_ir_arr_165[11] = docs_ir.Paragraph_Block{text = "The 2026-12-17 scaling run measures keep-alive TCP loopback traffic with SO_REUSEPORT loops. Four loops deliver 5.78M requests/s at pipeline 16, a 2.45x speedup over one loop."}
	_docs_ir_arr_165[12] = docs_ir.Table_Block{headers = _docs_ir_arr_128[:], rows = _docs_ir_arr_137[:]}
	_docs_ir_arr_165[13] = docs_ir.Paragraph_Block{text = "The earlier 2026-12-16 run also reported idle keep-alive RSS of 3514368 -> 3715072 B for 1000 connections, 200.70 B/conn for server and client endpoints in one process, and 2,552,428 requests/s for 100 connections at pipeline 16 on one loop."}
	_docs_ir_arr_165[14] = docs_ir.Heading_Block{level = 3, text = "WebSocket codec: bench_ws"}
	_docs_ir_arr_165[15] = docs_ir.Table_Block{headers = _docs_ir_arr_138[:], rows = _docs_ir_arr_146[:]}
	_docs_ir_arr_165[16] = docs_ir.Heading_Block{level = 3, text = "WebSocket server: bench_ws_server"}
	_docs_ir_arr_165[17] = docs_ir.Table_Block{headers = _docs_ir_arr_147[:], rows = _docs_ir_arr_153[:]}
	_docs_ir_arr_165[18] = docs_ir.Heading_Block{level = 3, text = "Encoders: bench_encoding"}
	_docs_ir_arr_165[19] = docs_ir.Table_Block{headers = _docs_ir_arr_154[:], rows = _docs_ir_arr_163[:]}
	_docs_ir_arr_165[20] = docs_ir.Heading_Block{level = 2, text = "Machine caveats"}
	_docs_ir_arr_165[21] = docs_ir.Bullets_Block{items = _docs_ir_arr_164[:]}
	_docs_ir_arr_165[22] = docs_ir.Callout_Block{kind = .Info, title = "Read numbers as dated measurements", body = "These are single-machine runs, not guarantees. Rerun the tools on your own hardware with -o:speed before making optimization decisions."}
	_docs_ir_arr_177[0] = docs_ir.Paragraph_Block{text = "Widget returns are provisional. Stage effects in application state and apply them only after ui.frame_end returns committed; otherwise a rolled-back frame leaves application state ahead of the retained tree."}
}

@(private)
_docs_ir_init_6 :: proc "contextless"() {
	_docs_ir_arr_177[1] = docs_ir.Code_Block{lang = "odin", title = "Wrong", code = "clicked, _ := ui.button(&ctx, \"save\", \"Save\")\nif clicked {\n  apply_save(&app)\n}\n_ = ui.frame_end(&ctx)\n"}
	_docs_ir_arr_178[0] = docs_ir.Paragraph_Block{text = "Library packages never use context.temp_allocator. Accept allocator := context.allocator, pair ownership with an immediate defer, and let applications reset temp storage per event batch or frame."}
	_docs_ir_arr_179[0] = docs_ir.Paragraph_Block{text = "Owned results are freed with the same allocator that produced them. Trees/documents use their destroy procs; vault and key material use mem.zero_explicit on every exit path. Wiping only on success is a bug."}
	_docs_ir_arr_180[0] = docs_ir.Paragraph_Block{text = "Zero idle cost means blocking on epoll/AFD_POLL/kqueue or the platform message loop. For the UI, context_next_frame_at returning (0, false) means arm no timer. Workers belong in onaz:task, not hidden threads inside a package."}
	_docs_ir_arr_181[0] = docs_ir.Paragraph_Block{text = "No foreign imports or OS APIs in core packages, no X11, no GTK, Qt, SDL, Electron or WebView, and no distro assumptions. OS code belongs in one backend per OS selected by #+build or file suffix."}
	_docs_ir_arr_182[0] = docs_ir.Paragraph_Block{text = "Do not use core:os/old or (data, bool) file reads, //+ comments, do statements or using statements/params. Target odin dev-2026-12+ with new core:os returning os.Error and #+build/#+private/#+vet."}
	_docs_ir_arr_183[0] = docs_ir.Paragraph_Block{text = "Ask before adding a dependency; prefer modern toolchain and latest dependency. Verify core: and vendor: signatures against /usr/local/Odin/core/ and /usr/local/Odin/vendor/ instead of guessing."}
	_docs_ir_arr_184[0] = docs_ir.Paragraph_Block{text = "Run just check and just test for your target (plus check-cross and check-wasm when relevant). Report the exact command and result; a partial or skipped check is not a pass."}
	_docs_ir_arr_185[0] = docs_ir.Accordion_Item{title = "Applying UI side effects inside the build", blocks = _docs_ir_arr_177[:]}
	_docs_ir_arr_185[1] = docs_ir.Accordion_Item{title = "Using context.temp_allocator in a library package", blocks = _docs_ir_arr_178[:]}
	_docs_ir_arr_185[2] = docs_ir.Accordion_Item{title = "Ignoring ownership and secret cleanup", blocks = _docs_ir_arr_179[:]}
	_docs_ir_arr_185[3] = docs_ir.Accordion_Item{title = "Polling or sleeping instead of blocking on OS events", blocks = _docs_ir_arr_180[:]}
	_docs_ir_arr_185[4] = docs_ir.Accordion_Item{title = "Putting OS code or another UI stack in a core package", blocks = _docs_ir_arr_181[:]}
	_docs_ir_arr_185[5] = docs_ir.Accordion_Item{title = "Using retired Odin patterns", blocks = _docs_ir_arr_182[:]}
	_docs_ir_arr_185[6] = docs_ir.Accordion_Item{title = "Adding silent dependencies or guessing stdlib signatures", blocks = _docs_ir_arr_183[:]}
	_docs_ir_arr_185[7] = docs_ir.Accordion_Item{title = "Claiming an unrun gate passed", blocks = _docs_ir_arr_184[:]}
	_docs_ir_arr_186[0] = docs_ir.Heading_Block{level = 2, text = "Working with Onaz and coding agents"}
	_docs_ir_arr_186[1] = docs_ir.Paragraph_Block{text = "Humans and agents reach Onaz through the repository itself: AGENTS.md, the package READMEs, the canonical YAML documentation catalog, llms.txt and the onaz CLI. The paradigm page is the shared contract. A model that does not know it falls back on habits from Dear ImGui or retained toolkits; the code looks plausible but breaks Onaz contracts, for example applying side effects as soon as button returns true instead of after a committed frame."}
	_docs_ir_arr_186[2] = docs_ir.Heading_Block{level = 2, text = "The onaz CLI"}
	_docs_ir_arr_186[3] = docs_ir.Paragraph_Block{text = "The onaz CLI reads the canonical catalog in docs/content through tools/docs_ir (loader, validator, terminal renderers and llms.txt emitters). Use it to inspect pages and packages without opening the source tree."}
	_docs_ir_arr_186[4] = docs_ir.Table_Block{headers = _docs_ir_arr_168[:], rows = _docs_ir_arr_175[:]}
	_docs_ir_arr_186[5] = docs_ir.Code_Block{lang = "sh", title = "Look up Onaz from the command line", code = "onaz docs\nonaz docs details paradigm\nonaz docs details ui\nonaz docs details architecture\nonaz docs pkg encoding/yaml\nonaz docs pkg onaz:net/ws\nonaz docs search websocket\n"}
	_docs_ir_arr_186[6] = docs_ir.Paragraph_Block{text = "Page keys are overview, paradigm, quickstart, ui, net, db, encoding, crypto, pack, benchmarks and agents; aliases such as index, architecture, rules, install, setup, widgets, theme, http, ws, loop, ssh, sql, sqlite, postgres, mysql, turso, yaml, toml, protobuf, zstd, vault, tls, secp256k1, packaging, installer, perf, performance, llm, ai and cli resolve through find_page."}
	_docs_ir_arr_186[7] = docs_ir.Callout_Block{kind = .Tip, title = "Catalog contract", body = "docs/content/index.yaml defines site metadata, three sections and the ordered package_groups list. docs/content/pages/<key>.yaml defines each page. The loader and validator enforce unique keys, slugs and aliases, valid see and card cross-links, table column counts, do_dont required fields and package group references. The catalog uses YAML 1.2 Core Schema (strict parser defaults): use spaces, no tabs, no duplicate keys and quote ambiguous scalars."}
	_docs_ir_arr_186[8] = docs_ir.Heading_Block{level = 2, text = "Mandatory Odin rules summary"}
	_docs_ir_arr_186[9] = docs_ir.Paragraph_Block{text = "From AGENTS.md; read .agents/docs/ODIN_RULES.md and .agents/docs/ODIN_PATTERNS.md for detail. Correctness, bounds integrity and cross-platform behaviour outrank performance."}
	_docs_ir_arr_186[10] = docs_ir.Bullets_Block{items = _docs_ir_arr_176[:]}
	_docs_ir_arr_186[11] = docs_ir.Heading_Block{level = 2, text = "Common pitfalls"}
	_docs_ir_arr_186[12] = docs_ir.Accordions_Block{items = _docs_ir_arr_185[:]}
	_docs_ir_arr_187[0] = docs_ir.Page{key = "benchmarks", slug = "benchmarks", folder = "reference", title = "Benchmarks", brief = "Measured results from the dated tools/bench_* runs, machine caveats and how to rerun.", aliases = _docs_ir_arr_101[:], see = _docs_ir_arr_102[:], blocks = _docs_ir_arr_165[:]}
	_docs_ir_arr_187[1] = docs_ir.Page{key = "agents", slug = "agents", folder = "reference", title = "AI and Agents", brief = "Use Onaz with AI agents: the onaz CLI, llms.txt, mandatory Odin rules and common pitfalls.", aliases = _docs_ir_arr_166[:], see = _docs_ir_arr_167[:], blocks = _docs_ir_arr_186[:]}
	_docs_ir_arr_188[0] = docs_ir.Section{id = "start", folder = "", title = "Start Here", pages = _docs_ir_arr_45[:]}
	_docs_ir_arr_188[1] = docs_ir.Section{id = "guides", folder = "guides", title = "Core Guides", pages = _docs_ir_arr_100[:]}
	_docs_ir_arr_188[2] = docs_ir.Section{id = "reference", folder = "reference", title = "Reference", pages = _docs_ir_arr_187[:]}
	_docs_ir_arr_192[0] = docs_ir.Api_Item{name = "context_init", sig = "context_init :: proc(ctx: ^Context, cfg: Config) -> Error", brief = "Binds caller storage, theme, text interface, and damage storage to a context."}
	_docs_ir_arr_192[1] = docs_ir.Api_Item{name = "frame_begin", sig = "frame_begin :: proc(ctx: ^Context, surface: canvas.Canvas, viewport_w: i32, viewport_h: i32, scale_permille: i32) -> Error", brief = "Starts a build and paint pass into the supplied canvas surface."}
	_docs_ir_arr_192[2] = docs_ir.Api_Item{name = "frame_end", sig = "frame_end :: proc(ctx: ^Context) -> (bool, Error)", brief = "Commits the staged frame and reports whether it committed."}
	_docs_ir_arr_192[3] = docs_ir.Api_Item{name = "column", sig = "column :: proc(ctx: ^Context, id: string, opts := Container_Opts{}) -> Error", brief = "Opens a vertical layout container."}
	_docs_ir_arr_192[4] = docs_ir.Api_Item{name = "button", sig = "button :: proc(ctx: ^Context, id: string, text: string, opts := Button_Opts{}) -> (bool, Error)", brief = "Draws a button and reports whether it was activated in this frame."}
	_docs_ir_arr_192[5] = docs_ir.Api_Item{name = "end", sig = "end :: proc(ctx: ^Context) -> Error", brief = "Closes the current container opened by column or row."}
	_docs_ir_arr_196[0] = docs_ir.Api_Item{name = "init", sig = "init :: proc(t: ^Theme)", brief = "Fills the theme with built-in light Precision Compact defaults."}
	_docs_ir_arr_196[1] = docs_ir.Api_Item{name = "init_dark", sig = "init_dark :: proc(t: ^Theme)", brief = "Fills the theme with the matching dark colour defaults."}
	_docs_ir_arr_196[2] = docs_ir.Api_Item{name = "valid", sig = "valid :: proc(t: ^Theme) -> bool", brief = "Validates colour and metric bounds, accepting unset optional tokens."}
	_docs_ir_arr_196[3] = docs_ir.Api_Item{name = "set_accent", sig = "set_accent :: proc(t: ^Theme, accent: canvas.Color)", brief = "Sets the accent and derives focus, hover, selection, and accent ink tokens."}
	_docs_ir_arr_200[0] = docs_ir.Api_Item{name = "open", sig = "open :: proc(s: ^State, cfg: Config)", brief = "Opens the overlay with the supplied kind, anchor, and item or info configuration."}
	_docs_ir_arr_200[1] = docs_ir.Api_Item{name = "close", sig = "close :: proc(s: ^State)", brief = "Dismisses the overlay silently."}
	_docs_ir_arr_200[2] = docs_ir.Api_Item{name = "input", sig = "input :: proc(s: ^State, ev: ui.Event) -> Result", brief = "Consumes overlay events and reports accepted, closed, and chosen values."}
	_docs_ir_arr_200[3] = docs_ir.Api_Item{name = "draw", sig = "draw :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool", brief = "Paints the open overlay and stores its hit geometry."}
}

@(private)
_docs_ir_init_7 :: proc "contextless"() {
	_docs_ir_arr_200[4] = docs_ir.Api_Item{name = "select_dropdown_open", sig = "select_dropdown_open :: proc(s: ^Select_Dropdown, anchor: canvas.Rect, items: []string, selected: int, menu_items: []Menu_Item = nil)", brief = "Opens a reusable select dropdown bound to an anchor rect."}
	_docs_ir_arr_204[0] = docs_ir.Api_Item{name = "arm", sig = "arm :: proc(s: ^State, anchor: canvas.Rect, text: string, now_ms: u64, delay_ms: u32 = 0)", brief = "Starts or maintains hover timing for an anchor and text."}
	_docs_ir_arr_204[1] = docs_ir.Api_Item{name = "tick", sig = "tick :: proc(s: ^State, now_ms: u64) -> (visible_changed: bool)", brief = "Promotes the tooltip to visible once the delay has elapsed."}
	_docs_ir_arr_204[2] = docs_ir.Api_Item{name = "hide", sig = "hide :: proc(s: ^State) -> (visible_changed: bool)", brief = "Dismisses the tooltip immediately and disarms it."}
	_docs_ir_arr_204[3] = docs_ir.Api_Item{name = "next_deadline_ms", sig = "next_deadline_ms :: proc(s: ^State) -> (deadline_ms: u64, armed: bool)", brief = "Reports the one-shot deadline for an armed but hidden tooltip."}
	_docs_ir_arr_204[4] = docs_ir.Api_Item{name = "draw", sig = "draw :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool", brief = "Paints the visible tooltip and stores its bounds."}
	_docs_ir_arr_208[0] = docs_ir.Api_Item{name = "push", sig = "push :: proc(s: ^State, kind: Kind, message: string, now_ms: u64, duration_ms: u32 = 0, action: string = \"\") -> u32", brief = "Pushes a toast and returns its unique nonzero id."}
	_docs_ir_arr_208[1] = docs_ir.Api_Item{name = "dismiss", sig = "dismiss :: proc(s: ^State, id: u32) -> bool", brief = "Removes the toast with the given id."}
	_docs_ir_arr_208[2] = docs_ir.Api_Item{name = "tick", sig = "tick :: proc(s: ^State, now_ms: u64) -> (changed: bool)", brief = "Expires toasts whose duration has elapsed."}
	_docs_ir_arr_208[3] = docs_ir.Api_Item{name = "input", sig = "input :: proc(s: ^State, ev: ui.Event) -> Result", brief = "Consumes pointer events hitting toast action or dismiss buttons."}
	_docs_ir_arr_208[4] = docs_ir.Api_Item{name = "draw", sig = "draw :: proc(s: ^State, c: canvas.Canvas, text: ui.Text_Iface, th: theme.Theme) -> bool", brief = "Paints the active toast stack and stores hit rectangles."}
	_docs_ir_arr_212[0] = docs_ir.Api_Item{name = "open", sig = "open :: proc(s: ^State, cfg: Config)", brief = "Opens the dialog and resets its state."}
	_docs_ir_arr_212[1] = docs_ir.Api_Item{name = "close", sig = "close :: proc(s: ^State)", brief = "Dismisses the dialog silently."}
	_docs_ir_arr_212[2] = docs_ir.Api_Item{name = "input", sig = "input :: proc(s: ^State, ev: ui.Event) -> Result", brief = "Consumes dialog input and reports close actions and pressed buttons."}
	_docs_ir_arr_212[3] = docs_ir.Api_Item{name = "layout", sig = "layout :: proc(s: ^State, canvas_w, canvas_h: i32, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> (content: canvas.Rect, ok: bool)", brief = "Computes the centred panel and content rect without painting."}
	_docs_ir_arr_212[4] = docs_ir.Api_Item{name = "draw_frame", sig = "draw_frame :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> (content: canvas.Rect, ok: bool)", brief = "Paints the dialog frame around and returns the content rect."}
	_docs_ir_arr_212[5] = docs_ir.Api_Item{name = "bind_context", sig = "bind_context :: proc(s: ^State, ctx: ^ui.Context, root: ui.Node_Handle)", brief = "Ties modal focus trapping to a UI context subtree."}
	_docs_ir_arr_216[0] = docs_ir.Api_Item{name = "init", sig = "init :: proc(s: ^State, initial: canvas.Color)", brief = "Initializes picker state from an initial premultiplied colour."}
	_docs_ir_arr_216[1] = docs_ir.Api_Item{name = "input", sig = "input :: proc(s: ^State, ev: ui.Event, cfg: Config) -> Result", brief = "Processes pointer and keyboard input, reporting changes and handling."}
	_docs_ir_arr_216[2] = docs_ir.Api_Item{name = "draw", sig = "draw :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool", brief = "Paints the picker inside its configured bounds."}
	_docs_ir_arr_216[3] = docs_ir.Api_Item{name = "color", sig = "color :: proc(s: ^State) -> canvas.Color", brief = "Returns the current premultiplied colour."}
	_docs_ir_arr_216[4] = docs_ir.Api_Item{name = "hsva_to_color", sig = "hsva_to_color :: proc(c: HSVA) -> canvas.Color", brief = "Converts HSVA values to premultiplied ARGB canvas colour."}
	_docs_ir_arr_216[5] = docs_ir.Api_Item{name = "format_hex", sig = "format_hex :: proc(c: canvas.Color, show_alpha: bool, buf: []u8) -> string", brief = "Writes a #RRGGBB or #RRGGBBAA readout into the caller buffer."}
	_docs_ir_arr_216[6] = docs_ir.Api_Item{name = "open_popover", sig = "open_popover :: proc(s: ^State)", brief = "Opens the picker as a floating popover."}
	_docs_ir_arr_217[0] = docs_ir.Package_Spec{import_path = "onaz:ui", name = "ui", path = "lib/ui", brief = "Portable immediate-style widget core over a retained tree with caller-owned storage and staged frames.", status = "stable", guide = "ui", example = "package main\n\nimport \"onaz:gfx/canvas\"\nimport ui \"onaz:ui\"\nimport theme \"onaz:ui/theme\"\n\nmain :: proc() {\n    th: theme.Theme\n    theme.init(&th)\n    nodes: [256]ui.Node\n    strings_a: [8192]u8\n    strings_b: [8192]u8\n    damage: [16]canvas.Rect\n    pixels: [800 * 600]u32\n\n    ctx: ui.Context\n    cfg := ui.Config{\n        nodes = nodes[:], strings_a = strings_a[:], strings_b = strings_b[:],\n        damage = damage[:], theme = &th, text = my_text_iface,\n    }\n    if err := ui.context_init(&ctx, cfg); err != nil { return }\n    surface := canvas.canvas_make(pixels[:], 800, 600, 800)\n    _ = ui.frame_begin(&ctx, surface, 800, 600, 1000)\n    _ = ui.column(&ctx, \"root\", {gap = 8, pad = 8})\n    clicked, _ := ui.button(&ctx, \"go\", \"Go\")\n    _ = ui.end(&ctx)\n    committed, _ := ui.frame_end(&ctx)\n    _ = clicked && committed\n}\n", wasm_safe = true, platforms = _docs_ir_arr_189[:], depends = _docs_ir_arr_190[:], highlights = _docs_ir_arr_191[:], api = _docs_ir_arr_192[:]}
	_docs_ir_arr_217[1] = docs_ir.Package_Spec{import_path = "onaz:ui/theme", name = "theme", path = "lib/ui/theme", brief = "Portable colour and metric tokens for the headless UI core with built-in light and dark defaults.", status = "stable", guide = "ui", example = "import theme \"onaz:ui/theme\"\n\nth: theme.Theme\ntheme.init(&th)\n// th.accent = ... // host overrides on top\n", wasm_safe = true, platforms = _docs_ir_arr_193[:], depends = _docs_ir_arr_194[:], highlights = _docs_ir_arr_195[:], api = _docs_ir_arr_196[:]}
	_docs_ir_arr_217[2] = docs_ir.Package_Spec{import_path = "onaz:ui/overlay", name = "overlay", path = "lib/ui/overlay", brief = "Portable in-window menus, selects, popovers, and modal popups for UI hosts.", status = "stable", guide = "ui", example = "import \"onaz:ui/overlay\"\n\nov: overlay.State\nov_cfg := overlay.Config{\n    kind = .Select, anchor = trigger_rect,\n    items = choices[:], selected = my_selected,\n}\noverlay.open(&ov, ov_cfg)\nres := overlay.input(&ov, ev)\nif res.accepted { my_selected = res.index }\n_ = overlay.draw(&ov, canvas, ov_cfg, text, th)\n", wasm_safe = false, platforms = _docs_ir_arr_197[:], depends = _docs_ir_arr_198[:], highlights = _docs_ir_arr_199[:], api = _docs_ir_arr_200[:]}
	_docs_ir_arr_217[3] = docs_ir.Package_Spec{import_path = "onaz:ui/tooltip", name = "tooltip", path = "lib/ui/tooltip", brief = "Portable hover and focus tooltips with timer-driven visibility and edge-aware placement.", status = "stable", guide = "ui", example = "import \"onaz:ui/tooltip\"\n\ntooltip.arm(&tip, trigger_rect, \"Download again\", now_ms)\nif tooltip.tick(&tip, now_ms) {\n    // just became visible: invalidate the window\n}\ntooltip.draw(&tip, canvas, tooltip.Config{\n    text = \"Download again\", anchor = trigger_rect, side = .Top,\n}, text_iface, th)\n", wasm_safe = false, platforms = _docs_ir_arr_201[:], depends = _docs_ir_arr_202[:], highlights = _docs_ir_arr_203[:], api = _docs_ir_arr_204[:]}
	_docs_ir_arr_217[4] = docs_ir.Package_Spec{import_path = "onaz:ui/toast", name = "toast", path = "lib/ui/toast", brief = "Portable transient notification bubbles with action and dismiss buttons.", status = "stable", guide = "ui", example = "import \"onaz:ui/toast\"\n\nid := toast.push(&toasts, .Success, \"Download complete\", now_ms, 0, \"Open\")\nif toast.tick(&toasts, now_ms) {\n    // expired: invalidate the window\n}\nres := toast.input(&toasts, ev)\nif res.handled { _ = id }\ntoast.draw(&toasts, canvas, text_iface, th)\n", wasm_safe = false, platforms = _docs_ir_arr_205[:], depends = _docs_ir_arr_206[:], highlights = _docs_ir_arr_207[:], api = _docs_ir_arr_208[:]}
	_docs_ir_arr_217[5] = docs_ir.Package_Spec{import_path = "onaz:ui/dialog", name = "dialog", path = "lib/ui/dialog", brief = "Portable centred dialog frames with title bar, optional modal backdrop, and footer buttons.", status = "stable", guide = "ui", example = "import \"onaz:ui/dialog\"\n\ndlg_cfg := dialog.Config{\n    title = \"Settings\", modal = true, dismiss_on_backdrop = true,\n    show_close = true, primary_label = \"OK\", secondary_label = \"Cancel\",\n}\ndialog.open(&dlg, dlg_cfg)\nres := dialog.input(&dlg, ev)\nif res.handled {\n    // consumed: skip base dispatch\n}\ncontent, ok := dialog.draw_frame(&dlg, canvas, dlg_cfg, text, th)\nif ok {\n    // draw inner widgets inside content\n}\n", wasm_safe = false, platforms = _docs_ir_arr_209[:], depends = _docs_ir_arr_210[:], highlights = _docs_ir_arr_211[:], api = _docs_ir_arr_212[:]}
	_docs_ir_arr_217[6] = docs_ir.Package_Spec{import_path = "onaz:ui/color_picker", name = "color_picker", path = "lib/ui/color_picker", brief = "Portable HSV color picker with hue wheel, SV triangle, alpha bar, readouts, and presets.", status = "stable", guide = "ui", example = "import \"onaz:ui/color_picker\"\n\npicker_cfg := color_picker.Config{\n    bounds = canvas.Rect{x = 8, y = 8, w = 260, h = 220},\n    show_alpha = true, show_swatches = true,\n}\ncolor_picker.init(&picker, initial)\nres := color_picker.input(&picker, ev, picker_cfg)\nif res.changed { chosen = color_picker.color(&picker) }\ncolor_picker.draw(&picker, canvas, picker_cfg, text, th)\n", wasm_safe = false, platforms = _docs_ir_arr_213[:], depends = _docs_ir_arr_214[:], highlights = _docs_ir_arr_215[:], api = _docs_ir_arr_216[:]}
	_docs_ir_arr_221[0] = docs_ir.Api_Item{name = "run", sig = "run :: proc(r: ^Runner) -> bool", brief = "Runs the complete managed multi-window loop until exit."}
	_docs_ir_arr_221[1] = docs_ir.Api_Item{name = "step", sig = "step :: proc(r: ^Runner, timeout_override: i32 = -2) -> bool", brief = "Advances one loop iteration with waiting, event translation, and presentation."}
	_docs_ir_arr_221[2] = docs_ir.Api_Item{name = "now_ms", sig = "now_ms :: proc() -> u64", brief = "Returns the single monotonic millisecond timestamp."}
	_docs_ir_arr_221[3] = docs_ir.Api_Item{name = "translate_event", sig = "translate_event :: proc(ev: plat.Event, stamp_ms: u64) -> (ui_ev: ui.Event, ok: bool)", brief = "Translates one platform event into a stamped UI event."}
	_docs_ir_arr_221[4] = docs_ir.Api_Item{name = "next_wait_ms", sig = "next_wait_ms :: proc(ctxs: []^ui.Context, extra_deadline_ms: u64 = 0, has_extra := false) -> i32", brief = "Computes the next wake delay, or -1 to block indefinitely."}
	_docs_ir_arr_221[5] = docs_ir.Api_Item{name = "frame_acquire", sig = "frame_acquire :: proc(ft: ^Frame_Target, p: ^plat.Platform, handle: plat.Window_Handle, phys_w, phys_h, scale_permille: i32) -> (lease: Frame_Lease, ok: bool)", brief = "Acquires a draw-in-place or fallback frame target lease."}
	_docs_ir_arr_224[0] = docs_ir.Api_Item{name = "canvas_make", sig = "canvas_make :: proc(pixels: []u32, width, height, stride: i32) -> Canvas", brief = "Wraps a caller pixel buffer in a canvas with a full-canvas clip."}
	_docs_ir_arr_224[1] = docs_ir.Api_Item{name = "fill_rect", sig = "fill_rect :: proc(c: ^Canvas, r: Rect, color: Color)", brief = "Fills a rectangle clipped to the canvas and clip bounds."}
	_docs_ir_arr_224[2] = docs_ir.Api_Item{name = "fill_rounded_rect", sig = "fill_rounded_rect :: proc(c: ^Canvas, r: Rect, radius: i32, color: Color)", brief = "Fills a uniform-radius rounded rectangle."}
	_docs_ir_arr_224[3] = docs_ir.Api_Item{name = "stroke_line", sig = "stroke_line :: proc(c: ^Canvas, x0, y0, x1, y1, width: f32, color: Color)", brief = "Draws an antialiased line segment."}
	_docs_ir_arr_224[4] = docs_ir.Api_Item{name = "blit_scaled", sig = "blit_scaled :: proc(c: ^Canvas, dst: Rect, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode = .Bilinear)", brief = "Copies a source rect into a destination rect with bilinear or nearest sampling."}
	_docs_ir_arr_224[5] = docs_ir.Api_Item{name = "damage_init", sig = "damage_init :: proc(d: ^Damage, storage: []Rect, width, height: i32) -> Damage_Error", brief = "Initializes bounded damage storage for a canvas size."}
	_docs_ir_arr_224[6] = docs_ir.Api_Item{name = "damage_add", sig = "damage_add :: proc(d: ^Damage, r: Rect) -> Damage_Error", brief = "Records a changed rectangle in the damage tracker."}
	_docs_ir_arr_224[7] = docs_ir.Api_Item{name = "damage_rects", sig = "damage_rects :: proc(d: ^Damage) -> []Rect", brief = "Returns the accumulated damage rectangles."}
	_docs_ir_arr_228[0] = docs_ir.Api_Item{name = "decode", sig = "decode :: proc(data: []u8, allocator: mem.Allocator = context.allocator, options: Decode_Options = {}) -> (Canvas_Image, Decode_Error)", brief = "Sniffs and decodes PNG or JPEG bytes into a premultiplied canvas image."}
	_docs_ir_arr_228[1] = docs_ir.Api_Item{name = "decode_thumbnail", sig = "decode_thumbnail :: proc(data: []u8, dst_w, dst_h: i32, mode: Thumbnail_Mode = .Fit, allocator: mem.Allocator = context.allocator, options: Decode_Options = {}) -> (Canvas_Image, Decode_Error)", brief = "Decodes an image and immediately scales it to the requested thumbnail size."}
	_docs_ir_arr_228[2] = docs_ir.Api_Item{name = "thumbnail", sig = "thumbnail :: proc(src: Canvas_Image, dst_w, dst_h: i32, mode: Thumbnail_Mode = .Fit, allocator: mem.Allocator = context.allocator) -> (Canvas_Image, Decode_Error)", brief = "Creates an area-average Fit or Cover thumbnail from a decoded image."}
}

@(private)
_docs_ir_init_8 :: proc "contextless"() {
	_docs_ir_arr_228[3] = docs_ir.Api_Item{name = "image_free", sig = "image_free :: proc(img: ^Canvas_Image, allocator: mem.Allocator = context.allocator)", brief = "Frees a decoded canvas image pixel buffer."}
	_docs_ir_arr_232[0] = docs_ir.Api_Item{name = "load", sig = "load :: proc(e: ^Engine, allocator := context.allocator) -> Error", brief = "Loads the platform shaping and font backend into a zero-value engine."}
	_docs_ir_arr_232[1] = docs_ir.Api_Item{name = "measure", sig = "measure :: proc(e: ^Engine, text: string) -> (width: i32, err: Error)", brief = "Measures the pixel width of a single-line text run."}
	_docs_ir_arr_232[2] = docs_ir.Api_Item{name = "draw", sig = "draw :: proc(e: ^Engine, c: ^canvas.Canvas, x, baseline: i32, text: string, color: canvas.Color, max_width: i32) -> (width: i32, err: Error)", brief = "Shapes and rasterizes one line of text onto a canvas."}
	_docs_ir_arr_232[3] = docs_ir.Api_Item{name = "layout_paragraph", sig = "layout_paragraph :: proc(e: ^Engine, text: string, opts: Paragraph_Opts, allocator := context.allocator) -> (out: Paragraph_Layout, err: Error)", brief = "Shapes and lays out a paragraph with wrapping, alignment, and line limits."}
	_docs_ir_arr_232[4] = docs_ir.Api_Item{name = "layout_paragraph_styled", sig = "layout_paragraph_styled :: proc(e: ^Engine, text: string, spans: []Styled_Span, opts: Paragraph_Opts, allocator := context.allocator) -> (out: Paragraph_Layout, err: Error)", brief = "Lays out a paragraph with per-span styles."}
	_docs_ir_arr_232[5] = docs_ir.Api_Item{name = "caret_position", sig = "caret_position :: proc(layout: Paragraph_Layout, clusters: []Cluster, advances: []i32, offset: int, affinity: Caret_Affinity) -> (Caret_Position, Text_Error)", brief = "Computes the caret geometry for a byte offset."}
	_docs_ir_arr_232[6] = docs_ir.Api_Item{name = "offset_for_point", sig = "offset_for_point :: proc(layout: Paragraph_Layout, clusters: []Cluster, advances: []i32, x, y: i32) -> (int, Text_Error)", brief = "Maps a point to a text byte offset."}
	_docs_ir_arr_232[7] = docs_ir.Api_Item{name = "register_font_file", sig = "register_font_file :: proc(e: ^Engine, family, path: string, weight: i16 = 0, italic: bool = false, face_index: i32 = 0) -> (Font_Id, Error)", brief = "Registers a caller font file under a family name."}
	_docs_ir_arr_236[0] = docs_ir.Api_Item{name = "platform_init", sig = "platform_init :: proc(allocator := context.allocator) -> (^Platform, Error)", brief = "Initializes an independent platform instance."}
	_docs_ir_arr_236[1] = docs_ir.Api_Item{name = "platform_destroy", sig = "platform_destroy :: proc(p: ^Platform)", brief = "Destroys a platform instance and all its windows."}
	_docs_ir_arr_236[2] = docs_ir.Api_Item{name = "window_open", sig = "window_open :: proc(p: ^Platform, title: string, logical_w, logical_h: i32, opts: Window_Options = {}, allocator := context.allocator) -> (Window_Handle, Error)", brief = "Opens a window and returns its generational handle."}
	_docs_ir_arr_236[3] = docs_ir.Api_Item{name = "window_present", sig = "window_present :: proc(p: ^Platform, h: Window_Handle, buf: Pixel_Buffer, damage: []Rect) -> Error", brief = "Copies a caller premultiplied buffer into a window buffer and presents damage."}
	_docs_ir_arr_236[4] = docs_ir.Api_Item{name = "wait_events", sig = "wait_events :: proc(p: ^Platform, timeout_ms: i32) -> ([]Event, Error)", brief = "Blocks for platform events, or polls with timeout 0."}
	_docs_ir_arr_236[5] = docs_ir.Api_Item{name = "wake", sig = "wake :: proc(p: ^Platform) -> Error", brief = "Wakes a waiting event loop from any thread."}
	_docs_ir_arr_236[6] = docs_ir.Api_Item{name = "init", sig = "init :: proc(m: ^Frame_Buffers, storage: []Buffer_Slot, buffers_per_pool: int) -> Frame_Error", brief = "Binds caller storage to the frame-buffer ownership manager."}
	_docs_ir_arr_236[7] = docs_ir.Api_Item{name = "acquire", sig = "acquire :: proc(m: ^Frame_Buffers) -> (Buffer_Handle, Frame_Error)", brief = "Acquires the single drawing slot with a fresh generation token."}
	_docs_ir_arr_240[0] = docs_ir.Api_Item{name = "a11y_bridge_attach", sig = "a11y_bridge_attach :: proc(b: ^A11y_Bridge, cfg: A11y_Bridge_Config) -> A11y_Error", brief = "Binds a bridge to the UI context without enabling snapshot work."}
	_docs_ir_arr_240[1] = docs_ir.Api_Item{name = "a11y_bridge_detach", sig = "a11y_bridge_detach :: proc(b: ^A11y_Bridge)", brief = "Frees lazy pools and clears the bridge binding."}
	_docs_ir_arr_240[2] = docs_ir.Api_Item{name = "a11y_bridge_flush", sig = "a11y_bridge_flush :: proc(b: ^A11y_Bridge) -> ui.A11y_Changes", brief = "Walks the UI snapshot and classifies changes to publish."}
	_docs_ir_arr_240[3] = docs_ir.Api_Item{name = "attach_windows", sig = "attach_windows :: proc(p: ^plat.Platform, h: plat.Window_Handle, br: ^A11y_Bridge) -> plat.Error", brief = "Installs the Windows UI Automation provider and window hook."}
	_docs_ir_arr_240[4] = docs_ir.Api_Item{name = "attach_darwin", sig = "attach_darwin :: proc(p: ^plat.Platform, h: plat.Window_Handle, br: ^A11y_Bridge) -> plat.Error", brief = "Installs macOS NSAccessibility support on the platform view."}
	_docs_ir_arr_240[5] = docs_ir.Api_Item{name = "a11y_bridge_attach_linux", sig = "a11y_bridge_attach_linux :: proc(b: ^A11y_Bridge) -> (fd: i32, err: A11y_Error)", brief = "Opens the session accessibility bus and watches enabled status."}
	_docs_ir_arr_244[0] = docs_ir.Api_Item{name = "dialogs_init", sig = "dialogs_init :: proc(d: ^Dialogs, p: ^plat.Platform, allocator := context.allocator) -> Error", brief = "Initializes dialog state and optionally binds a platform for wakeups."}
	_docs_ir_arr_244[1] = docs_ir.Api_Item{name = "dialogs_start", sig = "dialogs_start :: proc(d: ^Dialogs, req: Request, allocator := context.allocator) -> (Handle, Error)", brief = "Starts an asynchronous folder, open-file, or save dialog request."}
	_docs_ir_arr_244[2] = docs_ir.Api_Item{name = "dialogs_poll", sig = "dialogs_poll :: proc(d: ^Dialogs) -> int", brief = "Counts completed dialog handles ready to take."}
	_docs_ir_arr_244[3] = docs_ir.Api_Item{name = "dialogs_take", sig = "dialogs_take :: proc(d: ^Dialogs, h: Handle) -> (Result, bool)", brief = "Takes the owned result for a completed dialog handle."}
	_docs_ir_arr_244[4] = docs_ir.Api_Item{name = "dialogs_wait", sig = "dialogs_wait :: proc(d: ^Dialogs, h: Handle, timeout_ms: i32) -> (Result, bool)", brief = "Blocks or polls until a dialog handle completes."}
	_docs_ir_arr_244[5] = docs_ir.Api_Item{name = "dialogs_cancel", sig = "dialogs_cancel :: proc(d: ^Dialogs, h: Handle) -> bool", brief = "Asks the OS to close an in-flight dialog."}
	_docs_ir_arr_244[6] = docs_ir.Api_Item{name = "result_destroy", sig = "result_destroy :: proc(r: ^Result)", brief = "Frees paths and error text owned by a result."}
	_docs_ir_arr_247[0] = docs_ir.Api_Item{name = "connect", sig = "connect :: proc(c: ^Connection, allocator := context.allocator) -> (err: Error)", brief = "Connects to WAYLAND_DISPLAY using XDG_RUNTIME_DIR."}
	_docs_ir_arr_247[1] = docs_ir.Api_Item{name = "close", sig = "close :: proc(c: ^Connection)", brief = "Closes the Wayland connection."}
	_docs_ir_arr_247[2] = docs_ir.Api_Item{name = "read_events", sig = "read_events :: proc(c: ^Connection) -> (received: int, err: Error)", brief = "Reads messages from the socket into the event queue."}
	_docs_ir_arr_247[3] = docs_ir.Api_Item{name = "next_event", sig = "next_event :: proc(c: ^Connection) -> (ev: Event, ok: bool, err: Error)", brief = "Pops one decoded event from the connection queue."}
	_docs_ir_arr_247[4] = docs_ir.Api_Item{name = "get_registry", sig = "get_registry :: proc(c: ^Connection) -> (registry: u32, err: Error)", brief = "Requests the wl_registry global object."}
	_docs_ir_arr_247[5] = docs_ir.Api_Item{name = "bind", sig = "bind :: proc(c: ^Connection, registry: u32, name: u32, interface: string, version: u32) -> (id: u32, err: Error)", brief = "Binds a global object from the registry."}
	_docs_ir_arr_250[0] = docs_ir.Api_Item{name = "connect", sig = "connect :: proc(c: ^Connection, allocator := context.allocator) -> Error", brief = "Connects to the session bus and performs AUTH and Hello."}
	_docs_ir_arr_250[1] = docs_ir.Api_Item{name = "close", sig = "close :: proc(c: ^Connection)", brief = "Closes the bus connection."}
	_docs_ir_arr_250[2] = docs_ir.Api_Item{name = "send_signal", sig = "send_signal :: proc(c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32) -> Error", brief = "Sends a D-Bus signal message."}
	_docs_ir_arr_250[3] = docs_ir.Api_Item{name = "wait_reply", sig = "wait_reply :: proc(c: ^Connection, serial: u32, timeout_ms: i32) -> (Reply, Error)", brief = "Waits for and decodes the reply matching a serial."}
	_docs_ir_arr_250[4] = docs_ir.Api_Item{name = "add_match", sig = "add_match :: proc(c: ^Connection, rule: string, timeout_ms: i32) -> Error", brief = "Adds a bus match rule."}
	_docs_ir_arr_250[5] = docs_ir.Api_Item{name = "register_object", sig = "register_object :: proc(c: ^Connection, path, iface: string, handler: Object_Handler, user: rawptr, methods: []Method_Sig = nil) -> Error", brief = "Registers a server object and method handler on a bus path."}
	_docs_ir_arr_250[6] = docs_ir.Api_Item{name = "dispatch_pending", sig = "dispatch_pending :: proc(c: ^Connection) -> int", brief = "Routes queued calls and signals to registered handlers."}
	_docs_ir_arr_253[0] = docs_ir.Api_Item{name = "load", sig = "load :: proc(k: ^Keyboard) -> Error", brief = "Loads the xkbcommon library and initializes the keyboard state."}
	_docs_ir_arr_253[1] = docs_ir.Api_Item{name = "unload", sig = "unload :: proc(k: ^Keyboard)", brief = "Releases the xkbcommon library and keymap state."}
	_docs_ir_arr_253[2] = docs_ir.Api_Item{name = "set_keymap_fd", sig = "set_keymap_fd :: proc(k: ^Keyboard, fd: linux.Fd, size: u32) -> Error", brief = "Installs a keymap passed as a shared memory file descriptor."}
	_docs_ir_arr_253[3] = docs_ir.Api_Item{name = "set_keymap_names", sig = "set_keymap_names :: proc(k: ^Keyboard, layout: cstring) -> Error", brief = "Installs a default keymap from one or more layout names."}
	_docs_ir_arr_253[4] = docs_ir.Api_Item{name = "key", sig = "key :: proc(k: ^Keyboard, wl_keycode: u32, buf: []byte) -> (sym: u32, text: string)", brief = "Translates a Wayland keycode to a keysym and UTF-8 text."}
}

@(private)
_docs_ir_init_9 :: proc "contextless"() {
	_docs_ir_arr_253[5] = docs_ir.Api_Item{name = "update_mods", sig = "update_mods :: proc(k: ^Keyboard, depressed, latched, locked, group: u32)", brief = "Updates modifier masks and active layout group from Wayland events."}
	_docs_ir_arr_253[6] = docs_ir.Api_Item{name = "compose_feed", sig = "compose_feed :: proc(k: ^Keyboard, sym: u32, buf: []byte) -> (status: Compose_Status, out_sym: u32, text: string)", brief = "Feeds a keysym through the compose state machine."}
	_docs_ir_arr_254[0] = docs_ir.Package_Spec{import_path = "onaz:app", name = "app", path = "lib/app", brief = "Opt-in multi-window application runner with clock, event translation, and draw-in-place frame helpers.", status = "stable", guide = "ui", example = "import \"onaz:app\"\nimport plat \"onaz:platform\"\n\n// Standalone clock and event translation building blocks:\nstamp := app.now_ms()\nfor raw_ev in events {\n    if ui_ev, ok := app.translate_event(raw_ev, stamp); ok {\n        // dispatch ui_ev to the active UI context\n        _ = ui_ev\n    }\n}\n", wasm_safe = false, platforms = _docs_ir_arr_218[:], depends = _docs_ir_arr_219[:], highlights = _docs_ir_arr_220[:], api = _docs_ir_arr_221[:]}
	_docs_ir_arr_254[1] = docs_ir.Package_Spec{import_path = "onaz:gfx/canvas", name = "canvas", path = "lib/gfx/canvas", brief = "Premultiplied-ARGB software canvas with shapes, paths, strokes, gradients, blending, and damage tracking.", status = "stable", guide = "ui", example = "package main\n\nimport \"onaz:gfx/canvas\"\n\nmain :: proc() {\n    pixels: [64]u32\n    c := canvas.canvas_make(pixels[:], 8, 8, 8)\n    dirty: [4]canvas.Rect\n    d: canvas.Damage\n    assert(canvas.damage_init(&d, dirty[:], 8, 8) == nil)\n    assert(canvas.damage_add(&d, {2, 2, 4, 4}) == nil)\n    for r in canvas.damage_rects(&d) {\n        canvas.fill_rect(&c, r, canvas.rgba(20, 80, 200, 255))\n    }\n}\n", wasm_safe = true, platforms = _docs_ir_arr_222[:], highlights = _docs_ir_arr_223[:], api = _docs_ir_arr_224[:]}
	_docs_ir_arr_254[2] = docs_ir.Package_Spec{import_path = "onaz:gfx/image", name = "gfx_image", path = "lib/gfx/image", brief = "Decodes PNG and JPEG bytes into canvas pixels and builds area-average thumbnails.", status = "stable", guide = "ui", example = "import gfx_image \"onaz:gfx/image\"\n\nthumb, derr := gfx_image.decode_thumbnail(jpeg_bytes, 96, 64, .Cover)\nif derr == nil {\n    defer gfx_image.image_free(&thumb)\n}\n", wasm_safe = false, platforms = _docs_ir_arr_225[:], depends = _docs_ir_arr_226[:], highlights = _docs_ir_arr_227[:], api = _docs_ir_arr_228[:]}
	_docs_ir_arr_254[3] = docs_ir.Package_Spec{import_path = "onaz:gfx/text", name = "text", path = "lib/gfx/text", brief = "Text run grouping, bidi resolution, paragraph layout, shaping, hit testing, and rasterization.", status = "stable", guide = "ui", example = "import \"onaz:gfx/canvas\"\nimport \"onaz:gfx/text\"\n\ne: text.Engine\nif err := text.load(&e); err != nil { return }\ndefer text.unload(&e)\nwidth, merr := text.measure(&e, \"Hello\")\nif merr == nil {\n    _, _ = text.draw(&e, &surface, 10, 24, \"Hello\", canvas.rgba(0, 0, 0, 255), width)\n}\n", wasm_safe = false, platforms = _docs_ir_arr_229[:], depends = _docs_ir_arr_230[:], highlights = _docs_ir_arr_231[:], api = _docs_ir_arr_232[:]}
	_docs_ir_arr_254[4] = docs_ir.Package_Spec{import_path = "onaz:platform", name = "platform", path = "lib/platform", brief = "Portable window, event, clipboard, and frame-buffer ownership layer with native Linux, Windows, and macOS backends.", status = "stable", guide = "ui", example = "import plat \"onaz:platform\"\n\np, err := plat.platform_init()\nif err != nil { return }\ndefer plat.platform_destroy(p)\nh, werr := plat.window_open(p, \"Hello\", 800, 600)\nif werr != nil { return }\ndefer plat.window_close(p, h)\nevents, _ := plat.wait_events(p, -1)\n_ = events\n", wasm_safe = false, platforms = _docs_ir_arr_233[:], depends = _docs_ir_arr_234[:], highlights = _docs_ir_arr_235[:], api = _docs_ir_arr_236[:]}
	_docs_ir_arr_254[5] = docs_ir.Package_Spec{import_path = "onaz:platform/a11y", name = "a11y", path = "lib/platform/a11y", brief = "Bridges UI accessibility snapshots to Windows UI Automation, Linux AT-SPI2, and macOS NSAccessibility.", status = "stable", guide = "ui", example = "import a11y \"onaz:platform/a11y\"\n\nbr: a11y.A11y_Bridge\na11y.a11y_bridge_attach(&br, {ctx = &ui_ctx})\ndefer a11y.a11y_bridge_detach(&br)\n// Linux: a11y.a11y_bridge_attach_linux(&br); per frame: a11y.a11y_bridge_flush(&br)\n", wasm_safe = false, platforms = _docs_ir_arr_237[:], depends = _docs_ir_arr_238[:], highlights = _docs_ir_arr_239[:], api = _docs_ir_arr_240[:]}
	_docs_ir_arr_254[6] = docs_ir.Package_Spec{import_path = "onaz:platform/filedialog", name = "filedialog", path = "lib/platform/filedialog", brief = "Native folder, open-file, and save-as dialogs behind one async handle and result pair.", status = "stable", guide = "ui", example = "import fd \"onaz:platform/filedialog\"\n\nd: fd.Dialogs\nfd.dialogs_init(&d, p)\ndefer fd.dialogs_destroy(&d)\nh, err := fd.dialogs_start(&d, {\n    kind = .Open_Folder, title = \"Downloads folder\", start_folder = \"/home/u/Downloads\",\n})\nif err != nil { return }\nres, ok := fd.dialogs_wait(&d, h, -1)\ndefer fd.result_destroy(&res)\nif ok && res.status == .Picked {\n    // res.paths[0] is an owned filesystem path\n}\n", wasm_safe = false, platforms = _docs_ir_arr_241[:], depends = _docs_ir_arr_242[:], highlights = _docs_ir_arr_243[:], api = _docs_ir_arr_244[:]}
	_docs_ir_arr_254[7] = docs_ir.Package_Spec{import_path = "onaz:platform/linux/wayland", name = "wayland", path = "lib/platform/linux/wayland", brief = "Pure-Odin Wayland client wire protocol and Linux socket connection without libwayland.", status = "stable", guide = "ui", example = "import \"onaz:platform/linux/wayland\"\n\nconn: wayland.Connection\nif err := wayland.connect(&conn); err != nil {\n    return\n}\ndefer wayland.close(&conn)\nregistry := wayland.get_registry(&conn) or_return\n_ = registry\n", wasm_safe = false, platforms = _docs_ir_arr_245[:], highlights = _docs_ir_arr_246[:], api = _docs_ir_arr_247[:]}
	_docs_ir_arr_254[8] = docs_ir.Package_Spec{import_path = "onaz:platform/linux/dbus", name = "dbus", path = "lib/platform/linux/dbus", brief = "Pure-Odin D-Bus wire codec, session/system bus connection, and client/server layer without libdbus.", status = "stable", guide = "ui", example = "import \"onaz:platform/linux/dbus\"\n\nconn: dbus.Connection\nif err := dbus.connect(&conn); err != nil { return }\ndefer dbus.close(&conn)\n_ = dbus.dispatch_pending(&conn)\n", wasm_safe = false, platforms = _docs_ir_arr_248[:], highlights = _docs_ir_arr_249[:], api = _docs_ir_arr_250[:]}
	_docs_ir_arr_254[9] = docs_ir.Package_Spec{import_path = "onaz:platform/linux/xkb", name = "xkb", path = "lib/platform/linux/xkb", brief = "Lazy libxkbcommon wrapper for keymap, key translation, modifiers, layouts, and compose sequences.", status = "stable", guide = "ui", example = "import \"onaz:platform/linux/xkb\"\n\nkb: xkb.Keyboard\nif err := xkb.load(&kb); err != nil { return }\ndefer xkb.unload(&kb)\ntext_buf: [32]u8\nsym, text := xkb.key(&kb, keycode, text_buf[:])\n_ = sym; _ = text\n", wasm_safe = false, platforms = _docs_ir_arr_251[:], highlights = _docs_ir_arr_252[:], api = _docs_ir_arr_253[:]}
	_docs_ir_arr_257[0] = docs_ir.Api_Item{name = "loop_init", sig = "loop_init :: proc(l: ^Loop, capacity := 4096, max_ext_size := 64, allocator := context.allocator) -> Error", brief = "Reserves the loop socket table and internal buffers."}
	_docs_ir_arr_257[1] = docs_ir.Api_Item{name = "loop_run", sig = "loop_run :: proc(l: ^Loop) -> Error", brief = "Runs the loop until loop_stop, blocking in the OS wait."}
	_docs_ir_arr_257[2] = docs_ir.Api_Item{name = "loop_wakeup", sig = "loop_wakeup :: proc(l: ^Loop) -> Error", brief = "Wakes a running loop from another thread."}
	_docs_ir_arr_257[3] = docs_ir.Api_Item{name = "loop_defer", sig = "loop_defer :: proc(l: ^Loop, run: Hook, data: rawptr = nil) -> Error", brief = "Queues a callback to run on the loop thread."}
	_docs_ir_arr_257[4] = docs_ir.Api_Item{name = "listen", sig = "listen :: proc(l: ^Loop, ctx: ^Context, ep: net.Endpoint, reuse_port := false) -> (Socket, Error)", brief = "Starts listening on an endpoint with the supplied context."}
	_docs_ir_arr_257[5] = docs_ir.Api_Item{name = "connect", sig = "connect :: proc(l: ^Loop, ctx: ^Context, ep: net.Endpoint) -> (Socket, Error)", brief = "Starts a non-blocking connect with the supplied context."}
	_docs_ir_arr_257[6] = docs_ir.Api_Item{name = "loop_stop", sig = "loop_stop :: proc(l: ^Loop)", brief = "Requests the loop to stop after the current iteration."}
	_docs_ir_arr_260[0] = docs_ir.Api_Item{name = "dial_tcp_timed", sig = "dial_tcp_timed :: proc(endpoint: net.Endpoint, timeout: time.Duration) -> (socket: net.TCP_Socket, err: Dial_Error)", brief = "Connects to one endpoint within a timeout."}
	_docs_ir_arr_260[1] = docs_ir.Api_Item{name = "dial_host", sig = "dial_host :: proc(host: string, port: int, options: Dial_Options, allocator := context.allocator) -> (socket: net.TCP_Socket, err: Dial_Error)", brief = "Resolves a host and tries its addresses under the supplied dial options."}
	_docs_ir_arr_260[2] = docs_ir.Api_Item{name = "dial_endpoints", sig = "dial_endpoints :: proc(endpoints: []net.Endpoint, options: Dial_Options) -> (socket: net.TCP_Socket, err: Dial_Error)", brief = "Tries pre-resolved endpoints with staggering and an optional cancel token."}
	_docs_ir_arr_263[0] = docs_ir.Api_Item{name = "resolve", sig = "resolve :: proc(host: string, allocator := context.allocator) -> ([]net.Address, Error)", brief = "Blocking resolver using the host resolver configuration."}
	_docs_ir_arr_263[1] = docs_ir.Api_Item{name = "load_config", sig = "load_config :: proc(allocator := context.allocator) -> (cfg: Config, err: Error)", brief = "Loads the platform resolver configuration."}
	_docs_ir_arr_263[2] = docs_ir.Api_Item{name = "parse_resolv_conf", sig = "parse_resolv_conf :: proc(text: string, allocator := context.allocator) -> (cfg: Config, err: Error)", brief = "Parses resolv.conf text into a resolver Config."}
	_docs_ir_arr_263[3] = docs_ir.Api_Item{name = "query_begin", sig = "query_begin :: proc(q: ^Query, name: string, family_mask: Family_Mask, conf: ^Config) -> Query", brief = "Initializes a query state machine for a name and address family mask."}
	_docs_ir_arr_263[4] = docs_ir.Api_Item{name = "query_next_send", sig = "query_next_send :: proc(q: ^Query) -> (server: net.Endpoint, packet: []u8, transport: Transport, deadline: time.Tick)", brief = "Returns the next outgoing DNS packet and its deadline."}
	_docs_ir_arr_263[5] = docs_ir.Api_Item{name = "query_on_reply", sig = "query_on_reply :: proc(q: ^Query, bytes: []u8) -> (Status, Answer)", brief = "Consumes a DNS reply and advances the query state."}
	_docs_ir_arr_267[0] = docs_ir.Api_Item{name = "get", sig = "get :: proc(url: string, options: Options = {}, allocator := context.allocator) -> ([]u8, Error)", brief = "Performs a GET request and returns the owned response body for 2xx responses."}
	_docs_ir_arr_267[1] = docs_ir.Api_Item{name = "post_json", sig = "post_json :: proc(url: string, json: string = \"\", options: Options = {}, allocator := context.allocator) -> ([]u8, Error)", brief = "POSTs a JSON string as application/json and returns the owned response body."}
	_docs_ir_arr_267[2] = docs_ir.Api_Item{name = "request", sig = "request :: proc(method: Method, url: string, body: []u8 = nil, options: Options = {}, allocator := context.allocator) -> (res: Result, err: Error)", brief = "Performs an HTTP request and returns status, headers, and a streaming body."}
	_docs_ir_arr_267[3] = docs_ir.Api_Item{name = "body_read_all", sig = "body_read_all :: proc(r: ^Result, allocator := runtime.Allocator{}) -> ([]u8, Error)", brief = "Reads the entire streaming body into one owned byte slice."}
	_docs_ir_arr_267[4] = docs_ir.Api_Item{name = "result_destroy", sig = "result_destroy :: proc(r: ^Result)", brief = "Closes the response body and frees owned result fields."}
	_docs_ir_arr_267[5] = docs_ir.Api_Item{name = "parse_url", sig = "parse_url :: proc(url: string) -> (parsed: Parsed_Url, err: Error)", brief = "Splits a URL into borrowed scheme, host, port, path, query, and fragment slices."}
	_docs_ir_arr_270[0] = docs_ir.Api_Item{name = "parse_request", sig = "parse_request :: proc \"contextless\" (buf: []byte, out: ^Request_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status)", brief = "Parses an HTTP/1.x request head from a byte buffer."}
	_docs_ir_arr_270[1] = docs_ir.Api_Item{name = "parse_response", sig = "parse_response :: proc \"contextless\" (buf: []byte, out: ^Response_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status)", brief = "Parses an HTTP/1.x response head from a byte buffer."}
	_docs_ir_arr_270[2] = docs_ir.Api_Item{name = "parse_headers", sig = "parse_headers :: proc \"contextless\" (buf: []byte, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status)", brief = "Parses HTTP header lines only."}
	_docs_ir_arr_270[3] = docs_ir.Api_Item{name = "header_get", sig = "header_get :: proc \"contextless\" (headers: []Header, name: string) -> (value: string, ok: bool)", brief = "Returns the first case-insensitive header value match."}
	_docs_ir_arr_270[4] = docs_ir.Api_Item{name = "decode_chunked", sig = "decode_chunked :: proc \"contextless\" (dec: ^Chunked_Decoder, buf: []byte) -> (decoded: int, leftover: int, status: Status)", brief = "Decodes chunked transfer data in place incrementally."}
	_docs_ir_arr_274[0] = docs_ir.Api_Item{name = "serve", sig = "serve :: proc(ep: net.Endpoint, options: Server_Options, allocator := context.allocator) -> loop.Error", brief = "Initializes, listens, and runs an HTTP server on the current thread."}
	_docs_ir_arr_274[1] = docs_ir.Api_Item{name = "server_init", sig = "server_init :: proc(s: ^Server, options: Server_Options, allocator := context.allocator) -> loop.Error", brief = "Initializes a server around a new loop."}
	_docs_ir_arr_274[2] = docs_ir.Api_Item{name = "server_listen", sig = "server_listen :: proc(s: ^Server, ep: net.Endpoint, reuse_port := false) -> loop.Error", brief = "Starts listening on an endpoint."}
	_docs_ir_arr_274[3] = docs_ir.Api_Item{name = "router_init", sig = "router_init :: proc(r: ^Router, allocator := context.allocator)", brief = "Initializes a request router."}
	_docs_ir_arr_274[4] = docs_ir.Api_Item{name = "router_add", sig = "router_add :: proc(r: ^Router, method: string, pattern: string, handler: Handler) -> bool", brief = "Adds an exact or wildcard route for an HTTP method."}
	_docs_ir_arr_274[5] = docs_ir.Api_Item{name = "response_write", sig = "response_write :: proc(h: Response_Handle, data: []u8) -> (written: int, err: Response_Error)", brief = "Writes response bytes through a response handle."}
	_docs_ir_arr_274[6] = docs_ir.Api_Item{name = "server_destroy", sig = "server_destroy :: proc(s: ^Server)", brief = "Closes the listener and connections and frees server state."}
	_docs_ir_arr_278[0] = docs_ir.Api_Item{name = "connect", sig = "connect :: proc(url: string, opts := CONNECT_DEFAULT, allocator := context.allocator) -> (conn: Conn, err: Error)", brief = "Connects and completes the WebSocket opening handshake."}
	_docs_ir_arr_278[1] = docs_ir.Api_Item{name = "send_text", sig = "send_text :: proc(c: ^Conn, s: string) -> Error", brief = "Sends one masked Text frame."}
}

@(private)
_docs_ir_init_10 :: proc "contextless"() {
	_docs_ir_arr_278[2] = docs_ir.Api_Item{name = "send_binary", sig = "send_binary :: proc(c: ^Conn, b: []u8) -> Error", brief = "Sends one masked Binary frame."}
	_docs_ir_arr_278[3] = docs_ir.Api_Item{name = "recv", sig = "recv :: proc(c: ^Conn, allocator := context.allocator) -> (msg: Message, err: Error)", brief = "Receives the next reassembled Text, Binary, or Close message."}
	_docs_ir_arr_278[4] = docs_ir.Api_Item{name = "close", sig = "close :: proc(c: ^Conn, code: u16 = 1000, reason: string = \"\") -> Error", brief = "Sends a masked Close frame and updates connection state."}
	_docs_ir_arr_278[5] = docs_ir.Api_Item{name = "conn_destroy", sig = "conn_destroy :: proc(c: ^Conn)", brief = "Closes the transport if needed and frees connection buffers."}
	_docs_ir_arr_281[0] = docs_ir.Api_Item{name = "codec_init", sig = "codec_init :: proc(c: ^Codec, role: Role, opts := OPTS_DEFAULT, allocator := context.allocator) -> Error", brief = "Initializes a codec for a client or server role."}
	_docs_ir_arr_281[1] = docs_ir.Api_Item{name = "feed", sig = "feed :: proc(c: ^Codec, data_in: []u8) -> (consumed: int, ev: Event, err: Error)", brief = "Feeds bytes and returns the next decoded codec event."}
	_docs_ir_arr_281[2] = docs_ir.Api_Item{name = "encode_message", sig = "encode_message :: proc(c: ^Codec, dst: []u8, kind: Message_Kind, data: []u8, mask_key: [4]u8, compress := false) -> (n: int, err: Error)", brief = "Encodes one complete Text, Binary, or control message frame."}
	_docs_ir_arr_281[3] = docs_ir.Api_Item{name = "encode_close", sig = "encode_close :: proc(dst: []u8, code: u16, reason: []u8, masked: bool = false, mask_key: [4]u8 = {}) -> (n: int, err: Error)", brief = "Encodes a Close frame with status code and reason."}
	_docs_ir_arr_281[4] = docs_ir.Api_Item{name = "compress_permessage", sig = "compress_permessage :: proc(data: []u8, allocator := context.allocator) -> (out: []u8, err: Error)", brief = "Compresses a message payload using permessage-deflate."}
	_docs_ir_arr_285[0] = docs_ir.Api_Item{name = "listen", sig = "listen :: proc(l: ^loop.Loop, ep: net.Endpoint, opts := SERVER_DEFAULT, allocator := context.allocator) -> (^Server, Error)", brief = "Creates and starts an async WebSocket server on a loop."}
	_docs_ir_arr_285[1] = docs_ir.Api_Item{name = "connect_url", sig = "connect_url :: proc(l: ^loop.Loop, url: string, ep: net.Endpoint, opts := CLIENT_DEFAULT, allocator := context.allocator) -> (^Conn, Error)", brief = "Starts an async WebSocket client from a ws(s) URL and resolved endpoint."}
	_docs_ir_arr_285[2] = docs_ir.Api_Item{name = "send_text", sig = "send_text :: proc(c: ^Conn, s: string) -> (Send_Result, Error)", brief = "Sends one complete Text frame with backpressure handling."}
	_docs_ir_arr_285[3] = docs_ir.Api_Item{name = "end", sig = "end :: proc(c: ^Conn, code: u16 = 1000, reason: string = \"\") -> Error", brief = "Starts the WebSocket close handshake."}
	_docs_ir_arr_285[4] = docs_ir.Api_Item{name = "subscribe", sig = "subscribe :: proc(c: ^Conn, topic: string) -> Error", brief = "Subscribes a connection to a pub/sub topic."}
	_docs_ir_arr_285[5] = docs_ir.Api_Item{name = "publish", sig = "publish :: proc(c: ^Conn, topic: string, msg: string) -> int", brief = "Publishes a message to all connections subscribed to a topic."}
	_docs_ir_arr_285[6] = docs_ir.Api_Item{name = "server_destroy", sig = "server_destroy :: proc(srv: ^Server)", brief = "Closes the listener and all connections and restores loop hooks."}
	_docs_ir_arr_289[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(transport: Transport, allocator := context.allocator) -> Client", brief = "Creates a JSON-RPC client that takes ownership of a transport."}
	_docs_ir_arr_289[1] = docs_ir.Api_Item{name = "client_destroy", sig = "client_destroy :: proc(c: ^Client)", brief = "Frees the client and its owned transport state."}
	_docs_ir_arr_289[2] = docs_ir.Api_Item{name = "call", sig = "call :: proc(c: ^Client, method, params_json_raw: string, allocator := context.allocator) -> (string, Error)", brief = "Sends a request and returns the owned raw JSON result."}
	_docs_ir_arr_289[3] = docs_ir.Api_Item{name = "parse_response", sig = "parse_response :: proc(data: string, allocator := context.allocator) -> (Rpc_Response, Error)", brief = "Parses a JSON-RPC response envelope into result or error fields."}
	_docs_ir_arr_289[4] = docs_ir.Api_Item{name = "subscribe", sig = "subscribe :: proc(c: ^Client, method, params_json_raw: string, allocator := context.allocator) -> (string, Error)", brief = "Sends a subscription request and returns the subscription id."}
	_docs_ir_arr_289[5] = docs_ir.Api_Item{name = "unsubscribe", sig = "unsubscribe :: proc(c: ^Client, method, sub_id: string, allocator := context.allocator) -> Error", brief = "Sends the unsubscribe request for a subscription id."}
	_docs_ir_arr_293[0] = docs_ir.Api_Item{name = "transport_init", sig = "transport_init :: proc(t: ^Transport, cfg: Transport_Config) -> Error", brief = "Validates configuration and resets the SSH transport state."}
	_docs_ir_arr_293[1] = docs_ir.Api_Item{name = "transport_feed", sig = "transport_feed :: proc(t: ^Transport, recv_buf: []u8, send_buf: []u8) -> (consumed, send_written: int, ev: Event, err: Error)", brief = "Consumes encrypted bytes, advances key exchange, and emits transport events."}
	_docs_ir_arr_293[2] = docs_ir.Api_Item{name = "parse_openssh_public_key", sig = "parse_openssh_public_key :: proc(line: string, allocator := context.allocator) -> (Public_Key, Error)", brief = "Parses an authorized_keys or known_hosts public key line."}
	_docs_ir_arr_293[3] = docs_ir.Api_Item{name = "parse_openssh_private_key", sig = "parse_openssh_private_key :: proc(pem_data: []u8, passphrase: []u8 = nil, allocator := context.allocator) -> (Private_Key, Error)", brief = "Parses an OpenSSH private key with optional passphrase decryption."}
	_docs_ir_arr_293[4] = docs_ir.Api_Item{name = "dial_tcp", sig = "dial_tcp :: proc(ep: net.Endpoint, cfg: Transport_Config, allocator := context.allocator) -> (conn: ^Conn, err: Error)", brief = "Connects a blocking SSH client over TCP."}
	_docs_ir_arr_293[5] = docs_ir.Api_Item{name = "run", sig = "run :: proc(ep: net.Endpoint, user: string, auth: Client_Auth, verify_host_key: proc(key_blob: []u8, user_data: rawptr) -> bool, cmd: string, allocator := context.allocator, insecure_skip_host_key_check := false, verify_user_data: rawptr = nil) -> (res: Run_Result, err: Error)", brief = "High-level blocking SSH command execution and session helper."}
	_docs_ir_arr_293[6] = docs_ir.Api_Item{name = "async_connect_tcp", sig = "async_connect_tcp :: proc(s: ^Async_Session, l: ^nloop.Loop, ep: net.Endpoint, transport_cfg: Transport_Config, chan_cfg: Channel_Config, cbs: Async_Callbacks, allocator := context.allocator) -> Error", brief = "Starts an async SSH client session on a readiness loop."}
	_docs_ir_arr_297[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(c: ^Client, config := Client_Config{}, allocator := context.allocator) -> Error", brief = "Initializes an SFTP client state machine and pipeline."}
	_docs_ir_arr_297[1] = docs_ir.Api_Item{name = "client_feed", sig = "client_feed :: proc(c: ^Client, recv_buf: []byte) -> (consumed: int, ev: Reply_Event, err: Error)", brief = "Consumes one server packet and returns the matching reply event."}
	_docs_ir_arr_297[2] = docs_ir.Api_Item{name = "write_open", sig = "write_open :: proc(c: ^Client, send_buf: []byte, path: string, flags: Open_Flags, attrs: Attrs, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error)", brief = "Writes an SSHFXP_OPEN request into the caller send buffer."}
	_docs_ir_arr_297[3] = docs_ir.Api_Item{name = "write_read", sig = "write_read :: proc(c: ^Client, send_buf: []byte, handle: []byte, offset: u64, length: u32, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error)", brief = "Writes an SSHFXP_READ request for a handle range."}
	_docs_ir_arr_297[4] = docs_ir.Api_Item{name = "upload_file", sig = "upload_file :: proc(s: ^SSH_Session, local_path, remote_path: string, opts := Transfer_Options{}, allocator := context.allocator) -> (stats: Transfer_Stats, err: Error)", brief = "Pipelined upload of a local file over an SSH SFTP session."}
	_docs_ir_arr_297[5] = docs_ir.Api_Item{name = "download_file", sig = "download_file :: proc(s: ^SSH_Session, remote_path, local_path: string, opts := Transfer_Options{}, allocator := context.allocator) -> (stats: Transfer_Stats, err: Error)", brief = "Pipelined download of a remote file over an SSH SFTP session."}
	_docs_ir_arr_297[6] = docs_ir.Api_Item{name = "fs_server_init", sig = "fs_server_init :: proc(fs: ^FS_Server, config := FS_Server_Config{}, allocator := context.allocator) -> Error", brief = "Configures a portable SFTP file-server adapter."}
	_docs_ir_arr_297[7] = docs_ir.Api_Item{name = "ssh_serve_fs", sig = "ssh_serve_fs :: proc(conn: ^ssh.Conn, ch: ssh.Channel_Handle, fs: ^FS_Server, allocator := context.allocator) -> Error", brief = "Serves an SFTP filesystem over an SSH channel."}
	_docs_ir_arr_301[0] = docs_ir.Api_Item{name = "discover_gateways", sig = "discover_gateways :: proc(allocator := context.temp_allocator) -> (Gateway_Info, Portmap_Error)", brief = "Discovers IPv4 and IPv6 default gateways."}
	_docs_ir_arr_301[1] = docs_ir.Api_Item{name = "udp_client_open", sig = "udp_client_open :: proc(router: net.Endpoint, method: Method, local_ip: net.IP4_Address = {}, allocator := context.allocator) -> (Udp_Client, Portmap_Error)", brief = "Opens a PCP or NAT-PMP UDP port-mapping client."}
	_docs_ir_arr_301[2] = docs_ir.Api_Item{name = "upnp_discover", sig = "upnp_discover :: proc(gateway: net.IP4_Address, allocator := context.allocator) -> (Upnp_Client, Portmap_Error)", brief = "Discovers a UPnP IGD gateway description and control endpoint."}
	_docs_ir_arr_301[3] = docs_ir.Api_Item{name = "map_both", sig = "map_both :: proc(mapper: Mapper, config: Config) -> (Mapping, Portmap_Error)", brief = "Creates TCP and UDP mappings for a port through a Mapper."}
	_docs_ir_arr_301[4] = docs_ir.Api_Item{name = "close_mapping", sig = "close_mapping :: proc(mapper: Mapper, mapping: Mapping, internal_port: u16) -> Portmap_Error", brief = "Deletes an existing port mapping."}
	_docs_ir_arr_301[5] = docs_ir.Api_Item{name = "renewal_init", sig = "renewal_init :: proc(sched: ^Renewal_Scheduler, allocator := context.allocator, seed: u64 = 0)", brief = "Initializes a port-mapping lease renewal scheduler."}
	_docs_ir_arr_301[6] = docs_ir.Api_Item{name = "renewal_track", sig = "renewal_track :: proc(sched: ^Renewal_Scheduler, id: u64, transport: Transport, internal_port: u16, external: net.Endpoint, lease_seconds: u32, now: time.Time) -> Portmap_Error", brief = "Tracks a mapping lease for scheduled renewal."}
	_docs_ir_arr_301[7] = docs_ir.Api_Item{name = "renewal_poll", sig = "renewal_poll :: proc(sched: ^Renewal_Scheduler, now: time.Time, out_events: []Renewal_Event) -> (int, Portmap_Error)", brief = "Queues due renewal events into the caller output slice."}
	_docs_ir_arr_302[0] = docs_ir.Package_Spec{import_path = "onaz:net/loop", name = "loop", path = "lib/net/loop", brief = "Single-owner TCP readiness loop with Linux epoll, Windows IOCP/AFD, and macOS kqueue backends.", status = "stable", guide = "net", example = "import loop \"onaz:net/loop\"\n\nl: loop.Loop\nif err := loop.loop_init(&l); err != nil { return }\ndefer loop.loop_destroy(&l)\n", wasm_safe = false, platforms = _docs_ir_arr_255[:], highlights = _docs_ir_arr_256[:], api = _docs_ir_arr_257[:]}
	_docs_ir_arr_302[1] = docs_ir.Package_Spec{import_path = "onaz:net/dial", name = "dial", path = "lib/net/dial", brief = "Timed non-blocking TCP connect with per-attempt and overall deadlines plus cancellation.", status = "stable", guide = "net", example = "import \"onaz:net/dial\"\n\nsock, err := dial.dial_host(\"example.com\", 443, dial.Dial_Options{\n    overall_timeout = 5 * time.Second,\n})\nif err == nil {\n    defer net.close(sock)\n}\n", wasm_safe = false, platforms = _docs_ir_arr_258[:], highlights = _docs_ir_arr_259[:], api = _docs_ir_arr_260[:]}
	_docs_ir_arr_302[2] = docs_ir.Package_Spec{import_path = "onaz:net/dns", name = "dns", path = "lib/net/dns", brief = "Sans-I/O DNS resolver state machine plus a blocking resolver and resolver configuration.", status = "stable", guide = "net", example = "import \"onaz:net/dns\"\n\naddrs, err := dns.resolve(\"example.com\", context.allocator)\nif err == nil {\n    defer delete(addrs)\n}\n", wasm_safe = false, platforms = _docs_ir_arr_261[:], highlights = _docs_ir_arr_262[:], api = _docs_ir_arr_263[:]}
}

@(private)
_docs_ir_init_11 :: proc "contextless"() {
	_docs_ir_arr_302[3] = docs_ir.Package_Spec{import_path = "onaz:net/http", name = "http", path = "lib/net/http", brief = "Reusable HTTP/1.1 client with high-level helpers, streaming bodies, pools, cookies, proxies, and TLS 1.3/1.2.", status = "stable", guide = "net", example = "import \"onaz:net/http\"\n\nbody, err := http.post_json(\"https://example.test/api\", \"{\\\"ping\\\":true}\")\nif err == nil {\n    defer delete(body)\n}\n", wasm_safe = false, platforms = _docs_ir_arr_264[:], depends = _docs_ir_arr_265[:], highlights = _docs_ir_arr_266[:], api = _docs_ir_arr_267[:]}
	_docs_ir_arr_302[4] = docs_ir.Package_Spec{import_path = "onaz:net/http/parse", name = "parse", path = "lib/net/http/parse", brief = "Pure zero-copy, zero-allocation HTTP/1.x head parser and in-place chunked decoder.", status = "stable", guide = "net", example = "import parse \"onaz:net/http/parse\"\n\nline: parse.Response_Line\nheaders: [32]parse.Header\nconsumed, status := parse.parse_response(raw[:], &line, headers[:])\nif status == .Complete {\n    ct, ok := parse.header_get(headers[:line.header_count], \"Content-Type\")\n    _ = ct; _ = ok; _ = consumed\n}\n", wasm_safe = false, platforms = _docs_ir_arr_268[:], highlights = _docs_ir_arr_269[:], api = _docs_ir_arr_270[:]}
	_docs_ir_arr_302[5] = docs_ir.Package_Spec{import_path = "onaz:net/http/server", name = "server", path = "lib/net/http/server", brief = "HTTP/1.1 server on the readiness loop with streaming bodies, routing, and upgrades.", status = "stable", guide = "net", example = "import server \"onaz:net/http/server\"\n\n// Register handlers on server.Server_Options.Handler callbacks and run:\nerr := server.serve(net.Endpoint{address = net.IP4_Loopback, port = 8080}, opts)\n_ = err\n", wasm_safe = false, platforms = _docs_ir_arr_271[:], depends = _docs_ir_arr_272[:], highlights = _docs_ir_arr_273[:], api = _docs_ir_arr_274[:]}
	_docs_ir_arr_302[6] = docs_ir.Package_Spec{import_path = "onaz:net/ws", name = "ws", path = "lib/net/ws", brief = "Pure-Odin RFC 6455 WebSocket client for ws:// and wss:// URLs with blocking send and receive.", status = "stable", guide = "net", example = "import \"onaz:net/ws\"\n\nconn, err := ws.connect(\"wss://example.test/socket\")\nif err != nil { return }\ndefer ws.conn_destroy(&conn)\nif err = ws.send_text(&conn, \"hello\"); err == nil {\n    msg, rerr := ws.recv(&conn)\n    if rerr == nil { defer delete(msg.data) }\n}\n", wasm_safe = false, platforms = _docs_ir_arr_275[:], depends = _docs_ir_arr_276[:], highlights = _docs_ir_arr_277[:], api = _docs_ir_arr_278[:]}
	_docs_ir_arr_302[7] = docs_ir.Package_Spec{import_path = "onaz:net/ws/codec", name = "ws_codec", path = "lib/net/ws/codec", brief = "Pure RFC 6455 and RFC 7692 WebSocket codec with no I/O for clients and servers.", status = "stable", guide = "net", example = "import wc \"onaz:net/ws/codec\"\n\nc: wc.Codec\nif err := wc.codec_init(&c, .Server, wc.OPTS_DEFAULT); err != nil { return }\ndefer wc.codec_destroy(&c)\nframe: [256]u8\nn, ferr := wc.encode_message(&c, frame[:], .Text, transmute([]u8)string(\"hi\"), {})\n_, _ = n, ferr\n", wasm_safe = false, platforms = _docs_ir_arr_279[:], highlights = _docs_ir_arr_280[:], api = _docs_ir_arr_281[:]}
	_docs_ir_arr_302[8] = docs_ir.Package_Spec{import_path = "onaz:net/ws/server", name = "ws_server", path = "lib/net/ws/server", brief = "Async WebSocket server and client on the readiness loop with pub/sub and backpressure.", status = "stable", guide = "net", example = "import \"core:net\"\nimport loop \"onaz:net/loop\"\nimport wss \"onaz:net/ws/server\"\n\nl: loop.Loop\nif err := loop.loop_init(&l); err != nil { return }\ndefer loop.destroy(&l)\nsrv, serr := wss.listen(&l, net.Endpoint{address = net.IP4_Loopback, port = 8080})\nif serr != nil { return }\ndefer wss.server_destroy(srv)\n", wasm_safe = false, platforms = _docs_ir_arr_282[:], depends = _docs_ir_arr_283[:], highlights = _docs_ir_arr_284[:], api = _docs_ir_arr_285[:]}
	_docs_ir_arr_302[9] = docs_ir.Package_Spec{import_path = "onaz:net/jsonrpc", name = "jsonrpc", path = "lib/net/jsonrpc", brief = "Chain-independent JSON-RPC 2.0 request building, response parsing, transports, and subscriptions.", status = "stable", guide = "net", example = "import \"onaz:net/jsonrpc\"\n\nc := jsonrpc.client_init(transport)\ndefer jsonrpc.client_destroy(&c)\nraw, err := jsonrpc.call(&c, \"eth_chainId\", \"[]\")\nif err == nil { defer delete(raw) }\n", wasm_safe = false, platforms = _docs_ir_arr_286[:], depends = _docs_ir_arr_287[:], highlights = _docs_ir_arr_288[:], api = _docs_ir_arr_289[:]}
	_docs_ir_arr_302[10] = docs_ir.Package_Spec{import_path = "onaz:net/ssh", name = "ssh", path = "lib/net/ssh", brief = "Pure-Odin SSH with a sans-I/O transport, keys, auth, channels, agent codec, and blocking/async drivers.", status = "stable", guide = "net", example = "import \"onaz:net/ssh\"\n\n// Blocking driver: authenticate and run a command on an endpoint.\nres, err := ssh.run(ep, \"user\", auth, verify_host_key, \"uname -a\")\n_ = res; _ = err\n", wasm_safe = false, platforms = _docs_ir_arr_290[:], depends = _docs_ir_arr_291[:], highlights = _docs_ir_arr_292[:], api = _docs_ir_arr_293[:]}
	_docs_ir_arr_302[11] = docs_ir.Package_Spec{import_path = "onaz:net/sftp", name = "sftp", path = "lib/net/sftp", brief = "Sans-I/O SFTP version 3 client and server engine with SSH and loop drivers and high-tier transfers.", status = "stable", guide = "net", example = "import \"onaz:net/sftp\"\n\n// Client state machine packets, or high-tier transfers over an SSH SFTP session:\nstats, err := sftp.upload_file(&session, \"local.bin\", \"/remote.bin\")\n_ = stats; _ = err\n", wasm_safe = false, platforms = _docs_ir_arr_294[:], depends = _docs_ir_arr_295[:], highlights = _docs_ir_arr_296[:], api = _docs_ir_arr_297[:]}
	_docs_ir_arr_302[12] = docs_ir.Package_Spec{import_path = "onaz:net/portmap", name = "portmap", path = "lib/net/portmap", brief = "Router port mapping with PCP, NAT-PMP, and UPnP IGD clients and lease renewal scheduling.", status = "stable", guide = "net", example = "import \"onaz:net/portmap\"\n\ngws, err := portmap.discover_gateways()\nif err == nil {\n    _ = gws\n    // open a UDP or UPnP client, then map_both and track renewal\n}\n", wasm_safe = false, platforms = _docs_ir_arr_298[:], depends = _docs_ir_arr_299[:], highlights = _docs_ir_arr_300[:], api = _docs_ir_arr_301[:]}
	_docs_ir_arr_306[0] = docs_ir.Api_Item{name = "exec", sig = "exec :: proc(c: Conn, sql: string, allocator := context.allocator) -> Error", brief = "Executes a SQL statement without parameters."}
	_docs_ir_arr_306[1] = docs_ir.Api_Item{name = "exec_params", sig = "exec_params :: proc(c: Conn, sql: string, params: ..Param) -> (Exec_Result, Error)", brief = "Executes a parameterized SQL statement and returns affected rows."}
	_docs_ir_arr_306[2] = docs_ir.Api_Item{name = "query_all", sig = "query_all :: proc(c: Conn, sql: string, allocator := context.allocator) -> (rows: Rows, err: Error)", brief = "Runs a query and returns owned rows across the tagged driver."}
	_docs_ir_arr_306[3] = docs_ir.Api_Item{name = "rows_destroy", sig = "rows_destroy :: proc(rows: Rows, allocator := context.allocator)", brief = "Frees rows returned by query_all."}
	_docs_ir_arr_306[4] = docs_ir.Api_Item{name = "prepare", sig = "prepare :: proc(c: Conn, sql: string, allocator := context.allocator) -> (s: Stmt, err: Error)", brief = "Prepares a statement or validates and caches SQL for one-shot drivers."}
	_docs_ir_arr_306[5] = docs_ir.Api_Item{name = "tx_begin", sig = "tx_begin :: proc(c: Conn, opts := Tx_Options{}) -> (tx: Tx, err: Error)", brief = "Starts a transaction with optional isolation and read-only settings."}
	_docs_ir_arr_306[6] = docs_ir.Api_Item{name = "tx_commit", sig = "tx_commit :: proc(tx: ^Tx) -> Error", brief = "Commits an active transaction."}
	_docs_ir_arr_306[7] = docs_ir.Api_Item{name = "query_all_struct", sig = "query_all_struct :: proc($T: typeid, c: Conn, sql: string, params: []Param = nil, opts := Scan_Options{}, allocator := context.allocator) -> ([]T, Error)", brief = "Queries rows and scans them into a slice of structs."}
	_docs_ir_arr_309[0] = docs_ir.Api_Item{name = "db_open_memory_rw", sig = "db_open_memory_rw :: proc(db: ^DB, allocator := context.allocator) -> Error", brief = "Opens a brand-new writable in-memory SQLite database."}
	_docs_ir_arr_309[1] = docs_ir.Api_Item{name = "db_open_file_rw", sig = "db_open_file_rw :: proc(db: ^DB, path: string, allocator := context.allocator) -> Error", brief = "Opens an existing database file or creates a new one."}
	_docs_ir_arr_309[2] = docs_ir.Api_Item{name = "db_close", sig = "db_close :: proc(db: ^DB) -> Error", brief = "Closes the database and releases its resources."}
	_docs_ir_arr_309[3] = docs_ir.Api_Item{name = "exec", sig = "exec :: proc(db: ^DB, sql: string, allocator := context.allocator) -> Error", brief = "Executes SQL DDL or DML against the database."}
	_docs_ir_arr_309[4] = docs_ir.Api_Item{name = "exec_params", sig = "exec_params :: proc(db: ^DB, sql: string, params: ..Param) -> Error", brief = "Executes a parameterized statement with real bound parameters."}
	_docs_ir_arr_309[5] = docs_ir.Api_Item{name = "prepare", sig = "prepare :: proc(db: ^DB, sql: string, allocator := context.allocator) -> (s: Prepared_Stmt, err: Error)", brief = "Compiles a SQL statement into a prepared statement."}
	_docs_ir_arr_309[6] = docs_ir.Api_Item{name = "step", sig = "step :: proc(s: ^Prepared_Stmt) -> (Step_Result, Error)", brief = "Advances a prepared statement to the next row or completion."}
	_docs_ir_arr_309[7] = docs_ir.Api_Item{name = "query_all", sig = "query_all :: proc(db: ^DB, sql: string, allocator := context.allocator) -> (rows: []Row_Owned, err: Error)", brief = "Runs a SELECT and returns every row with owned values."}
	_docs_ir_arr_309[8] = docs_ir.Api_Item{name = "query_all_struct", sig = "query_all_struct :: proc($T: typeid, db: ^DB, sql: string, params: []Param = nil, opts := Scan_Options{}, allocator := context.allocator) -> ([]T, Error)", brief = "Runs a parameterized SELECT and scans every row into structs."}
	_docs_ir_arr_313[0] = docs_ir.Api_Item{name = "connect", sig = "connect :: proc(c: ^Conn, cfg: Conn_Config, allocator := context.allocator) -> Error", brief = "Opens and authenticates a blocking PostgreSQL connection."}
	_docs_ir_arr_313[1] = docs_ir.Api_Item{name = "close", sig = "close :: proc(c: ^Conn) -> Error", brief = "Sends Terminate and releases connection resources."}
	_docs_ir_arr_313[2] = docs_ir.Api_Item{name = "exec", sig = "exec :: proc(c: ^Conn, sql: string) -> Error", brief = "Executes a simple SQL command."}
	_docs_ir_arr_313[3] = docs_ir.Api_Item{name = "query_all", sig = "query_all :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> (result: Result, err: Error)", brief = "Runs a simple query and returns owned rows and column metadata."}
	_docs_ir_arr_313[4] = docs_ir.Api_Item{name = "exec_params", sig = "exec_params :: proc(c: ^Conn, sql: string, params: ..Param) -> (res: Command_Result, err: Error)", brief = "Runs a binary extended-query command with bound parameters."}
	_docs_ir_arr_313[5] = docs_ir.Api_Item{name = "query_all_struct", sig = "query_all_struct :: proc($T: typeid, c: ^Conn, sql: string, params: []Param = nil, opts := Scan_Options{}, allocator := context.allocator) -> ([]T, Error)", brief = "Runs a parameterized query and scans rows into structs."}
	_docs_ir_arr_313[6] = docs_ir.Api_Item{name = "tx_begin", sig = "tx_begin :: proc(c: ^Conn, opts := Tx_Options{}) -> (tx: Tx, err: Error)", brief = "Starts a blocking transaction with isolation and read-only options."}
	_docs_ir_arr_313[7] = docs_ir.Api_Item{name = "tx_commit", sig = "tx_commit :: proc(tx: ^Tx) -> Error", brief = "Commits the blocking transaction."}
	_docs_ir_arr_317[0] = docs_ir.Api_Item{name = "connect", sig = "connect :: proc(host: string, port: int, cfg: Client_Config, allocator := context.allocator) -> (conn: ^Conn, err: Error)", brief = "Opens and authenticates a blocking MySQL/MariaDB connection."}
	_docs_ir_arr_317[1] = docs_ir.Api_Item{name = "close", sig = "close :: proc(conn: ^Conn)", brief = "Closes the connection and frees its buffers."}
	_docs_ir_arr_317[2] = docs_ir.Api_Item{name = "exec", sig = "exec :: proc(conn: ^Conn, sql: string) -> Error", brief = "Executes a SQL command."}
	_docs_ir_arr_317[3] = docs_ir.Api_Item{name = "query_all", sig = "query_all :: proc(conn: ^Conn, sql: string, allocator := context.allocator) -> (res: Query_Result, err: Error)", brief = "Runs a query and returns result rows and columns."}
	_docs_ir_arr_317[4] = docs_ir.Api_Item{name = "exec_params", sig = "exec_params :: proc(c: ^Conn, sql: string, params: ..Query_Param) -> (OK_Packet, Error)", brief = "Executes a binary prepared statement with parameters."}
	_docs_ir_arr_317[5] = docs_ir.Api_Item{name = "query_all_struct", sig = "query_all_struct :: proc($T: typeid, c: ^Conn, sql: string, params: []Query_Param = nil, opts := Scan_Options{}, allocator := context.allocator) -> ([]T, Error)", brief = "Runs a parameterized query and scans rows into structs."}
	_docs_ir_arr_317[6] = docs_ir.Api_Item{name = "tx_begin", sig = "tx_begin :: proc(tx: ^Tx, conn: ^Conn, opts := Tx_Options{}) -> Error", brief = "Starts a transaction with isolation and read-only options."}
	_docs_ir_arr_317[7] = docs_ir.Api_Item{name = "tx_commit", sig = "tx_commit :: proc(tx: ^Tx) -> Error", brief = "Commits the transaction."}
	_docs_ir_arr_320[0] = docs_ir.Api_Item{name = "open_memory", sig = "open_memory :: proc(main_data: []u8, wal_data: []u8 = nil, deferred := false, allocator := context.allocator) -> (conn: ^Conn, err: Error)", brief = "Opens a connection over borrowed database bytes and optional WAL bytes."}
	_docs_ir_arr_320[1] = docs_ir.Api_Item{name = "open_file", sig = "open_file :: proc(path: string, allocator := context.allocator) -> (conn: ^Conn, err: Error)", brief = "Opens a database file."}
	_docs_ir_arr_320[2] = docs_ir.Api_Item{name = "close", sig = "close :: proc(c: ^Conn)", brief = "Closes the connection and releases its resources."}
	_docs_ir_arr_320[3] = docs_ir.Api_Item{name = "exec", sig = "exec :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> Error", brief = "Executes SQL DDL or DML."}
	_docs_ir_arr_320[4] = docs_ir.Api_Item{name = "exec_params", sig = "exec_params :: proc(c: ^Conn, sql: string, params: ..Param) -> Error", brief = "Executes a parameterized statement."}
}

@(private)
_docs_ir_init_12 :: proc "contextless"() {
	_docs_ir_arr_320[5] = docs_ir.Api_Item{name = "prepare", sig = "prepare :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> (s: Stmt, err: Error)", brief = "Compiles SQL into a prepared statement."}
	_docs_ir_arr_320[6] = docs_ir.Api_Item{name = "step", sig = "step :: proc(s: ^Stmt) -> (Step_Result, Error)", brief = "Advances a prepared statement."}
	_docs_ir_arr_320[7] = docs_ir.Api_Item{name = "query_all", sig = "query_all :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> (rows: []Row_Owned, err: Error)", brief = "Runs a SELECT and returns owned rows."}
	_docs_ir_arr_320[8] = docs_ir.Api_Item{name = "query_all_struct", sig = "query_all_struct :: proc($T: typeid, c: ^Conn, sql: string, params: []Param = nil, opts := Scan_Options{}, allocator := context.allocator) -> ([]T, Error)", brief = "Runs a parameterized SELECT and scans into structs."}
	_docs_ir_arr_321[0] = docs_ir.Package_Spec{import_path = "onaz:db", name = "db", path = "lib/db", brief = "Thin shared SQL layer dispatching over PostgreSQL, MySQL, SQLite, and Turso drivers.", status = "stable", guide = "db", example = "import \"onaz:db\"\n\n// c is a db.Conn opened through one of the four drivers.\nerr := db.exec(c, \"CREATE TABLE IF NOT EXISTS t (id INTEGER PRIMARY KEY)\")\nif err == nil {\n    rows, qerr := db.query_all(c, \"SELECT id FROM t\")\n    if qerr == nil {\n        defer db.rows_destroy(rows)\n    }\n}\n", wasm_safe = false, platforms = _docs_ir_arr_303[:], depends = _docs_ir_arr_304[:], highlights = _docs_ir_arr_305[:], api = _docs_ir_arr_306[:]}
	_docs_ir_arr_321[1] = docs_ir.Package_Spec{import_path = "onaz:db/sqlite", name = "sqlite", path = "lib/db/sqlite", brief = "Pure-Odin SQLite port with a sans-I/O storage stack, SQL compiler, VDBE, writable pager, and high-tier API.", status = "stable", guide = "db", example = "import sqlite \"onaz:db/sqlite\"\n\ndb: sqlite.DB\nif err := sqlite.db_open_memory_rw(&db); err != nil { return }\ndefer sqlite.db_close(&db)\nif err := sqlite.exec(&db, \"CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)\"); err != nil { return }\n_ = sqlite.exec_params(&db, \"INSERT INTO t (name) VALUES (?)\", \"ada\")\n", wasm_safe = false, platforms = _docs_ir_arr_307[:], highlights = _docs_ir_arr_308[:], api = _docs_ir_arr_309[:]}
	_docs_ir_arr_321[2] = docs_ir.Package_Spec{import_path = "onaz:db/postgres", name = "postgres", path = "lib/db/postgres", brief = "Pure-Odin sans-I/O PostgreSQL 18+ client with blocking and loop drivers, SCRAM/TLS, pooling, and scanning.", status = "stable", guide = "db", example = "import pg \"onaz:db/postgres\"\n\nc: pg.Conn\nif err := pg.connect(&c, pg.Conn_Config{host = \"127.0.0.1\", port = 5432, user = \"postgres\"}); err != nil { return }\ndefer pg.close(&c)\nrows, err := pg.query_all(&c, \"SELECT 1\")\nif err == nil { defer pg.result_destroy(&rows) }\n", wasm_safe = false, platforms = _docs_ir_arr_310[:], depends = _docs_ir_arr_311[:], highlights = _docs_ir_arr_312[:], api = _docs_ir_arr_313[:]}
	_docs_ir_arr_321[3] = docs_ir.Package_Spec{import_path = "onaz:db/mysql", name = "mysql", path = "lib/db/mysql", brief = "Pure-Odin MySQL and MariaDB wire client with blocking and loop drivers, TLS, compression, transactions, and scanning.", status = "stable", guide = "db", example = "import mysql \"onaz:db/mysql\"\n\nconn, err := mysql.connect(\"127.0.0.1\", 3306, mysql.Client_Config{user = \"root\"})\nif err != nil { return }\ndefer mysql.close(conn)\nif err = mysql.exec(conn, \"SELECT 1\"); err != nil { return }\n", wasm_safe = false, platforms = _docs_ir_arr_314[:], depends = _docs_ir_arr_315[:], highlights = _docs_ir_arr_316[:], api = _docs_ir_arr_317[:]}
	_docs_ir_arr_321[4] = docs_ir.Package_Spec{import_path = "onaz:db/turso", name = "turso", path = "lib/db/turso", brief = "Pure-Odin Turso SQLite-compatible engine with WAL, pager, B-trees, query execution, and struct scanning.", status = "stable", guide = "db", example = "import turso \"onaz:db/turso\"\n\nc, err := turso.open_file(\"app.db\")\nif err != nil { return }\ndefer turso.close(c)\nif err = turso.exec(c, \"CREATE TABLE IF NOT EXISTS t (id INTEGER)\"); err != nil { return }\n", wasm_safe = false, platforms = _docs_ir_arr_318[:], highlights = _docs_ir_arr_319[:], api = _docs_ir_arr_320[:]}
	_docs_ir_arr_324[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(c: ^Client, cfg: Client_Config) -> Error", brief = "Initializes a TLS 1.3 client context with SNI, ALPN, and trust options."}
	_docs_ir_arr_324[1] = docs_ir.Api_Item{name = "client_reset", sig = "client_reset :: proc(c: ^Client)", brief = "Zeroes all key material and resets the client state."}
	_docs_ir_arr_324[2] = docs_ir.Api_Item{name = "client_start_handshake", sig = "client_start_handshake :: proc(c: ^Client, out: []u8) -> (written: int, err: Error)", brief = "Writes the initial ClientHello record into the send buffer."}
	_docs_ir_arr_324[3] = docs_ir.Api_Item{name = "client_feed", sig = "client_feed :: proc(c: ^Client, recv_buf: []u8, send_buf: []u8) -> (consumed: int, send_written: int, event: Event, err: Error)", brief = "Consumes received records, advances the handshake, and emits events or outgoing bytes."}
	_docs_ir_arr_324[4] = docs_ir.Api_Item{name = "client_encrypt", sig = "client_encrypt :: proc(c: ^Client, dst: []u8, plaintext: []u8) -> (written: int, err: Error)", brief = "Encrypts one ApplicationData record."}
	_docs_ir_arr_324[5] = docs_ir.Api_Item{name = "client_close_notify", sig = "client_close_notify :: proc(c: ^Client, dst: []u8) -> (written: int, err: Error)", brief = "Writes an encrypted close_notify alert."}
	_docs_ir_arr_324[6] = docs_ir.Api_Item{name = "client_state", sig = "client_state :: proc(c: ^Client) -> State", brief = "Returns the current TLS connection state."}
	_docs_ir_arr_324[7] = docs_ir.Api_Item{name = "client_channel_binding_exporter", sig = "client_channel_binding_exporter :: proc(c: ^Client, dst: []u8) -> Error", brief = "Derives an RFC 9266 channel binding exporter."}
	_docs_ir_arr_327[0] = docs_ir.Api_Item{name = "client_handshake", sig = "client_handshake :: proc(socket: ^Socket, tcp: net.TCP_Socket, host_name: string, store: ^cert_store.Store = nil, allocator: runtime.Allocator = context.allocator) -> Error", brief = "Performs a TLS 1.2 handshake over a connected blocking TCP socket."}
	_docs_ir_arr_327[1] = docs_ir.Api_Item{name = "client_handshake_with_cache", sig = "client_handshake_with_cache :: proc(socket: ^Socket, tcp: net.TCP_Socket, host_name: string, port: int, store: ^cert_store.Store = nil, cache: ^Session_Cache = nil, allocator: runtime.Allocator = context.allocator) -> Error", brief = "Performs a handshake with client-side session resumption."}
	_docs_ir_arr_327[2] = docs_ir.Api_Item{name = "send", sig = "send :: proc(socket: ^Socket, buf: []byte) -> (n: int, err: Error)", brief = "Encrypts and sends application data."}
	_docs_ir_arr_327[3] = docs_ir.Api_Item{name = "recv", sig = "recv :: proc(socket: ^Socket, buf: []byte) -> (n: int, err: Error)", brief = "Receives and decrypts application data."}
	_docs_ir_arr_327[4] = docs_ir.Api_Item{name = "close", sig = "close :: proc(socket: ^Socket)", brief = "Sends close_notify, closes the TCP socket, and wipes secrets."}
	_docs_ir_arr_327[5] = docs_ir.Api_Item{name = "session_cache_destroy", sig = "session_cache_destroy :: proc(cache: ^Session_Cache)", brief = "Wipes and frees a session resumption cache."}
	_docs_ir_arr_330[0] = docs_ir.Api_Item{name = "context_create", sig = "context_create :: proc(randomize: bool = true) -> (Context, Error)", brief = "Creates a signing context, optionally randomized from core:crypto rand bytes."}
	_docs_ir_arr_330[1] = docs_ir.Api_Item{name = "context_destroy", sig = "context_destroy :: proc(ctx: ^Context)", brief = "Releases a secp256k1 context idempotently."}
	_docs_ir_arr_330[2] = docs_ir.Api_Item{name = "secret_key_generate", sig = "secret_key_generate :: proc(ctx: ^Context) -> (Secret_Key, Error)", brief = "Generates a valid secret key."}
	_docs_ir_arr_330[3] = docs_ir.Api_Item{name = "sign", sig = "sign :: proc(ctx: ^Context, msg_hash: [32]u8, seckey: Secret_Key) -> (Signature, Error)", brief = "Produces a deterministic low-S ECDSA signature."}
	_docs_ir_arr_330[4] = docs_ir.Api_Item{name = "verify", sig = "verify :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Signature, pub: []u8) -> bool", brief = "Verifies an ECDSA signature while rejecting high-S values."}
	_docs_ir_arr_330[5] = docs_ir.Api_Item{name = "secret_key_tweak_add", sig = "secret_key_tweak_add :: proc(ctx: ^Context, seckey: Secret_Key, tweak: [32]u8) -> (Secret_Key, Error)", brief = "Adds a BIP-32 tweak to a secret key."}
	_docs_ir_arr_330[6] = docs_ir.Api_Item{name = "public_key_tweak_add", sig = "public_key_tweak_add :: proc(ctx: ^Context, pub: Public_Key_Compressed, tweak: [32]u8) -> (Public_Key_Compressed, Error)", brief = "Adds a BIP-32 tweak to a compressed public key."}
	_docs_ir_arr_330[7] = docs_ir.Api_Item{name = "ecdh", sig = "ecdh :: proc(ctx: ^Context, pub: []u8, seckey: Secret_Key) -> ([32]u8, Error)", brief = "Computes the ECDH shared secret hash."}
	_docs_ir_arr_334[0] = docs_ir.Api_Item{name = "generate", sig = "generate :: proc(count: Word_Count, allocator := context.allocator) -> (string, Error)", brief = "Generates a mnemonic with the requested word count."}
	_docs_ir_arr_334[1] = docs_ir.Api_Item{name = "validate", sig = "validate :: proc(mnemonic: string) -> Error", brief = "Validates word count, list membership, spacing, and checksum."}
	_docs_ir_arr_334[2] = docs_ir.Api_Item{name = "to_seed", sig = "to_seed :: proc(mnemonic, passphrase: string, allocator := context.allocator) -> (Seed, Error)", brief = "Derives the 64-byte BIP-39 seed with PBKDF2-HMAC-SHA512."}
	_docs_ir_arr_334[3] = docs_ir.Api_Item{name = "entropy_to_mnemonic", sig = "entropy_to_mnemonic :: proc(entropy: []u8, allocator := context.allocator) -> (string, Error)", brief = "Encodes entropy bytes as a BIP-39 mnemonic."}
	_docs_ir_arr_334[4] = docs_ir.Api_Item{name = "mnemonic_to_entropy", sig = "mnemonic_to_entropy :: proc(mnemonic: string, allocator := context.allocator) -> ([]u8, Error)", brief = "Decodes and validates a mnemonic back to entropy bytes."}
	_docs_ir_arr_338[0] = docs_ir.Api_Item{name = "master_from_seed", sig = "master_from_seed :: proc(ctx: ^secp.Context, seed: []u8) -> (Extended_Key, Error)", brief = "Derives the BIP-32 master extended key from a seed."}
	_docs_ir_arr_338[1] = docs_ir.Api_Item{name = "derive_child", sig = "derive_child :: proc(ctx: ^secp.Context, key: Extended_Key, index: u32) -> (Extended_Key, Error)", brief = "Performs one CKD step on an extended key."}
	_docs_ir_arr_338[2] = docs_ir.Api_Item{name = "derive_path", sig = "derive_path :: proc(ctx: ^secp.Context, key: Extended_Key, path: string) -> (Extended_Key, Error)", brief = "Derives a key along a path such as m/44'/60'/0'/0/0."}
	_docs_ir_arr_338[3] = docs_ir.Api_Item{name = "evm_account_key", sig = "evm_account_key :: proc(ctx: ^secp.Context, seed: []u8, index: u32) -> ([32]u8, Error)", brief = "Derives the Ethereum account secret key at a standard BIP-44 index."}
	_docs_ir_arr_338[4] = docs_ir.Api_Item{name = "to_string", sig = "to_string :: proc(key: Extended_Key, allocator := context.allocator) -> string", brief = "Serializes an extended key to an xprv or xpub Base58Check string."}
	_docs_ir_arr_338[5] = docs_ir.Api_Item{name = "serialize", sig = "serialize :: proc(key: Extended_Key) -> [78]u8", brief = "Serializes an extended key to its 78-byte payload."}
	_docs_ir_arr_338[6] = docs_ir.Api_Item{name = "deserialize", sig = "deserialize :: proc(ctx: ^secp.Context, data: [78]u8) -> (Extended_Key, Error)", brief = "Parses a 78-byte extended key payload."}
	_docs_ir_arr_342[0] = docs_ir.Api_Item{name = "master_from_seed", sig = "master_from_seed :: proc(seed: []u8) -> (Key, Error)", brief = "Derives the SLIP-0010 Ed25519 master key from a seed."}
	_docs_ir_arr_342[1] = docs_ir.Api_Item{name = "derive_child", sig = "derive_child :: proc(key: Key, index: u32) -> (Key, Error)", brief = "Performs one hardened CKD step."}
	_docs_ir_arr_342[2] = docs_ir.Api_Item{name = "derive_path", sig = "derive_path :: proc(seed: []u8, path: string) -> (Key, Error)", brief = "Derives a key from seed along a hardened path."}
	_docs_ir_arr_342[3] = docs_ir.Api_Item{name = "solana_account", sig = "solana_account :: proc(seed: []u8, account: u32) -> ([32]u8, [32]u8, Error)", brief = "Derives the Solana account secret and public key."}
	_docs_ir_arr_342[4] = docs_ir.Api_Item{name = "sui_account", sig = "sui_account :: proc(seed: []u8, account: u32) -> ([32]u8, [32]u8, Error)", brief = "Derives the Sui account secret and public key."}
}

@(private)
_docs_ir_init_13 :: proc "contextless"() {
	_docs_ir_arr_345[0] = docs_ir.Api_Item{name = "hash", sig = "hash :: proc(data: []u8) -> Digest", brief = "Computes one-shot RIPEMD-160."}
	_docs_ir_arr_345[1] = docs_ir.Api_Item{name = "hash160", sig = "hash160 :: proc(data: []u8) -> Digest", brief = "Computes RIPEMD-160(SHA-256(data))."}
	_docs_ir_arr_345[2] = docs_ir.Api_Item{name = "init", sig = "init :: proc(ctx: ^Context)", brief = "Initializes an incremental RIPEMD-160 context."}
	_docs_ir_arr_345[3] = docs_ir.Api_Item{name = "update", sig = "update :: proc(ctx: ^Context, data: []u8)", brief = "Feeds bytes into an incremental context."}
	_docs_ir_arr_345[4] = docs_ir.Api_Item{name = "final", sig = "final :: proc(ctx: ^Context, out: ^Digest)", brief = "Writes the final digest."}
	_docs_ir_arr_348[0] = docs_ir.Api_Item{name = "init", sig = "init :: proc(c: ^Cipher, key: []u8) -> Error", brief = "Loads the pi tables and expands the supplied key."}
	_docs_ir_arr_348[1] = docs_ir.Api_Item{name = "init_salted", sig = "init_salted :: proc(c: ^Cipher, key, salt: []u8) -> Error", brief = "Initializes with key and salt for Eksblowfish."}
	_docs_ir_arr_348[2] = docs_ir.Api_Item{name = "expand_key", sig = "expand_key :: proc(c: ^Cipher, key, salt: []u8)", brief = "Runs one Eksblowfish expansion step."}
	_docs_ir_arr_348[3] = docs_ir.Api_Item{name = "encrypt_block", sig = "encrypt_block :: proc(c: ^Cipher, dst, src: []u8)", brief = "Encrypts one big-endian 8-byte block."}
	_docs_ir_arr_348[4] = docs_ir.Api_Item{name = "decrypt_block", sig = "decrypt_block :: proc(c: ^Cipher, dst, src: []u8)", brief = "Decrypts one big-endian 8-byte block."}
	_docs_ir_arr_352[0] = docs_ir.Api_Item{name = "derive_into", sig = "derive_into :: proc(out, passphrase, salt: []u8, rounds: u32) -> Error", brief = "Derives a key into caller storage without allocation."}
	_docs_ir_arr_352[1] = docs_ir.Api_Item{name = "derive", sig = "derive :: proc(passphrase, salt: []u8, rounds: u32, key_len: int, allocator := context.allocator) -> ([]u8, Error)", brief = "Allocates and returns a derived key."}
	_docs_ir_arr_356[0] = docs_ir.Api_Item{name = "keystore_encrypt", sig = "keystore_encrypt :: proc(secret: [32]u8, password: string, opts := KEYSTORE_DEFAULT, allocator := context.allocator) -> (string, Error)", brief = "Encrypts a secret into a Web3 v3 JSON keystore."}
	_docs_ir_arr_356[1] = docs_ir.Api_Item{name = "keystore_decrypt", sig = "keystore_decrypt :: proc(input, password: string, allocator := context.allocator) -> (result: [32]u8, err: Error)", brief = "Authenticates and decrypts a Web3 v3 JSON keystore."}
	_docs_ir_arr_356[2] = docs_ir.Api_Item{name = "seal", sig = "seal :: proc(secret: []u8, password: string, params: Params, allocator := context.allocator) -> ([]u8, Error)", brief = "Seals a secret into the binary Argon2id vault format."}
	_docs_ir_arr_356[3] = docs_ir.Api_Item{name = "open", sig = "open :: proc(blob: []u8, password: string, allocator := context.allocator) -> ([]u8, Error)", brief = "Authenticates and opens a binary vault blob."}
	_docs_ir_arr_356[4] = docs_ir.Api_Item{name = "save_file", sig = "save_file :: proc(path: string, blob: []u8) -> Error", brief = "Atomically writes a private vault file with sync and rename."}
	_docs_ir_arr_356[5] = docs_ir.Api_Item{name = "load_file", sig = "load_file :: proc(path: string, allocator := context.allocator) -> ([]u8, Error)", brief = "Reads a vault blob from disk."}
	_docs_ir_arr_357[0] = docs_ir.Package_Spec{import_path = "onaz:crypto/tls", name = "onaz_tls", path = "lib/crypto/tls", brief = "Pure-Odin, sans-I/O TLS 1.3 client core over core:crypto.", status = "stable", guide = "crypto", example = "import tls \"onaz:crypto/tls\"\n\nclient: tls.Client\ncfg := tls.Client_Config{server_name = \"example.com\"}\nif err := tls.client_init(&client, cfg); err != nil { return }\ndefer tls.client_reset(&client)\nsend_buf: [tls.MAX_CIPHERTEXT_RECORD]u8\nn, err := tls.client_start_handshake(&client, send_buf[:])\n_ = n; _ = err\n", wasm_safe = false, platforms = _docs_ir_arr_322[:], highlights = _docs_ir_arr_323[:], api = _docs_ir_arr_324[:]}
	_docs_ir_arr_357[1] = docs_ir.Package_Spec{import_path = "onaz:crypto/tls12", name = "tls12", path = "lib/crypto/tls12", brief = "Pure-Odin TLS 1.2 client for servers that refuse TLS 1.3, with optional session resumption cache.", status = "stable", guide = "crypto", example = "import \"onaz:crypto/tls12\"\nimport \"core:net\"\n\nsock: tls12.Socket\nif err := tls12.client_handshake(&sock, tcp, \"example.com\", nil, allocator); err != nil {\n    net.close(tcp)\n    return\n}\ndefer tls12.close(&sock)\nn, err := tls12.send(&sock, request_bytes)\n_ = n; _ = err\n", wasm_safe = false, platforms = _docs_ir_arr_325[:], highlights = _docs_ir_arr_326[:], api = _docs_ir_arr_327[:]}
	_docs_ir_arr_357[2] = docs_ir.Package_Spec{import_path = "onaz:crypto/secp256k1", name = "secp256k1", path = "lib/crypto/secp256k1", brief = "Odin binding over Bitcoin Core libsecp256k1 v0.8.0 for ECDSA, recovery, BIP-32 tweaks, and ECDH.", status = "stable", guide = "crypto", example = "import secp \"onaz:crypto/secp256k1\"\n\nctx, err := secp.context_create(true)\nif err != nil { return }\ndefer secp.context_destroy(&ctx)\nseckey, gerr := secp.secret_key_generate(&ctx)\nif gerr == nil {\n    // derive public key, sign or verify hashes\n    _ = seckey\n}\n", wasm_safe = true, platforms = _docs_ir_arr_328[:], highlights = _docs_ir_arr_329[:], api = _docs_ir_arr_330[:]}
	_docs_ir_arr_357[3] = docs_ir.Package_Spec{import_path = "onaz:crypto/bip39", name = "bip39", path = "lib/crypto/bip39", brief = "Pure-Odin BIP-39 English mnemonics and PBKDF2 seed derivation with Unicode NFKD normalization.", status = "stable", guide = "crypto", example = "import \"core:mem\"\nimport \"onaz:crypto/bip39\"\n\nmnemonic, err := bip39.generate(.W12, context.allocator)\nif err != nil { return }\nseed, seed_err := bip39.to_seed(mnemonic, \"TREZOR\")\nif seed_err == nil {\n    defer mem.zero_explicit(&seed, size_of(seed))\n}\n", wasm_safe = true, platforms = _docs_ir_arr_331[:], depends = _docs_ir_arr_332[:], highlights = _docs_ir_arr_333[:], api = _docs_ir_arr_334[:]}
	_docs_ir_arr_357[4] = docs_ir.Package_Spec{import_path = "onaz:crypto/bip32", name = "bip32", path = "lib/crypto/bip32", brief = "BIP-32 hierarchical deterministic keys with BIP-44 paths and Base58Check xprv/xpub serialization.", status = "stable", guide = "crypto", example = "import secp \"onaz:crypto/secp256k1\"\nimport bip32 \"onaz:crypto/bip32\"\n\nctx, _ := secp.context_create(false)\ndefer secp.context_destroy(&ctx)\nmaster, err := bip32.master_from_seed(&ctx, seed)\naccount, aerr := bip32.derive_path(&ctx, master, \"m/44'/60'/0'/0/0\")\nxpub := bip32.to_string(account)\n_ = err; _ = aerr; _ = xpub\n", wasm_safe = true, platforms = _docs_ir_arr_335[:], depends = _docs_ir_arr_336[:], highlights = _docs_ir_arr_337[:], api = _docs_ir_arr_338[:]}
	_docs_ir_arr_357[5] = docs_ir.Package_Spec{import_path = "onaz:crypto/slip10", name = "slip10", path = "lib/crypto/slip10", brief = "SLIP-0010 Ed25519 hierarchical deterministic key derivation for Solana and Sui accounts.", status = "stable", guide = "crypto", example = "import slip10 \"onaz:crypto/slip10\"\n\nmaster, err := slip10.master_from_seed(seed)\naccount, aerr := slip10.derive_path(seed, \"m/44'/501'/0'/0'\")\nsecret, pub, serr := slip10.solana_account(seed, 0)\n_ = master; _ = account; _ = secret; _ = pub\n_ = err; _ = aerr; _ = serr\n", wasm_safe = true, platforms = _docs_ir_arr_339[:], depends = _docs_ir_arr_340[:], highlights = _docs_ir_arr_341[:], api = _docs_ir_arr_342[:]}
	_docs_ir_arr_357[6] = docs_ir.Package_Spec{import_path = "onaz:crypto/ripemd160", name = "ripemd160", path = "lib/crypto/ripemd160", brief = "Pure-Odin RIPEMD-160 and HASH160 hash implementation with streaming context.", status = "stable", guide = "crypto", example = "import ripemd160 \"onaz:crypto/ripemd160\"\n\ndigest := ripemd160.hash(data)\nfp_hash := ripemd160.hash160(pubkey)\n_ = digest; _ = fp_hash\n", wasm_safe = true, platforms = _docs_ir_arr_343[:], highlights = _docs_ir_arr_344[:], api = _docs_ir_arr_345[:]}
	_docs_ir_arr_357[7] = docs_ir.Package_Spec{import_path = "onaz:crypto/blowfish", name = "blowfish", path = "lib/crypto/blowfish", brief = "Pure-Odin Blowfish and Eksblowfish cipher for bcrypt_pbkdf.", status = "stable", guide = "crypto", example = "import \"onaz:crypto/blowfish\"\n\ncipher: blowfish.Cipher\nkey := []u8{'s', 'e', 'c', 'r', 'e', 't'}\nerr := blowfish.init(&cipher, key)\n_ = err\n", wasm_safe = false, platforms = _docs_ir_arr_346[:], highlights = _docs_ir_arr_347[:], api = _docs_ir_arr_348[:]}
	_docs_ir_arr_357[8] = docs_ir.Package_Spec{import_path = "onaz:crypto/bcrypt_pbkdf", name = "bcrypt_pbkdf", path = "lib/crypto/bcrypt_pbkdf", brief = "Pure-Odin OpenSSH bcrypt_pbkdf key derivation built on Blowfish.", status = "stable", guide = "crypto", example = "import \"onaz:crypto/bcrypt_pbkdf\"\n\nkey: [32]u8\nerr := bcrypt_pbkdf.derive_into(key[:], passphrase, salt, rounds)\n_ = err\n", wasm_safe = false, platforms = _docs_ir_arr_349[:], depends = _docs_ir_arr_350[:], highlights = _docs_ir_arr_351[:], api = _docs_ir_arr_352[:]}
	_docs_ir_arr_357[9] = docs_ir.Package_Spec{import_path = "onaz:crypto/vault", name = "vault", path = "lib/crypto/vault", brief = "Encrypted key storage with Web3 Keystore v3 JSON and Argon2id + XChaCha20-Poly1305 binary vaults.", status = "stable", guide = "crypto", example = "import \"onaz:crypto/vault\"\n\n// Use KEYSTORE_DEFAULT for actual keys; erase secret and plaintext after use.\nencoded, err := vault.keystore_encrypt(secret, password)\nif err == nil {\n    defer delete(encoded)\n}\n", wasm_safe = true, platforms = _docs_ir_arr_353[:], depends = _docs_ir_arr_354[:], highlights = _docs_ir_arr_355[:], api = _docs_ir_arr_356[:]}
	_docs_ir_arr_361[0] = docs_ir.Api_Item{name = "parse", sig = "parse :: proc(src: string, opts := OPTS_DEFAULT, allocator := context.allocator) -> (Tree, Error)", brief = "Parses a whole YAML stream into a borrowed-source flat tree."}
	_docs_ir_arr_361[1] = docs_ir.Api_Item{name = "tree_destroy", sig = "tree_destroy :: proc(t: ^Tree)", brief = "Frees tree nodes, documents, tags, and filtered scalar storage."}
	_docs_ir_arr_361[2] = docs_ir.Api_Item{name = "doc_count", sig = "doc_count :: proc(t: ^Tree) -> int", brief = "Returns the number of documents in the stream."}
	_docs_ir_arr_361[3] = docs_ir.Api_Item{name = "doc_root", sig = "doc_root :: proc(t: ^Tree, i: int) -> Node_Id", brief = "Returns the root node id of document i."}
	_docs_ir_arr_361[4] = docs_ir.Api_Item{name = "scalar_kind", sig = "scalar_kind :: proc(t: ^Tree, id: Node_Id) -> Scalar_Kind", brief = "Resolves a scalar node under the Core Schema on demand."}
	_docs_ir_arr_361[5] = docs_ir.Api_Item{name = "emit", sig = "emit :: proc(t: ^Tree, opts := EMIT_DEFAULT, allocator := context.allocator) -> (string, bool)", brief = "Emits a tree as canonical or style-preserving YAML text."}
	_docs_ir_arr_361[6] = docs_ir.Api_Item{name = "marshal", sig = "marshal :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> ([]byte, Marshal_Error)", brief = "Serializes a Go-style Odin value to YAML bytes."}
	_docs_ir_arr_361[7] = docs_ir.Api_Item{name = "unmarshal", sig = "unmarshal :: proc(data: []byte, ptr: ^$T, opts := UNMARSHAL_DEFAULT, allocator := context.allocator) -> Unmarshal_Error", brief = "Decodes YAML bytes directly into a typed Odin value."}
	_docs_ir_arr_365[0] = docs_ir.Api_Item{name = "parse", sig = "parse :: proc(src: string, opts := Options{}, allocator := context.allocator) -> (Document, Status)", brief = "Parses TOML text into an arena-backed Document."}
	_docs_ir_arr_365[1] = docs_ir.Api_Item{name = "document_root", sig = "document_root :: proc(doc: ^Document) -> ^Node", brief = "Returns the root table node of a parsed document."}
	_docs_ir_arr_365[2] = docs_ir.Api_Item{name = "table_get", sig = "table_get :: proc(node: ^Node, key: string) -> ^Node", brief = "Looks up a child key in a table node."}
	_docs_ir_arr_365[3] = docs_ir.Api_Item{name = "emit", sig = "emit :: proc(doc: ^Document, allocator := context.allocator) -> (string, Status)", brief = "Emits a document as canonical TOML text."}
	_docs_ir_arr_365[4] = docs_ir.Api_Item{name = "emit_json", sig = "emit_json :: proc(doc: ^Document, allocator := context.allocator) -> (string, Status)", brief = "Emits a document as JSON text."}
	_docs_ir_arr_365[5] = docs_ir.Api_Item{name = "document_destroy", sig = "document_destroy :: proc(doc: ^Document)", brief = "Frees a parsed document and its arena storage."}
	_docs_ir_arr_365[6] = docs_ir.Api_Item{name = "marshal", sig = "marshal :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> ([]byte, Marshal_Error)", brief = "Serializes an Odin value to TOML bytes."}
	_docs_ir_arr_365[7] = docs_ir.Api_Item{name = "unmarshal", sig = "unmarshal :: proc(data: []byte, ptr: ^$T, opts := UNMARSHAL_DEFAULT, allocator := context.allocator) -> Unmarshal_Error", brief = "Decodes TOML bytes directly into a typed Odin value."}
	_docs_ir_arr_368[0] = docs_ir.Api_Item{name = "field_cache_init", sig = "field_cache_init :: proc(fc: ^Field_Cache, alloc: runtime.Allocator)", brief = "Initializes a reflection field metadata cache."}
	_docs_ir_arr_368[1] = docs_ir.Api_Item{name = "field_cache_destroy", sig = "field_cache_destroy :: proc(fc: ^Field_Cache)", brief = "Frees cached struct metadata."}
	_docs_ir_arr_368[2] = docs_ir.Api_Item{name = "parse_field_tag", sig = "parse_field_tag :: proc(raw_tag, key, default_name: string) -> (name: string, skip, omit_empty: bool)", brief = "Parses a struct tag such as toml or yaml into name, skip, and omit-empty flags."}
	_docs_ir_arr_368[3] = docs_ir.Api_Item{name = "unwrap_nullable", sig = "unwrap_nullable :: proc(v: any) -> (inner: any, is_null: bool)", brief = "Dereferences pointers and active union or Maybe variants."}
}

@(private)
_docs_ir_init_14 :: proc "contextless"() {
	_docs_ir_arr_368[4] = docs_ir.Api_Item{name = "read_any_int", sig = "read_any_int :: proc(ptr: rawptr, iti: ^runtime.Type_Info_Integer, size: int) -> (ival: i64, uval: u64, is_signed: bool, ok: bool)", brief = "Reads signed or unsigned integer values losslessly for narrowing."}
	_docs_ir_arr_368[5] = docs_ir.Api_Item{name = "collect_map_entries", sig = "collect_map_entries :: proc(raw_map: ^mem.Raw_Map, tmi: ^runtime.Type_Info_Map, sort_keys: bool, out: ^[dynamic]Map_KV) -> Map_Error", brief = "Extracts typed map entries for deterministic encoding."}
	_docs_ir_arr_372[0] = docs_ir.Api_Item{name = "encoder_init", sig = "encoder_init :: proc(e: ^Encoder, cap_hint: int = 0, allocator := context.allocator) -> Error", brief = "Initializes a wire-format encoder buffer."}
	_docs_ir_arr_372[1] = docs_ir.Api_Item{name = "put_tag", sig = "put_tag :: proc(e: ^Encoder, field: u32, wire: Wire_Type) -> Error", brief = "Writes and validates a field tag."}
	_docs_ir_arr_372[2] = docs_ir.Api_Item{name = "put_varint", sig = "put_varint :: proc(e: ^Encoder, v: u64) -> Error", brief = "Writes a bare unsigned varint."}
	_docs_ir_arr_372[3] = docs_ir.Api_Item{name = "decoder_init", sig = "decoder_init :: proc(data: []u8) -> Decoder", brief = "Initializes a decoder over wire bytes."}
	_docs_ir_arr_372[4] = docs_ir.Api_Item{name = "next_field", sig = "next_field :: proc(d: ^Decoder) -> (field: u32, wire: Wire_Type, ok: bool, err: Error)", brief = "Reads the next tag and leaves the decoder ready for its value."}
	_docs_ir_arr_372[5] = docs_ir.Api_Item{name = "get_uint64", sig = "get_uint64 :: proc(d: ^Decoder) -> (u64, Error)", brief = "Reads the current field as a uint64 varint."}
	_docs_ir_arr_372[6] = docs_ir.Api_Item{name = "marshal", sig = "marshal :: proc(v: any, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes a tagged Odin struct to protobuf bytes."}
	_docs_ir_arr_372[7] = docs_ir.Api_Item{name = "unmarshal", sig = "unmarshal :: proc(data: []u8, target: any, allocator := context.allocator) -> Error", brief = "Decodes protobuf bytes into a target struct."}
	_docs_ir_arr_372[8] = docs_ir.Api_Item{name = "validate", sig = "validate :: proc(data: []u8) -> Error", brief = "Validates every tag, wire type, length, and varint in a message."}
	_docs_ir_arr_375[0] = docs_ir.Api_Item{name = "encoder_init", sig = "encoder_init :: proc(e: ^Encoder, cap_hint: int = 0, allocator := context.allocator) -> Error", brief = "Initializes an RLP encoder buffer."}
	_docs_ir_arr_375[1] = docs_ir.Api_Item{name = "encoder_destroy", sig = "encoder_destroy :: proc(e: ^Encoder)", brief = "Frees an encoder buffer."}
	_docs_ir_arr_375[2] = docs_ir.Api_Item{name = "encoder_bytes", sig = "encoder_bytes :: proc(e: ^Encoder) -> []u8", brief = "Returns the encoded bytes borrowed from the encoder."}
	_docs_ir_arr_375[3] = docs_ir.Api_Item{name = "list_begin", sig = "list_begin :: proc(e: ^Encoder) -> int", brief = "Marks the start of a list payload and returns its position."}
	_docs_ir_arr_375[4] = docs_ir.Api_Item{name = "list_end", sig = "list_end :: proc(e: ^Encoder, mark: int) -> Error", brief = "Closes a list opened at mark and writes its canonical prefix."}
	_docs_ir_arr_375[5] = docs_ir.Api_Item{name = "encode_bytes", sig = "encode_bytes :: proc(e: ^Encoder, data: []u8) -> Error", brief = "Encodes a byte string."}
	_docs_ir_arr_375[6] = docs_ir.Api_Item{name = "decoder_init", sig = "decoder_init :: proc(data: []u8) -> Decoder", brief = "Initializes a borrowed-cursor decoder."}
	_docs_ir_arr_375[7] = docs_ir.Api_Item{name = "decode_header", sig = "decode_header :: proc(d: ^Decoder) -> (Header, Error)", brief = "Reads and validates one canonical RLP prefix."}
	_docs_ir_arr_375[8] = docs_ir.Api_Item{name = "decode_bytes", sig = "decode_bytes :: proc(d: ^Decoder) -> ([]u8, Error)", brief = "Decodes a byte string as a zero-copy view."}
	_docs_ir_arr_375[9] = docs_ir.Api_Item{name = "decode_list", sig = "decode_list :: proc(d: ^Decoder) -> (Decoder, Error)", brief = "Returns a bounded child decoder over a list payload."}
	_docs_ir_arr_375[10] = docs_ir.Api_Item{name = "validate", sig = "validate :: proc(data: []u8) -> Error", brief = "Validates a whole RLP payload as exactly one canonical item."}
	_docs_ir_arr_378[0] = docs_ir.Api_Item{name = "encode", sig = "encode :: proc(data: []u8, allocator := context.allocator) -> string", brief = "Encodes bytes to Base58, returning an owned string."}
	_docs_ir_arr_378[1] = docs_ir.Api_Item{name = "decode", sig = "decode :: proc(s: string, allocator := context.allocator) -> ([]u8, Error)", brief = "Decodes Base58 text into owned bytes."}
	_docs_ir_arr_378[2] = docs_ir.Api_Item{name = "check_encode", sig = "check_encode :: proc(payload: []u8, allocator := context.allocator) -> string", brief = "Appends the 4-byte double-SHA256 checksum and Base58-encodes the payload."}
	_docs_ir_arr_378[3] = docs_ir.Api_Item{name = "check_decode", sig = "check_decode :: proc(s: string, allocator := context.allocator) -> ([]u8, Error)", brief = "Decodes Base58Check and verifies its checksum."}
	_docs_ir_arr_378[4] = docs_ir.Api_Item{name = "encode_into", sig = "encode_into :: proc(dst: []u8, data: []u8) -> (n: int, err: Error)", brief = "Encodes bytes into a caller buffer."}
	_docs_ir_arr_378[5] = docs_ir.Api_Item{name = "decode_into", sig = "decode_into :: proc(dst: []u8, s: string) -> (n: int, err: Error)", brief = "Decodes Base58 into a caller buffer."}
	_docs_ir_arr_381[0] = docs_ir.Api_Item{name = "marshal", sig = "marshal :: proc(v: any, allocator := context.allocator) -> ([]u8, Error)", brief = "Serializes an Odin value to canonical BCS bytes."}
	_docs_ir_arr_381[1] = docs_ir.Api_Item{name = "unmarshal", sig = "unmarshal :: proc(data: []u8, ptr: ^$T, allocator := context.allocator) -> Error", brief = "Decodes canonical BCS bytes into a typed Odin value."}
	_docs_ir_arr_381[2] = docs_ir.Api_Item{name = "encoder_init", sig = "encoder_init :: proc(e: ^Encoder, cap_hint: int = 0, allocator := context.allocator) -> Error", brief = "Initializes a low-level BCS encoder."}
	_docs_ir_arr_381[3] = docs_ir.Api_Item{name = "encoder_bytes", sig = "encoder_bytes :: proc(e: ^Encoder) -> []u8", brief = "Returns encoded bytes borrowed from the encoder."}
	_docs_ir_arr_381[4] = docs_ir.Api_Item{name = "put_u64", sig = "put_u64 :: proc(e: ^Encoder, v: u64) -> Error", brief = "Writes a little-endian u64."}
	_docs_ir_arr_381[5] = docs_ir.Api_Item{name = "put_string", sig = "put_string :: proc(e: ^Encoder, s: string) -> Error", brief = "Writes a UTF-8 validated, ULEB128 length-prefixed string."}
	_docs_ir_arr_381[6] = docs_ir.Api_Item{name = "decoder_init", sig = "decoder_init :: proc(data: []u8) -> Decoder", brief = "Initializes a BCS decoder over bytes."}
	_docs_ir_arr_381[7] = docs_ir.Api_Item{name = "get_u64", sig = "get_u64 :: proc(d: ^Decoder) -> (u64, Error)", brief = "Reads a little-endian u64."}
	_docs_ir_arr_381[8] = docs_ir.Api_Item{name = "get_string", sig = "get_string :: proc(d: ^Decoder) -> (string, Error)", brief = "Reads a length-prefixed UTF-8 string."}
	_docs_ir_arr_384[0] = docs_ir.Api_Item{name = "decompress", sig = "decompress :: proc(src: []u8, allocator := context.allocator, max_window_size := DEFAULT_MAX_WINDOW_SIZE) -> ([]u8, Error)", brief = "Decodes Zstandard frames into one owned byte slice."}
	_docs_ir_arr_384[1] = docs_ir.Api_Item{name = "compress", sig = "compress :: proc(src: []u8, level := DEFAULT_LEVEL, checksum := false, allocator := context.allocator) -> ([]u8, Error)", brief = "Compresses bytes into a Zstandard frame."}
	_docs_ir_arr_384[2] = docs_ir.Api_Item{name = "compress_bound", sig = "compress_bound :: proc(src_len: int) -> int", brief = "Returns a safe upper bound for compressed output size."}
	_docs_ir_arr_384[3] = docs_ir.Api_Item{name = "decoder_init", sig = "decoder_init :: proc(d: ^Decoder, cfg := Decoder_Config{}, allocator := context.allocator)", brief = "Initializes a reusable low-level decoder."}
	_docs_ir_arr_384[4] = docs_ir.Api_Item{name = "decoder_destroy", sig = "decoder_destroy :: proc(d: ^Decoder)", brief = "Frees a decoder's owned state."}
	_docs_ir_arr_384[5] = docs_ir.Api_Item{name = "decompress_into", sig = "decompress_into :: proc(d: ^Decoder, dst, src: []u8) -> (written: int, err: Error)", brief = "Decodes frames into a caller-owned destination buffer."}
	_docs_ir_arr_384[6] = docs_ir.Api_Item{name = "encoder_init", sig = "encoder_init :: proc(e: ^Encoder, cfg := Encoder_Config{}, allocator := context.allocator) -> Error", brief = "Initializes a reusable low-level encoder."}
	_docs_ir_arr_384[7] = docs_ir.Api_Item{name = "compress_into", sig = "compress_into :: proc(e: ^Encoder, dst, src: []u8) -> (written: int, err: Error)", brief = "Compresses bytes into a caller-owned destination buffer."}
	_docs_ir_arr_384[8] = docs_ir.Api_Item{name = "frame_content_size", sig = "frame_content_size :: proc(src: []u8) -> (size: u64, known: bool, err: Error)", brief = "Reads the Frame_Content_Size from the first frame header."}
	_docs_ir_arr_388[0] = docs_ir.Api_Item{name = "field", sig = "field :: proc { field_str, field_bool, field_int, field_uint, field_float, field_slice_*, field_dyn_*, field_fixed_* }", brief = "Binds a key name and target pointer to an inline Valibot-style pipe checked at compile time."}
	_docs_ir_arr_388[1] = docs_ir.Api_Item{name = "object", sig = "object :: proc(name: string, children: []Field, steps: ..Object_Step) -> Field", brief = "Declares a nested object schema with child fields and object-level rules."}
}

@(private)
_docs_ir_init_15 :: proc "contextless"() {
	_docs_ir_arr_388[2] = docs_ir.Api_Item{name = "array_of", sig = "array_of :: proc { array_of_slice, array_of_dyn }", brief = "Binds a struct slice or dynamic array using a per-item field binding procedure."}
	_docs_ir_arr_388[3] = docs_ir.Api_Item{name = "parse_json_into", sig = "parse_json_into :: proc(src: []u8, fields: []Field, issues_buf: []Issue, scratch: []u8 = nil, opts: Options = {}) -> Report", brief = "Parses, transforms, and validates JSON in a single streaming pass with zero heap allocations."}
	_docs_ir_arr_388[4] = docs_ir.Api_Item{name = "parse_json", sig = "parse_json :: proc(src: []u8, fields: []Field, opts: Options = {}, allocator := context.allocator) -> Report", brief = "Parses, transforms, and validates JSON in one pass with allocator-owned issues and slices."}
	_docs_ir_arr_388[5] = docs_ir.Api_Item{name = "validate_json_into", sig = "validate_json_into :: proc(src: []u8, rules: []Rule, issues_buf: []Issue, scratch: []u8 = nil, opts: Options = {}) -> Report", brief = "Validates raw JSON against targetless pure-data rules with zero heap allocations."}
	_docs_ir_arr_388[6] = docs_ir.Api_Item{name = "validate_into", sig = "validate_into :: proc(fields: []Field, issues_buf: []Issue, scratch: []u8 = nil, opts: Options = {}) -> Report", brief = "Validates already-populated bound structs in memory with zero heap allocations."}
	_docs_ir_arr_388[7] = docs_ir.Api_Item{name = "parse_kv_into", sig = "parse_kv_into :: proc(pairs: []Pair, fields: []Field, issues_buf: []Issue, scratch: []u8 = nil, opts: Options = {}) -> Report", brief = "Parses and validates key-value pairs (query, form, headers) with zero heap allocations."}
	_docs_ir_arr_388[8] = docs_ir.Api_Item{name = "pool_init", sig = "pool_init :: proc(p: ^Pool, cfg: Pool_Config = {}, allocator := context.allocator) -> bool", brief = "Initializes a reusable native OS-thread pool for threshold-gated multicore batches."}
	_docs_ir_arr_388[9] = docs_ir.Api_Item{name = "parse_ndjson_batch", sig = "parse_ndjson_batch :: proc(pool: ^Pool, src: []u8, out: []$T, bind: proc(item: ^T, buf: []Field) -> []Field, opts: Options = {}, allocator := context.allocator) -> (int, Batch_Report)", brief = "Parses and validates NDJSON records across single-core or OS-thread shards based on batch size."}
	_docs_ir_arr_388[10] = docs_ir.Api_Item{name = "validate_batch", sig = "validate_batch :: proc(pool: ^Pool, items: []$T, bind: proc(item: ^T, buf: []Field) -> []Field, opts: Options = {}, allocator := context.allocator) -> Batch_Report", brief = "Validates a slice of structs with automatic single-core fallback below pool thresholds."}
	_docs_ir_arr_388[11] = docs_ir.Api_Item{name = "report_destroy", sig = "report_destroy :: proc(r: ^Report)", brief = "Frees allocator-owned issues and strings stored in a Report."}
	_docs_ir_arr_389[0] = docs_ir.Package_Spec{import_path = "onaz:encoding/yaml", name = "yaml", path = "lib/encoding/yaml", brief = "Pure-Odin YAML 1.2 Core Schema parser, flat DOM, emitter, event formatter, JSON converter, and marshal/unmarshal.", status = "stable", guide = "encoding", example = "import yaml \"onaz:encoding/yaml\"\n\ntree, err := yaml.parse(src, yaml.OPTS_DEFAULT, allocator)\ndefer yaml.tree_destroy(&tree)\nif err.code != nil {\n    // err.line, err.col, err.offset, err.code, err.msg\n}\ntext, ok := yaml.emit(&tree, yaml.EMIT_DEFAULT, allocator)\ndefer delete(text)\n_ = ok\n", wasm_safe = true, platforms = _docs_ir_arr_358[:], depends = _docs_ir_arr_359[:], highlights = _docs_ir_arr_360[:], api = _docs_ir_arr_361[:]}
	_docs_ir_arr_389[1] = docs_ir.Package_Spec{import_path = "onaz:encoding/toml", name = "toml", path = "lib/encoding/toml", brief = "Pure-Odin TOML 1.1 parser, arena-backed DOM, emitters, Builder, and format-preserving scalar editor.", status = "stable", guide = "encoding", example = "import toml \"onaz:encoding/toml\"\n\ndoc, status := toml.parse(cfg_src, toml.Options{}, allocator)\nif status != nil { return }\ndefer toml.document_destroy(&doc)\nroot := toml.document_root(&doc)\nmirrors := toml.table_get(root, \"mirrors\")\n_ = mirrors\n", wasm_safe = true, platforms = _docs_ir_arr_362[:], depends = _docs_ir_arr_363[:], highlights = _docs_ir_arr_364[:], api = _docs_ir_arr_365[:]}
	_docs_ir_arr_389[2] = docs_ir.Package_Spec{import_path = "onaz:encoding/codec", name = "codec", path = "lib/encoding/codec", brief = "Shared reflection, struct-tag, nullable, numeric, map-entry, hook, and error-path helpers for format codecs.", status = "stable", guide = "encoding", example = "import \"onaz:encoding/codec\"\n\nfc: codec.Field_Cache\ncodec.field_cache_init(&fc, context.allocator)\ndefer codec.field_cache_destroy(&fc)\nname, skip, omit := codec.parse_field_tag(`toml:\"host,omitempty\"`, \"toml\", \"host\")\n_, _, _ = name, skip, omit\n", wasm_safe = true, platforms = _docs_ir_arr_366[:], highlights = _docs_ir_arr_367[:], api = _docs_ir_arr_368[:]}
	_docs_ir_arr_389[3] = docs_ir.Package_Spec{import_path = "onaz:encoding/protobuf", name = "protobuf", path = "lib/encoding/protobuf", brief = "Pure-Odin Protocol Buffers proto3 wire-format codec with low-level and reflection tiers.", status = "stable", guide = "encoding", example = "import pb \"onaz:encoding/protobuf\"\n\ne: pb.Encoder\nif err := pb.encoder_init(&e); err != nil { return }\ndefer pb.encoder_destroy(&e)\n_ = pb.put_tag(&e, 1, .Varint)\n_ = pb.put_varint(&e, 42)\n", wasm_safe = true, platforms = _docs_ir_arr_369[:], depends = _docs_ir_arr_370[:], highlights = _docs_ir_arr_371[:], api = _docs_ir_arr_372[:]}
	_docs_ir_arr_389[4] = docs_ir.Package_Spec{import_path = "onaz:encoding/rlp", name = "rlp", path = "lib/encoding/rlp", brief = "Fast zero-dependency Ethereum RLP encoder and strict canonical decoder.", status = "stable", guide = "encoding", example = "import \"onaz:encoding/rlp\"\n\ne: rlp.Encoder\nif err := rlp.encoder_init(&e, 128); err != nil { return }\ndefer rlp.encoder_destroy(&e)\nmark := rlp.list_begin(&e)\n_ = rlp.encode_string(&e, \"cat\")\n_ = rlp.encode_string(&e, \"dog\")\nrlp.list_end(&e, mark)\nd := rlp.decoder_init(rlp.encoder_bytes(&e))\nchild, err := rlp.decode_list(&d)\nif err == nil {\n    cat, _ := rlp.decode_string(&child)\n    _ = cat\n}\n", wasm_safe = true, platforms = _docs_ir_arr_373[:], highlights = _docs_ir_arr_374[:], api = _docs_ir_arr_375[:]}
	_docs_ir_arr_389[5] = docs_ir.Package_Spec{import_path = "onaz:encoding/base58", name = "base58", path = "lib/encoding/base58", brief = "Pure-Odin Bitcoin-alphabet Base58 and Base58Check codec with allocation-free buffer variants.", status = "stable", guide = "encoding", example = "import \"onaz:encoding/base58\"\n\nencoded := base58.encode(transmute([]u8)string(\"hello world\"))\ndefer delete(encoded)\ndecoded, err := base58.decode(encoded)\nif err == nil { defer delete(decoded) }\n", wasm_safe = true, platforms = _docs_ir_arr_376[:], highlights = _docs_ir_arr_377[:], api = _docs_ir_arr_378[:]}
	_docs_ir_arr_389[6] = docs_ir.Package_Spec{import_path = "onaz:encoding/bcs", name = "bcs", path = "lib/encoding/bcs", brief = "Pure-Odin Binary Canonical Serialization codec for Sui and Aptos.", status = "stable", guide = "encoding", example = "import \"onaz:encoding/bcs\"\n\nValue :: struct {\n    urgent: bool,\n    amount: u64,\n    memo:   string,\n    parent: Maybe(u64),\n}\n\nv := Value{true, 0x1234, \"sui\", u64(7)}\ndata, err := bcs.marshal(v)\ndefer delete(data)\nvar got: Value\nuerr := bcs.unmarshal(data, &got)\nif uerr == nil { defer delete(got.memo) }\n", wasm_safe = true, platforms = _docs_ir_arr_379[:], highlights = _docs_ir_arr_380[:], api = _docs_ir_arr_381[:]}
	_docs_ir_arr_389[7] = docs_ir.Package_Spec{import_path = "onaz:compress/zstd", name = "zstd", path = "lib/compress/zstd", brief = "Pure-Odin Zstandard RFC 8878 decoder and encoder with streaming and dictionary support.", status = "stable", guide = "encoding", example = "import \"onaz:compress/zstd\"\n\ndata, err := zstd.decompress(compressed, context.allocator)\nif err != nil {\n    // handle error\n}\ndefer delete(data, context.allocator)\npacked, cerr := zstd.compress(text, zstd.DEFAULT_LEVEL)\nif cerr == nil { defer delete(packed) }\n", wasm_safe = false, platforms = _docs_ir_arr_382[:], highlights = _docs_ir_arr_383[:], api = _docs_ir_arr_384[:]}
	_docs_ir_arr_389[8] = docs_ir.Package_Spec{import_path = "onaz:valo", name = "valo", path = "lib/valo", brief = "Zero-reflection Valibot-style pipe validation, single-pass streaming JSON/KV parsing, and OS-thread multicore batch validation.", status = "stable", guide = "encoding", example = "import v \"onaz:valo\"\n\nUser :: struct {\n    email: string,\n    age:   i32,\n}\n\nu: User\nrules := [?]v.Field{\n    v.field(\"email\", &u.email, .Required, .Trim, .Lower, .Email, v.max(254)),\n    v.field(\"age\",   &u.age,   .Required, v.range(18, 120, \"must be 18..120\")),\n}\nissues: [8]v.Issue\nscratch: [256]u8\nr := v.parse_json_string_into(`{\"email\":\" Ada@Example.com \",\"age\":30}`, rules[:], issues[:], scratch[:])\n_ = r\n", wasm_safe = true, platforms = _docs_ir_arr_385[:], depends = _docs_ir_arr_386[:], highlights = _docs_ir_arr_387[:], api = _docs_ir_arr_388[:]}
	_docs_ir_arr_392[0] = docs_ir.Api_Item{name = "keccak256", sig = "keccak256 :: proc(data: []u8) -> Hash", brief = "Computes Ethereum Keccak-256 over one byte slice."}
	_docs_ir_arr_392[1] = docs_ir.Api_Item{name = "keccak256_multi", sig = "keccak256_multi :: proc(parts: ..[]u8) -> Hash", brief = "Hashes multiple slices in sequence without joining."}
	_docs_ir_arr_392[2] = docs_ir.Api_Item{name = "u256_from_u64", sig = "u256_from_u64 :: proc(v: u64) -> U256", brief = "Constructs a U256 from a u64."}
	_docs_ir_arr_392[3] = docs_ir.Api_Item{name = "parse_units", sig = "parse_units :: proc(s: string, decimals: u8) -> (U256, Error)", brief = "Parses a decimal amount at a given unit scale."}
	_docs_ir_arr_392[4] = docs_ir.Api_Item{name = "format_units", sig = "format_units :: proc(v: U256, decimals: u8, allocator := context.allocator) -> string", brief = "Formats a U256 at a given unit scale."}
	_docs_ir_arr_392[5] = docs_ir.Api_Item{name = "address_from_uncompressed_pubkey", sig = "address_from_uncompressed_pubkey :: proc(pub64: [64]u8) -> Address", brief = "Derives an address from a 64-byte uncompressed public key."}
	_docs_ir_arr_392[6] = docs_ir.Api_Item{name = "address_to_checksum", sig = "address_to_checksum :: proc(addr: Address, allocator := context.allocator) -> string", brief = "Formats an address with the EIP-55 checksum."}
	_docs_ir_arr_396[0] = docs_ir.Api_Item{name = "tx_encode_unsigned", sig = "tx_encode_unsigned :: proc(t: Tx, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes the exact unsigned signing preimage."}
	_docs_ir_arr_396[1] = docs_ir.Api_Item{name = "tx_signing_hash", sig = "tx_signing_hash :: proc(t: Tx, allocator := context.allocator) -> (types.Hash, Error)", brief = "Computes keccak256 of the unsigned signing preimage."}
	_docs_ir_arr_396[2] = docs_ir.Api_Item{name = "signed_tx_encode", sig = "signed_tx_encode :: proc(stx: Signed_Tx, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes a signed transaction to raw EIP-2718 bytes."}
	_docs_ir_arr_396[3] = docs_ir.Api_Item{name = "signed_tx_decode", sig = "signed_tx_decode :: proc(raw: []u8, allocator := context.allocator) -> (Signed_Tx, Error)", brief = "Decodes a raw signed transaction by envelope type."}
	_docs_ir_arr_396[4] = docs_ir.Api_Item{name = "tx_sign", sig = "tx_sign :: proc(ctx: ^secp256k1.Context, t: Tx, seckey: secp256k1.Secret_Key, allocator := context.allocator) -> (Signed_Tx, Error)", brief = "Signs a transaction with a local secp256k1 secret key."}
	_docs_ir_arr_396[5] = docs_ir.Api_Item{name = "signed_tx_recover_sender", sig = "signed_tx_recover_sender :: proc(ctx: ^secp256k1.Context, stx: Signed_Tx, allocator := context.allocator, enforce_low_s := true) -> (types.Address, Error)", brief = "Recovers the sender address from a signed transaction."}
	_docs_ir_arr_396[6] = docs_ir.Api_Item{name = "signed_tx_destroy", sig = "signed_tx_destroy :: proc(stx: ^Signed_Tx, allocator := context.allocator)", brief = "Releases owned slices in a decoded signed transaction."}
	_docs_ir_arr_400[0] = docs_ir.Api_Item{name = "parse_type", sig = "parse_type :: proc(sig: string, allocator := context.allocator) -> (Abi_Type, Error)", brief = "Parses a Solidity ABI type signature including arrays and tuples."}
	_docs_ir_arr_400[1] = docs_ir.Api_Item{name = "function_selector", sig = "function_selector :: proc(signature: string) -> [4]u8", brief = "Computes the first four bytes of keccak256 of a function signature."}
	_docs_ir_arr_400[2] = docs_ir.Api_Item{name = "encode_params", sig = "encode_params :: proc(param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error)", brief = "ABI-encodes a tuple of parameter values."}
	_docs_ir_arr_400[3] = docs_ir.Api_Item{name = "encode_call", sig = "encode_call :: proc(signature: string, param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes calldata with the 4-byte selector and parameters."}
	_docs_ir_arr_400[4] = docs_ir.Api_Item{name = "decode_call", sig = "decode_call :: proc(selector: [4]u8, param_types: []Abi_Type, calldata: []u8, allocator := context.allocator) -> ([]Abi_Value, Error)", brief = "Strictly decodes calldata and verifies its selector."}
	_docs_ir_arr_400[5] = docs_ir.Api_Item{name = "decode_event_log", sig = "decode_event_log :: proc(ev: Abi_Event, topics: []types.Hash, data: []u8, allocator := context.allocator) -> ([]Abi_Value, Error)", brief = "Decodes indexed and data fields of an event log."}
	_docs_ir_arr_400[6] = docs_ir.Api_Item{name = "decode_revert", sig = "decode_revert :: proc(data: []u8, allocator := context.allocator) -> (Decoded_Revert, Error)", brief = "Decodes empty, Error(string), Panic(uint256), and custom reverts."}
	_docs_ir_arr_400[7] = docs_ir.Api_Item{name = "parse_json_abi", sig = "parse_json_abi :: proc(json_bytes: []u8, allocator := context.allocator) -> (Contract_Abi, Error)", brief = "Parses a standard Solidity JSON ABI."}
	_docs_ir_arr_404[0] = docs_ir.Api_Item{name = "personal_sign_hash", sig = "personal_sign_hash :: proc(message: []u8) -> types.Hash", brief = "Computes the EIP-191 personal_sign hash."}
	_docs_ir_arr_404[1] = docs_ir.Api_Item{name = "eip191_validator_hash", sig = "eip191_validator_hash :: proc(validator: types.Address, data: []u8) -> types.Hash", brief = "Computes the EIP-191 validator-data hash."}
	_docs_ir_arr_404[2] = docs_ir.Api_Item{name = "hash_struct", sig = "hash_struct :: proc(defs: []Struct_Def, primary_type: string, data: Val_Struct, allocator := context.allocator) -> (types.Hash, Error)", brief = "Computes the EIP-712 struct hash."}
	_docs_ir_arr_404[3] = docs_ir.Api_Item{name = "domain_separator", sig = "domain_separator :: proc(domain: Domain, allocator := context.allocator) -> (types.Hash, Error)", brief = "Computes the EIP-712 domain separator for set fields."}
	_docs_ir_arr_404[4] = docs_ir.Api_Item{name = "parse_typed_data_json", sig = "parse_typed_data_json :: proc(json_bytes: []u8, allocator := context.allocator) -> (Typed_Data, Error)", brief = "Parses an eth_signTypedData_v4 JSON payload."}
	_docs_ir_arr_404[5] = docs_ir.Api_Item{name = "typed_data_signing_hash", sig = "typed_data_signing_hash :: proc(td: Typed_Data, allocator := context.allocator) -> (types.Hash, Error)", brief = "Computes the EIP-712 signing hash from parsed typed data."}
	_docs_ir_arr_404[6] = docs_ir.Api_Item{name = "typed_data_destroy", sig = "typed_data_destroy :: proc(td: ^Typed_Data, allocator := context.allocator)", brief = "Frees a parsed Typed_Data tree."}
}

@(private)
_docs_ir_init_16 :: proc "contextless"() {
	_docs_ir_arr_408[0] = docs_ir.Api_Item{name = "from_secret", sig = "from_secret :: proc(secret: [32]u8) -> (Local_Signer, Error)", brief = "Creates a local signer from a 32-byte secret key."}
	_docs_ir_arr_408[1] = docs_ir.Api_Item{name = "from_hex", sig = "from_hex :: proc(hex: string) -> (Local_Signer, Error)", brief = "Creates a local signer from a hex secret key."}
	_docs_ir_arr_408[2] = docs_ir.Api_Item{name = "from_mnemonic", sig = "from_mnemonic :: proc(phrase, passphrase: string, index: u32 = 0) -> (Hd_Signer, Error)", brief = "Creates an HD signer from an ASCII BIP-39 mnemonic."}
	_docs_ir_arr_408[3] = docs_ir.Api_Item{name = "hd_account", sig = "hd_account :: proc(s: ^Hd_Signer, index: u32) -> (Local_Signer, Error)", brief = "Derives a separately owned account signer at m/44'/60'/0'/0/index."}
	_docs_ir_arr_408[4] = docs_ir.Api_Item{name = "signer_sign_message", sig = "signer_sign_message :: proc(s: ^Signer, msg: []u8) -> (types.Signature, Error)", brief = "Signs an EIP-191 personal message."}
	_docs_ir_arr_408[5] = docs_ir.Api_Item{name = "signer_sign_tx", sig = "signer_sign_tx :: proc(s: ^Signer, transaction: tx.Tx, allocator := context.allocator) -> (tx.Signed_Tx, Error)", brief = "Signs an EVM transaction through the signer union."}
	_docs_ir_arr_408[6] = docs_ir.Api_Item{name = "signer_address", sig = "signer_address :: proc(s: ^Signer) -> types.Address", brief = "Returns the signer's Ethereum address."}
	_docs_ir_arr_408[7] = docs_ir.Api_Item{name = "signer_destroy", sig = "signer_destroy :: proc(s: ^Signer)", brief = "Wipes secret storage and releases the signer."}
	_docs_ir_arr_412[0] = docs_ir.Api_Item{name = "normalize", sig = "normalize :: proc(name: string, allocator := context.allocator) -> (string, Error)", brief = "Normalizes an ENS name according to ENSIP-15."}
	_docs_ir_arr_412[1] = docs_ir.Api_Item{name = "beautify", sig = "beautify :: proc(name: string, allocator := context.allocator) -> (string, Error)", brief = "Normalizes and applies confusable beautification."}
	_docs_ir_arr_412[2] = docs_ir.Api_Item{name = "namehash", sig = "namehash :: proc(name: string) -> (types.Hash, Error)", brief = "Computes the EIP-137 namehash of a name."}
	_docs_ir_arr_412[3] = docs_ir.Api_Item{name = "labelhash", sig = "labelhash :: proc(label: string) -> (types.Hash, Error)", brief = "Computes the EIP-137 labelhash."}
	_docs_ir_arr_412[4] = docs_ir.Api_Item{name = "dns_encode", sig = "dns_encode :: proc(name: string, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes a name in ENSIP-10 DNS wire format."}
	_docs_ir_arr_412[5] = docs_ir.Api_Item{name = "resolve_address", sig = "resolve_address :: proc(c: ^client.Client, name: string, universal_resolver := UNIVERSAL_RESOLVER_ADDRESS, block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest, allocator := context.allocator) -> (types.Address, Error)", brief = "Resolves a forward address through the Universal Resolver."}
	_docs_ir_arr_412[6] = docs_ir.Api_Item{name = "lookup_address", sig = "lookup_address :: proc(c: ^client.Client, addr: types.Address, universal_resolver := UNIVERSAL_RESOLVER_ADDRESS, block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest, allocator := context.allocator) -> (string, Error)", brief = "Performs reverse resolution for an address."}
	_docs_ir_arr_416[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(transport: Transport, allocator := context.allocator) -> Client", brief = "Creates a client over a transport."}
	_docs_ir_arr_416[1] = docs_ir.Api_Item{name = "client_destroy", sig = "client_destroy :: proc(c: ^Client)", brief = "Frees client and transport state."}
	_docs_ir_arr_416[2] = docs_ir.Api_Item{name = "chain_id", sig = "chain_id :: proc(c: ^Client, allocator := context.allocator) -> (u64, Error)", brief = "Fetches eth_chainId."}
	_docs_ir_arr_416[3] = docs_ir.Api_Item{name = "get_balance", sig = "get_balance :: proc(c: ^Client, addr: types.Address, block: Block_Tag, allocator := context.allocator) -> (types.U256, Error)", brief = "Fetches an account balance at a block tag."}
	_docs_ir_arr_416[4] = docs_ir.Api_Item{name = "call", sig = "call :: proc(c: ^Client, req: Call_Request, block: Block_Tag, allocator := context.allocator) -> ([]u8, Error)", brief = "Performs eth_call and returns owned return bytes."}
	_docs_ir_arr_416[5] = docs_ir.Api_Item{name = "send_raw_transaction", sig = "send_raw_transaction :: proc(c: ^Client, raw_tx: []u8, allocator := context.allocator) -> (types.Hash, Error)", brief = "Broadcasts a signed raw transaction and returns its hash."}
	_docs_ir_arr_416[6] = docs_ir.Api_Item{name = "get_transaction_receipt", sig = "get_transaction_receipt :: proc(c: ^Client, hash: types.Hash, allocator := context.allocator) -> (Maybe(Receipt), Error)", brief = "Fetches a transaction receipt if mined."}
	_docs_ir_arr_416[7] = docs_ir.Api_Item{name = "ws_transport_init", sig = "ws_transport_init :: proc(url: string, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport", brief = "Creates a WebSocket transport for subscriptions."}
	_docs_ir_arr_420[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(rpc_client: rpc.Client, sign_signer: Maybe(signer.Signer) = nil, allocator := context.allocator) -> Client", brief = "Creates a high-level client from RPC transport and optional signer."}
	_docs_ir_arr_420[1] = docs_ir.Api_Item{name = "client_destroy", sig = "client_destroy :: proc(c: ^Client)", brief = "Frees client state and owned caches."}
	_docs_ir_arr_420[2] = docs_ir.Api_Item{name = "fill_tx", sig = "fill_tx :: proc(c: ^Client, req: Tx_Request, allocator := context.allocator) -> (tx.Tx, Error)", brief = "Fills chain id, nonce, gas, fees, and other absent transaction fields."}
	_docs_ir_arr_420[3] = docs_ir.Api_Item{name = "send_tx", sig = "send_tx :: proc(c: ^Client, req: Tx_Request, allocator := context.allocator) -> (types.Hash, Error)", brief = "Fills, signs, and broadcasts a transaction."}
	_docs_ir_arr_420[4] = docs_ir.Api_Item{name = "erc20_balance_of", sig = "erc20_balance_of :: proc(c: ^Client, token: types.Address, owner: types.Address, block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest, allocator := context.allocator) -> (types.U256, Error)", brief = "Reads an ERC-20 balance."}
	_docs_ir_arr_420[5] = docs_ir.Api_Item{name = "erc20_transfer_calldata", sig = "erc20_transfer_calldata :: proc(to: types.Address, amount: types.U256, allocator := context.allocator) -> ([]u8, Error)", brief = "Builds ERC-20 transfer calldata."}
	_docs_ir_arr_420[6] = docs_ir.Api_Item{name = "call_contract", sig = "call_contract :: proc{call_contract_function, call_contract_selector}", brief = "Calls a contract function and returns decoded values or raw bytes."}
	_docs_ir_arr_424[0] = docs_ir.Api_Item{name = "parse", sig = "parse :: proc(text: string, allocator := context.allocator) -> (Message, Error)", brief = "Parses a SIWE message into a Message struct."}
	_docs_ir_arr_424[1] = docs_ir.Api_Item{name = "format", sig = "format :: proc(msg: Message, allocator := context.allocator) -> (string, Error)", brief = "Formats a Message byte-exactly as a SIWE string."}
	_docs_ir_arr_424[2] = docs_ir.Api_Item{name = "message_destroy", sig = "message_destroy :: proc(msg: ^Message, allocator := context.allocator)", brief = "Frees owned strings in a parsed Message."}
	_docs_ir_arr_424[3] = docs_ir.Api_Item{name = "sign", sig = "sign :: proc(s: ^signer.Signer, msg: Message, allocator := context.allocator) -> (types.Signature, Error)", brief = "Signs a SIWE message with an EVM signer."}
	_docs_ir_arr_424[4] = docs_ir.Api_Item{name = "verify", sig = "verify :: proc(msg_text: string, signature: types.Signature, now: time.Time, opts: Verify_Options, allocator := context.allocator) -> Error", brief = "Verifies a SIWE message signature and claims."}
	_docs_ir_arr_424[5] = docs_ir.Api_Item{name = "signing_hash", sig = "signing_hash :: proc(msg_text: string) -> types.Hash", brief = "Returns the EIP-191 hash signed by SIWE."}
	_docs_ir_arr_424[6] = docs_ir.Api_Item{name = "generate_nonce", sig = "generate_nonce :: proc(allocator := context.allocator) -> (string, Error)", brief = "Generates a random SIWE nonce."}
	_docs_ir_arr_428[0] = docs_ir.Api_Item{name = "keypair_from_mnemonic", sig = "keypair_from_mnemonic :: proc(mnemonic, passphrase: string, account: u32 = 0) -> (Keypair, Error)", brief = "Derives a Solana keypair from a BIP-39 mnemonic."}
	_docs_ir_arr_428[1] = docs_ir.Api_Item{name = "keypair_from_slip10", sig = "keypair_from_slip10 :: proc(seed: []u8, account: u32 = 0) -> (Keypair, Error)", brief = "Derives a Solana keypair through SLIP-0010."}
	_docs_ir_arr_428[2] = docs_ir.Api_Item{name = "pubkey_from_base58", sig = "pubkey_from_base58 :: proc(s: string) -> (Pubkey, Error)", brief = "Decodes a Base58 public key."}
	_docs_ir_arr_428[3] = docs_ir.Api_Item{name = "system_transfer", sig = "system_transfer :: proc(from, to: Pubkey, lamports: u64, allocator := context.allocator) -> (Instruction, Error)", brief = "Builds a System program transfer instruction."}
	_docs_ir_arr_428[4] = docs_ir.Api_Item{name = "transaction_new", sig = "transaction_new :: proc(instructions: []Instruction, payer: Pubkey, recent_blockhash: Hash, allocator := context.allocator) -> (Transaction, Error)", brief = "Compiles a legacy transaction from instructions and a payer."}
	_docs_ir_arr_428[5] = docs_ir.Api_Item{name = "transaction_sign", sig = "transaction_sign :: proc(tx: ^Transaction, keypairs: []Keypair, allocator := context.allocator) -> Error", brief = "Signs a transaction with the supplied keypairs."}
	_docs_ir_arr_428[6] = docs_ir.Api_Item{name = "find_program_address", sig = "find_program_address :: proc(seeds: []string, program_id: Pubkey) -> (Pubkey, u8, Error)", brief = "Derives a program-associated address and bump seed."}
	_docs_ir_arr_432[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(transport: Transport, allocator := context.allocator) -> Client", brief = "Creates a Solana RPC client over a transport."}
	_docs_ir_arr_432[1] = docs_ir.Api_Item{name = "client_destroy", sig = "client_destroy :: proc(c: ^Client)", brief = "Frees client and transport state."}
	_docs_ir_arr_432[2] = docs_ir.Api_Item{name = "get_balance", sig = "get_balance :: proc(c: ^Client, pubkey: core.Pubkey, commitment := DEFAULT_COMMITMENT, allocator := context.allocator) -> (Balance_Result, Error)", brief = "Fetches a lamport balance."}
	_docs_ir_arr_432[3] = docs_ir.Api_Item{name = "get_latest_blockhash", sig = "get_latest_blockhash :: proc(c: ^Client, commitment := DEFAULT_COMMITMENT, allocator := context.allocator) -> (Latest_Blockhash_Result, Error)", brief = "Fetches the latest blockhash and last valid block height."}
}

@(private)
_docs_ir_init_17 :: proc "contextless"() {
	_docs_ir_arr_432[4] = docs_ir.Api_Item{name = "confirm_transaction", sig = "confirm_transaction :: proc(c: ^Client, sig: core.Signature, commitment := DEFAULT_COMMITMENT, timeout := CONFIRM_TIMEOUT_DEFAULT, poll := CONFIRM_POLL_DEFAULT, allocator := context.allocator) -> Error", brief = "Polls until a transaction reaches a commitment or times out."}
	_docs_ir_arr_432[5] = docs_ir.Api_Item{name = "send_transaction", sig = "send_transaction :: proc{send_transaction_tx, send_transaction_bytes}", brief = "Sends a signed transaction and returns its signature."}
	_docs_ir_arr_436[0] = docs_ir.Api_Item{name = "keypair_from_mnemonic", sig = "keypair_from_mnemonic :: proc(mnemonic, passphrase: string, account: u32 = 0) -> (Keypair, Error)", brief = "Derives a Sui Ed25519 keypair from a BIP-39 mnemonic."}
	_docs_ir_arr_436[1] = docs_ir.Api_Item{name = "keypair_address", sig = "keypair_address :: proc(kp: Keypair) -> Address", brief = "Derives the Sui address for a keypair."}
	_docs_ir_arr_436[2] = docs_ir.Api_Item{name = "address_from_hex", sig = "address_from_hex :: proc(s: string) -> (Address, Error)", brief = "Parses a 0x-hex Sui address."}
	_docs_ir_arr_436[3] = docs_ir.Api_Item{name = "address_to_hex", sig = "address_to_hex :: proc(addr: Address, allocator := context.allocator) -> string", brief = "Formats an address as 0x plus 64 lowercase hex digits."}
	_docs_ir_arr_436[4] = docs_ir.Api_Item{name = "pay_sui", sig = "pay_sui :: proc(sender: Address, recipient: Address, amount: u64, gas_coins: []Object_Ref, gas_price: u64, gas_budget: u64, allocator := context.allocator) -> (Transaction_Data, Error)", brief = "Builds a pay_sui TransactionData V1."}
	_docs_ir_arr_436[5] = docs_ir.Api_Item{name = "transaction_bytes", sig = "transaction_bytes :: proc(tx: Transaction_Data, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes TransactionData to BCS bytes."}
	_docs_ir_arr_436[6] = docs_ir.Api_Item{name = "transaction_digest", sig = "transaction_digest :: proc(tx: Transaction_Data, allocator := context.allocator) -> (string, Error)", brief = "Computes the Base58 transaction digest."}
	_docs_ir_arr_436[7] = docs_ir.Api_Item{name = "sign_transaction", sig = "sign_transaction :: proc(kp: Keypair, tx_bytes: []u8, allocator := context.allocator) -> (string, Error)", brief = "Signs transaction bytes and returns a base64 serialized signature."}
	_docs_ir_arr_436[8] = docs_ir.Api_Item{name = "intent_digest", sig = "intent_digest :: proc(scope: Intent_Scope, payload: []u8) -> [32]u8", brief = "Computes a Sui intent digest over BCS payload bytes."}
	_docs_ir_arr_440[0] = docs_ir.Api_Item{name = "client_init", sig = "client_init :: proc(transport: Transport, allocator := context.allocator) -> Client", brief = "Creates a Sui RPC client over a transport."}
	_docs_ir_arr_440[1] = docs_ir.Api_Item{name = "client_destroy", sig = "client_destroy :: proc(c: ^Client)", brief = "Frees client and transport state."}
	_docs_ir_arr_440[2] = docs_ir.Api_Item{name = "get_balance", sig = "get_balance :: proc(c: ^Client, owner: sui.Address, coin_type := DEFAULT_COIN_TYPE, allocator := context.allocator) -> (Balance, Error)", brief = "Fetches a coin balance for an address."}
	_docs_ir_arr_440[3] = docs_ir.Api_Item{name = "get_all_balances", sig = "get_all_balances :: proc(c: ^Client, owner: sui.Address, allocator := context.allocator) -> ([]Balance, Error)", brief = "Fetches every coin balance for an address."}
	_docs_ir_arr_440[4] = docs_ir.Api_Item{name = "get_object", sig = "get_object :: proc(c: ^Client, id: sui.Address, options := Object_Data_Options{}, allocator := context.allocator) -> (Object_Response, Error)", brief = "Fetches an object with requested data options."}
	_docs_ir_arr_440[5] = docs_ir.Api_Item{name = "pay_sui_and_execute", sig = "pay_sui_and_execute :: proc(c: ^Client, keypair: sui.Keypair, recipient: sui.Address, amount: u64, gas_budget := DEFAULT_GAS_BUDGET, allocator := context.allocator) -> (Transaction_Block_Result, Error)", brief = "Runs the full pay_sui dry-run, sign, and execute flow."}
	_docs_ir_arr_440[6] = docs_ir.Api_Item{name = "balance_destroy", sig = "balance_destroy :: proc(b: ^Balance, allocator := context.allocator)", brief = "Frees an owned Balance."}
	_docs_ir_arr_440[7] = docs_ir.Api_Item{name = "transaction_block_result_destroy", sig = "transaction_block_result_destroy :: proc(r: ^Transaction_Block_Result, allocator := context.allocator)", brief = "Frees an execution result."}
	_docs_ir_arr_444[0] = docs_ir.Api_Item{name = "transfer_hbar", sig = "transfer_hbar :: proc(from, to: Account_Id, tinybars: i64, node: Account_Id, valid_start: Timestamp, fee: u64, memo: string, allocator := context.allocator) -> (Transaction_Body, Error)", brief = "Builds a balanced two-entry HBAR CryptoTransfer body."}
	_docs_ir_arr_444[1] = docs_ir.Api_Item{name = "body_to_bytes", sig = "body_to_bytes :: proc(body: Transaction_Body, allocator := context.allocator) -> ([]u8, Error)", brief = "Serializes a TransactionBody to protobuf bytes."}
	_docs_ir_arr_444[2] = docs_ir.Api_Item{name = "sign_body", sig = "sign_body :: proc(body_bytes: []u8, keys: []Key, allocator := context.allocator) -> (Signed_Transaction, Error)", brief = "Builds the signature map and SignedTransaction for body bytes."}
	_docs_ir_arr_444[3] = docs_ir.Api_Item{name = "transaction_to_bytes", sig = "transaction_to_bytes :: proc(stx: Signed_Transaction, allocator := context.allocator) -> ([]u8, Error)", brief = "Serializes the outer signed Transaction wrapper."}
	_docs_ir_arr_444[4] = docs_ir.Api_Item{name = "transaction_hash", sig = "transaction_hash :: proc(bytes: []u8) -> Transaction_Hash", brief = "Computes the SHA-384 transaction hash."}
	_docs_ir_arr_444[5] = docs_ir.Api_Item{name = "transaction_verify", sig = "transaction_verify :: proc(data: []u8, allocator := context.allocator) -> bool", brief = "Parses and verifies a serialized Hedera transaction."}
	_docs_ir_arr_444[6] = docs_ir.Api_Item{name = "key_from_mnemonic", sig = "key_from_mnemonic :: proc(mnemonic, passphrase: string, index: u32) -> (Key, Error)", brief = "Derives a Hedera Ed25519 key from a mnemonic."}
	_docs_ir_arr_444[7] = docs_ir.Api_Item{name = "account_id_parse", sig = "account_id_parse :: proc(s: string, ledger_id: Ledger_Id) -> (Account_Id, Error)", brief = "Parses an account ID with HIP-15 checksum validation."}
	_docs_ir_arr_448[0] = docs_ir.Api_Item{name = "http_client_init", sig = "http_client_init :: proc(base_url: string, allocator := context.allocator) -> Client", brief = "Creates a live mirror client for a base URL."}
	_docs_ir_arr_448[1] = docs_ir.Api_Item{name = "client_destroy", sig = "client_destroy :: proc(c: ^Client)", brief = "Frees client state."}
	_docs_ir_arr_448[2] = docs_ir.Api_Item{name = "account_info", sig = "account_info :: proc(c: ^Client, account_ref: string, allocator := context.allocator) -> (Account_Info, Error)", brief = "Fetches account balance, key, memo, EVM address, and metadata."}
	_docs_ir_arr_448[3] = docs_ir.Api_Item{name = "account_balance", sig = "account_balance :: proc(c: ^Client, account_ref: string, allocator := context.allocator) -> (Balance, Error)", brief = "Fetches one account balance entry."}
	_docs_ir_arr_448[4] = docs_ir.Api_Item{name = "transactions", sig = "transactions :: proc(c: ^Client, filter: Transaction_Filter, allocator := context.allocator) -> ([]Transaction, Error)", brief = "Fetches the first page of transactions matching a filter."}
	_docs_ir_arr_448[5] = docs_ir.Api_Item{name = "transactions_all", sig = "transactions_all :: proc(c: ^Client, filter: Transaction_Filter, max_pages: int, allocator := context.allocator) -> ([]Transaction, Error)", brief = "Follows links up to max_pages and returns all matching transactions."}
	_docs_ir_arr_448[6] = docs_ir.Api_Item{name = "exchange_rate", sig = "exchange_rate :: proc(c: ^Client, allocator := context.allocator) -> (Exchange_Rate_Set, Error)", brief = "Fetches the current HBAR exchange rate set."}
	_docs_ir_arr_448[7] = docs_ir.Api_Item{name = "account_info_destroy", sig = "account_info_destroy :: proc(a: ^Account_Info, allocator := context.allocator)", brief = "Frees owned Account_Info fields."}
	_docs_ir_arr_452[0] = docs_ir.Api_Item{name = "wallet_create", sig = "wallet_create :: proc(password: string, word_count: bip39.Word_Count, allocator := context.allocator, params := DEFAULT_KDF) -> (w: Wallet, mnemonic: string, err: Error)", brief = "Creates a fresh wallet and returns its one-time BIP-39 mnemonic."}
	_docs_ir_arr_452[1] = docs_ir.Api_Item{name = "wallet_import_mnemonic", sig = "wallet_import_mnemonic :: proc(phrase: string, passphrase: string, password: string, allocator := context.allocator, params := DEFAULT_KDF) -> (Wallet, Error)", brief = "Imports a wallet from an existing BIP-39 mnemonic."}
	_docs_ir_arr_452[2] = docs_ir.Api_Item{name = "wallet_unlock", sig = "wallet_unlock :: proc(w: ^Wallet, password: string) -> Error", brief = "Unlocks the encrypted seed with the password."}
	_docs_ir_arr_452[3] = docs_ir.Api_Item{name = "wallet_lock", sig = "wallet_lock :: proc(w: ^Wallet)", brief = "Locks the wallet and wipes unlocked secret material."}
	_docs_ir_arr_452[4] = docs_ir.Api_Item{name = "account_add", sig = "account_add :: proc(w: ^Wallet, chain: Chain, index: u32, label: string) -> (handle: Account_Handle, err: Error)", brief = "Adds an account for a chain and derivation index."}
	_docs_ir_arr_452[5] = docs_ir.Api_Item{name = "account_address", sig = "account_address :: proc(w: ^Wallet, account: Account_Handle) -> (string, Error)", brief = "Returns the formatted native address of an account."}
	_docs_ir_arr_452[6] = docs_ir.Api_Item{name = "sign_message", sig = "sign_message :: proc(w: ^Wallet, account: Account_Handle, msg: []u8, allocator := context.allocator) -> (Message_Signature, Error)", brief = "Signs a message with the selected chain account."}
	_docs_ir_arr_452[7] = docs_ir.Api_Item{name = "sign_transaction", sig = "sign_transaction :: proc(w: ^Wallet, account: Account_Handle, payload: Tx_Payload, allocator := context.allocator) -> (Signed_Transaction, Error)", brief = "Signs a chain-specific transaction payload."}
	_docs_ir_arr_452[8] = docs_ir.Api_Item{name = "wallet_save", sig = "wallet_save :: proc(w: ^Wallet, path: string) -> Error", brief = "Writes the encrypted wallet file crash-safely."}
	_docs_ir_arr_452[9] = docs_ir.Api_Item{name = "wallet_load", sig = "wallet_load :: proc(path: string, allocator := context.allocator) -> (Wallet, Error)", brief = "Loads an encrypted wallet file."}
	_docs_ir_arr_453[0] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/types", name = "types", path = "lib/chain/evm/types", brief = "Zero-dependency stack-allocated EVM primitives for U256, I256, addresses, hashes, signatures, Keccak-256, and units.", status = "stable", guide = "", example = "import types \"onaz:chain/evm/types\"\n\none_ether, err := types.parse_units(\"1.0\", u8(types.Unit.Ether))\naddr := types.address_from_uncompressed_pubkey(pub64)\ncs := types.address_to_checksum(addr)\ndefer delete(cs)\n_ = one_ether; _ = err\n", wasm_safe = true, platforms = _docs_ir_arr_390[:], highlights = _docs_ir_arr_391[:], api = _docs_ir_arr_392[:]}
	_docs_ir_arr_453[1] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/tx", name = "tx", path = "lib/chain/evm/tx", brief = "Ethereum transaction envelopes, EIP-2718 encoding, signing hashes, secp256k1 signing, and sender recovery.", status = "stable", guide = "", example = "import tx \"onaz:chain/evm/tx\"\nimport types \"onaz:chain/evm/types\"\nimport secp256k1 \"onaz:crypto/secp256k1\"\n\nctx, _ := secp256k1.context_create()\ndefer secp256k1.context_destroy(&ctx)\nt := tx.Eip1559_Tx{\n    chain_id = 1,\n    nonce = 0,\n    max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),\n    max_fee_per_gas = types.u256_from_u64(20_000_000_000),\n    gas_limit = 21000,\n    to = recip,\n    value = types.u256_from_u64(1_000_000_000_000_000_000),\n}\nsigned, _ := tx.tx_sign(&ctx, t, seckey)\nraw, _ := tx.signed_tx_encode(signed)\ndefer delete(raw)\nsender, _ := tx.signed_tx_recover_sender(&ctx, signed)\ndecoded, _ := tx.signed_tx_decode(raw)\ndefer tx.signed_tx_destroy(&decoded)\n_ = sender\n", wasm_safe = true, platforms = _docs_ir_arr_393[:], depends = _docs_ir_arr_394[:], highlights = _docs_ir_arr_395[:], api = _docs_ir_arr_396[:]}
	_docs_ir_arr_453[2] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/abi", name = "abi", path = "lib/chain/evm/abi", brief = "Pure-Odin Solidity ABI type parsing, encoding, strict decoding, events, reverts, and JSON ABI.", status = "stable", guide = "", example = "import abi \"onaz:chain/evm/abi\"\n\nselector := abi.function_selector(\"transfer(address,uint256)\")\ntyp, err := abi.parse_type(\"uint256\")\nif err == nil {\n    // build values and encode_call / decode_call\n    _ = typ\n}\n_ = selector\n", wasm_safe = true, platforms = _docs_ir_arr_397[:], depends = _docs_ir_arr_398[:], highlights = _docs_ir_arr_399[:], api = _docs_ir_arr_400[:]}
}

@(private)
_docs_ir_init_18 :: proc "contextless"() {
	_docs_ir_arr_453[3] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/eip712", name = "eip712", path = "lib/chain/evm/eip712", brief = "Pure-Odin EIP-191 and EIP-712 hashing with typed-data JSON parsing.", status = "stable", guide = "", example = "import \"onaz:chain/evm/eip712\"\nimport types \"onaz:chain/evm/types\"\n\ntd, err := eip712.parse_typed_data_json(payload)\nif err == nil {\n    defer eip712.typed_data_destroy(&td)\n    hash, herr := eip712.typed_data_signing_hash(td)\n    _ = hash; _ = herr\n}\nsigned := eip712.personal_sign_hash(transmute([]u8)string(\"hello\"))\n", wasm_safe = true, platforms = _docs_ir_arr_401[:], depends = _docs_ir_arr_402[:], highlights = _docs_ir_arr_403[:], api = _docs_ir_arr_404[:]}
	_docs_ir_arr_453[4] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/signer", name = "signer", path = "lib/chain/evm/signer", brief = "Local, HD-derived, and external EVM signers behind one tagged union.", status = "stable", guide = "", example = "import signer \"onaz:chain/evm/signer\"\n\nhd, err := signer.from_mnemonic(phrase, \"\")\nif err == nil {\n    s: signer.Signer = hd\n    defer signer.signer_destroy(&s)\n    signature, sign_err := signer.signer_sign_message(&s, message)\n    // Check sign_err before using signature.\n    _ = signature; _ = sign_err\n}\n", wasm_safe = true, platforms = _docs_ir_arr_405[:], depends = _docs_ir_arr_406[:], highlights = _docs_ir_arr_407[:], api = _docs_ir_arr_408[:]}
	_docs_ir_arr_453[5] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/ens", name = "ens", path = "lib/chain/evm/ens", brief = "ENSIP-15 normalization, namehash, DNS encoding, calldata, and forward/reverse resolution.", status = "stable", guide = "", example = "import ens \"onaz:chain/evm/ens\"\n\naddr, err := ens.resolve_address(&c, \"vitalik.eth\")\nif err == nil {\n    // use resolved EVM address\n}\nnode, nerr := ens.namehash(\"vitalik.eth\")\n_ = node; _ = nerr; _ = addr\n", wasm_safe = false, platforms = _docs_ir_arr_409[:], depends = _docs_ir_arr_410[:], highlights = _docs_ir_arr_411[:], api = _docs_ir_arr_412[:]}
	_docs_ir_arr_453[6] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/rpc", name = "evm_rpc", path = "lib/chain/evm/rpc", brief = "Ethereum JSON-RPC 2.0 client and transport layer typed with EVM primitives.", status = "stable", guide = "", example = "import rpc \"onaz:chain/evm/rpc\"\n\nc := rpc.client_init(rpc.http_transport_init(\"https://eth.llamarpc.com\"))\ndefer rpc.client_destroy(&c)\ncid, err := rpc.chain_id(&c)\nif err == nil {\n    // use chain id\n    _ = cid\n}\n", wasm_safe = false, platforms = _docs_ir_arr_413[:], depends = _docs_ir_arr_414[:], highlights = _docs_ir_arr_415[:], api = _docs_ir_arr_416[:]}
	_docs_ir_arr_453[7] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/client", name = "client", path = "lib/chain/evm/client", brief = "High-level EVM client composing RPC, ABI, transactions, EIP-712, signer, and standard token helpers.", status = "stable", guide = "", example = "import \"onaz:chain/evm/client\"\nimport rpc \"onaz:chain/evm/rpc\"\nimport signer \"onaz:chain/evm/signer\"\nimport types \"onaz:chain/evm/types\"\n\nlocal, _ := signer.from_hex(\"ac0974...ff80\")\ns: signer.Signer = local\nc := client.client_init(rpc.client_init(mock_transport), s)\ndefer client.client_destroy(&c)\nbal, err := client.erc20_balance_of(&c, token, owner)\n_ = bal; _ = err\n", wasm_safe = false, platforms = _docs_ir_arr_417[:], depends = _docs_ir_arr_418[:], highlights = _docs_ir_arr_419[:], api = _docs_ir_arr_420[:]}
	_docs_ir_arr_453[8] = docs_ir.Package_Spec{import_path = "onaz:chain/evm/siwe", name = "siwe", path = "lib/chain/evm/siwe", brief = "EIP-4361 Sign-In with Ethereum message parsing, formatting, signing, and verification.", status = "stable", guide = "", example = "import \"core:time\"\nimport siwe \"onaz:chain/evm/siwe\"\n\nmsg, err := siwe.parse(text, context.allocator)\ndefer siwe.message_destroy(&msg, context.allocator)\nformatted, ferr := siwe.format(msg, context.allocator)\nsig, serr := siwe.sign(&signer, msg, context.allocator)\nverr := siwe.verify(text, sig, time.now(), siwe.Verify_Options{\n    domain = \"example.com\", nonce = \"32891756\",\n}, context.allocator)\n_ = formatted; _ = err; _ = ferr; _ = serr; _ = verr\n", wasm_safe = false, platforms = _docs_ir_arr_421[:], depends = _docs_ir_arr_422[:], highlights = _docs_ir_arr_423[:], api = _docs_ir_arr_424[:]}
	_docs_ir_arr_453[9] = docs_ir.Package_Spec{import_path = "onaz:chain/solana/core", name = "solana_core", path = "lib/chain/solana/core", brief = "Pure-Odin Solana keys, base58 types, messages, transactions, PDAs, and program helpers.", status = "stable", guide = "", example = "import core \"onaz:chain/solana/core\"\n\nkp, _ := core.keypair_from_mnemonic(\n    \"test test test test test test test test test test test junk\", \"\", 0,\n)\ndefer core.keypair_destroy(&kp)\nix, _ := core.system_transfer(kp.pubkey, recipient, 1_000_000)\ndefer core.instruction_destroy(&ix)\ninstructions := [1]core.Instruction{ix}\ntx, _ := core.transaction_new(instructions[:], kp.pubkey, blockhash)\ndefer core.transaction_destroy(&tx)\nkeypairs := [1]core.Keypair{kp}\n_ = core.transaction_sign(&tx, keypairs[:])\nraw, _ := core.transaction_serialize(tx)\ndefer delete(raw)\n", wasm_safe = true, platforms = _docs_ir_arr_425[:], depends = _docs_ir_arr_426[:], highlights = _docs_ir_arr_427[:], api = _docs_ir_arr_428[:]}
	_docs_ir_arr_453[10] = docs_ir.Package_Spec{import_path = "onaz:chain/solana/rpc", name = "sol_rpc", path = "lib/chain/solana/rpc", brief = "Solana JSON-RPC 2.0 client with accounts, balances, blockhashes, sends, confirmation, token helpers, and subscriptions.", status = "stable", guide = "", example = "import rpc \"onaz:chain/solana/rpc\"\n\nc := rpc.client_init(rpc.http_transport_init(rpc.DEVNET_URL))\ndefer rpc.client_destroy(&c)\nbh, err := rpc.get_latest_blockhash(&c)\nif err != nil {\n    return\n}\n// build and sign a core.Transaction with bh.value.blockhash, then send it.\n_ = bh\n", wasm_safe = false, platforms = _docs_ir_arr_429[:], depends = _docs_ir_arr_430[:], highlights = _docs_ir_arr_431[:], api = _docs_ir_arr_432[:]}
	_docs_ir_arr_453[11] = docs_ir.Package_Spec{import_path = "onaz:chain/sui/core", name = "sui_core", path = "lib/chain/sui/core", brief = "Pure-Odin Sui keypairs, Bech32 private keys, addresses, intent signing, and BCS TransactionData.", status = "stable", guide = "", example = "import sui \"onaz:chain/sui/core\"\n\nkp, err := sui.keypair_from_mnemonic(mnemonic, \"\")\ndefer sui.keypair_wipe(&kp)\naddr := sui.keypair_address(kp)\naddr_text := sui.address_to_hex(addr)\ndefer delete(addr_text)\ntx, tx_err := sui.pay_sui(addr, recipient, 1_000, gas_coins, 1_000, 1_000_000)\ndefer sui.transaction_data_destroy(&tx)\ntx_bytes, bytes_err := sui.transaction_bytes(tx)\ndefer delete(tx_bytes)\nsig, sig_err := sui.sign_transaction(kp, tx_bytes)\ndefer delete(sig)\n_ = err; _ = tx_err; _ = bytes_err; _ = sig_err\n", wasm_safe = true, platforms = _docs_ir_arr_433[:], depends = _docs_ir_arr_434[:], highlights = _docs_ir_arr_435[:], api = _docs_ir_arr_436[:]}
	_docs_ir_arr_453[12] = docs_ir.Package_Spec{import_path = "onaz:chain/sui/rpc", name = "sui_rpc", path = "lib/chain/sui/rpc", brief = "Sui legacy JSON-RPC 2.0 client with balances, coins, objects, transactions, dry run, and pay flow.", status = "stable", guide = "", example = "import rpc \"onaz:chain/sui/rpc\"\nimport sui \"onaz:chain/sui/core\"\n\nc := rpc.client_init(rpc.http_transport_init(rpc.TESTNET_RPC_URL))\ndefer rpc.client_destroy(&c)\nowner, _ := sui.address_from_hex(\"0xa2d14fad...\")\nbal, err := rpc.get_balance(&c, owner)\nif err != nil {\n    rpc.error_destroy(&err)\n    return\n}\ndefer rpc.balance_destroy(&bal)\n", wasm_safe = false, platforms = _docs_ir_arr_437[:], depends = _docs_ir_arr_438[:], highlights = _docs_ir_arr_439[:], api = _docs_ir_arr_440[:]}
	_docs_ir_arr_453[13] = docs_ir.Package_Spec{import_path = "onaz:chain/hedera/core", name = "hedera_core", path = "lib/chain/hedera/core", brief = "Hedera keys, account IDs with HIP-15 checksums, hand-built CryptoTransfer transactions, and signing.", status = "stable", guide = "", example = "import hedera \"onaz:chain/hedera/core\"\n\nbody, _ := hedera.transfer_hbar(\n    hedera.Account_Id{num = 1234}, hedera.Account_Id{num = 5678}, 1000,\n    hedera.Account_Id{num = 3}, hedera.Timestamp{seconds = 1700000000},\n    100000, \"hi\")\ndefer hedera.transaction_body_destroy(&body)\nbody_bytes, _ := hedera.body_to_bytes(body)\ndefer delete(body_bytes)\nkey := hedera.key_from_ed25519_seed(seed32)\ndefer hedera.key_wipe(&key)\nstx, _ := hedera.sign_body(body_bytes, []hedera.Key{key})\ndefer hedera.signed_transaction_destroy(&stx)\nraw, _ := hedera.transaction_to_bytes(stx)\ndefer delete(raw)\nhash := hedera.transaction_hash(raw)\nok := hedera.transaction_verify(raw, context.allocator)\n_ = hash; _ = ok\n", wasm_safe = true, platforms = _docs_ir_arr_441[:], depends = _docs_ir_arr_442[:], highlights = _docs_ir_arr_443[:], api = _docs_ir_arr_444[:]}
	_docs_ir_arr_453[14] = docs_ir.Package_Spec{import_path = "onaz:chain/hedera/mirror", name = "mirror", path = "lib/chain/hedera/mirror", brief = "Read-only Hedera Mirror Node REST API client for accounts, balances, tokens, transactions, fees, and contract calls.", status = "stable", guide = "", example = "import mirror \"onaz:chain/hedera/mirror\"\n\nc := mirror.http_client_init(mirror.TESTNET_BASE_URL)\ndefer mirror.client_destroy(&c)\ninfo, err := mirror.account_info(&c, \"0.0.2\")\nif err != nil {\n    return\n}\ndefer mirror.account_info_destroy(&info)\n", wasm_safe = false, platforms = _docs_ir_arr_445[:], depends = _docs_ir_arr_446[:], highlights = _docs_ir_arr_447[:], api = _docs_ir_arr_448[:]}
	_docs_ir_arr_453[15] = docs_ir.Package_Spec{import_path = "onaz:chain/wallet", name = "wallet", path = "lib/chain/wallet", brief = "Multi-chain wallet core with locked state, account derivation, signing, and crash-safe encrypted wallet files.", status = "stable", guide = "", example = "import wallet \"onaz:chain/wallet\"\n\nw, phrase, create_err := wallet.wallet_create(\"password\", .W12, context.allocator)\nif create_err != nil { return }\ndefer wallet.wallet_destroy(&w)\nhandle, add_err := wallet.account_add(&w, .Evm, 0, \"main\")\nif add_err == nil {\n    address, _ := wallet.account_address(&w, handle)\n    sig, sign_err := wallet.sign_message(&w, handle, transmute([]u8)string(\"hello\"))\n    if sign_err == nil {\n        wallet.message_signature_destroy(&sig)\n    }\n    _ = wallet.wallet_save(&w, \"wallet.owal\")\n    _ = address\n}\n_ = phrase\n", wasm_safe = true, platforms = _docs_ir_arr_449[:], depends = _docs_ir_arr_450[:], highlights = _docs_ir_arr_451[:], api = _docs_ir_arr_452[:]}
	_docs_ir_arr_457[0] = docs_ir.Api_Item{name = "load_yaml_file", sig = "load_yaml_file :: proc(path: string, allocator := context.allocator) -> (lc: Loaded_Config, err: Error)", brief = "Loads a compose-style pack.yml file into a Config."}
	_docs_ir_arr_457[1] = docs_ir.Api_Item{name = "load_yaml_bytes", sig = "load_yaml_bytes :: proc(data: []u8, allocator := context.allocator) -> (lc: Loaded_Config, err: Error)", brief = "Parses pack configuration YAML bytes."}
	_docs_ir_arr_457[2] = docs_ir.Api_Item{name = "run_linux", sig = "run_linux :: proc(cfg: ^Config, allocator := context.allocator) -> (report: Run_Report, err: Error)", brief = "Builds configured Linux packages and artifacts."}
	_docs_ir_arr_457[3] = docs_ir.Api_Item{name = "run_windows", sig = "run_windows :: proc(cfg: ^Config, allocator := context.allocator) -> (report: Run_Report, err: Error)", brief = "Builds configured Windows MSI and installer artifacts."}
	_docs_ir_arr_457[4] = docs_ir.Api_Item{name = "run_bash", sig = "run_bash :: proc(cfg: ^Config, allocator := context.allocator) -> (path: string, err: Error)", brief = "Generates an online Bash install script."}
	_docs_ir_arr_457[5] = docs_ir.Api_Item{name = "run_pwsh", sig = "run_pwsh :: proc(cfg: ^Config, allocator := context.allocator) -> (path: string, err: Error)", brief = "Generates a PowerShell 7 online install script."}
	_docs_ir_arr_457[6] = docs_ir.Api_Item{name = "loaded_config_destroy", sig = "loaded_config_destroy :: proc(lc: ^Loaded_Config)", brief = "Frees a loaded configuration and owned strings."}
	_docs_ir_arr_457[7] = docs_ir.Api_Item{name = "run_report_destroy", sig = "run_report_destroy :: proc(r: ^Run_Report, allocator := context.allocator)", brief = "Frees artifacts listed in a run report."}
	_docs_ir_arr_460[0] = docs_ir.Api_Item{name = "sha256_bytes", sig = "sha256_bytes :: proc(data: []u8) -> [32]u8", brief = "Computes SHA-256 of bytes."}
	_docs_ir_arr_460[1] = docs_ir.Api_Item{name = "sha256_hex", sig = "sha256_hex :: proc(data: []u8, allocator := context.allocator) -> (string, Error)", brief = "Computes a lowercase hex SHA-256 string."}
	_docs_ir_arr_460[2] = docs_ir.Api_Item{name = "compute_build_id", sig = "compute_build_id :: proc(version: string, files: []File_Entry, extra_blobs: [][]u8 = nil, allocator := context.allocator) -> (string, Error)", brief = "Computes a deterministic 9-hex build id for version and payload."}
	_docs_ir_arr_460[3] = docs_ir.Api_Item{name = "tar_write", sig = "tar_write :: proc(entries: []Tar_Entry, allocator := context.allocator) -> ([]u8, Error)", brief = "Writes a deterministic POSIX ustar tar archive."}
	_docs_ir_arr_460[4] = docs_ir.Api_Item{name = "ar_write", sig = "ar_write :: proc(members: []Ar_Member, mtime: u64, allocator := context.allocator) -> ([]u8, Error)", brief = "Writes a deterministic ar archive."}
	_docs_ir_arr_460[5] = docs_ir.Api_Item{name = "cpio_newc_write", sig = "cpio_newc_write :: proc(entries: []Cpio_Entry, allocator := context.allocator) -> ([]u8, Error)", brief = "Writes an SVR4 newc cpio archive."}
	_docs_ir_arr_460[6] = docs_ir.Api_Item{name = "gzip_compress", sig = "gzip_compress :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error)", brief = "Compresses bytes as gzip."}
	_docs_ir_arr_460[7] = docs_ir.Api_Item{name = "build_linux_tree", sig = "build_linux_tree :: proc(info: App_Info, files: []File_Entry, opts: Linux_Options, allocator := context.allocator) -> ([]Tree_Entry, Error)", brief = "Builds the /usr tree layout entries for a Linux package."}
	_docs_ir_arr_460[8] = docs_ir.Api_Item{name = "write_file_atomic", sig = "write_file_atomic :: proc(path: string, data: []u8, executable := false) -> Error", brief = "Writes a file atomically with optional executable permission."}
	_docs_ir_arr_464[0] = docs_ir.Api_Item{name = "build", sig = "build :: proc(entries: []pack.Tree_Entry, mtime: u64 = pack.DEFAULT_MTIME, allocator := context.allocator) -> (res: []u8, err: pack.Error)", brief = "Builds a SquashFS v4.0 image from tree entries."}
	_docs_ir_arr_468[0] = docs_ir.Api_Item{name = "build_deb", sig = "build_deb :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error)", brief = "Builds a Debian/Ubuntu .deb package."}
	_docs_ir_arr_468[1] = docs_ir.Api_Item{name = "build_rpm", sig = "build_rpm :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error)", brief = "Builds an RPM v4 package."}
	_docs_ir_arr_468[2] = docs_ir.Api_Item{name = "build_pacman", sig = "build_pacman :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error)", brief = "Builds an Arch/CachyOS .pkg.tar.zst package."}
	_docs_ir_arr_468[3] = docs_ir.Api_Item{name = "build_tarball", sig = "build_tarball :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, comp: Tarball_Compression, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error)", brief = "Builds a .tar.zst or .tar.gz archive."}
	_docs_ir_arr_468[4] = docs_ir.Api_Item{name = "build_run", sig = "build_run :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error)", brief = "Builds a self-extracting .run installer."}
	_docs_ir_arr_468[5] = docs_ir.Api_Item{name = "build_appimage", sig = "build_appimage :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error)", brief = "Builds an .AppImage from a caller runtime and SquashFS image."}
	_docs_ir_arr_468[6] = docs_ir.Api_Item{name = "render_install_script", sig = "render_install_script :: proc(sopts: Script_Options, allocator := context.allocator) -> (string, pack.Error)", brief = "Renders an online install.sh script."}
	_docs_ir_arr_468[7] = docs_ir.Api_Item{name = "write_install_script", sig = "write_install_script :: proc(sopts: Script_Options, out_dir: string, file_name := \"install.sh\", allocator := context.allocator) -> (string, pack.Error)", brief = "Writes an install.sh script to disk."}
	_docs_ir_arr_472[0] = docs_ir.Api_Item{name = "build_msi", sig = "build_msi :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: Windows_Options, out_dir: string, allocator := context.allocator) -> (res: pack.Build_Result, err: pack.Error)", brief = "Builds a Windows Installer .msi package and updates the manifest."}
	_docs_ir_arr_472[1] = docs_ir.Api_Item{name = "render_pwsh_script", sig = "render_pwsh_script :: proc(opts: Pwsh_Script_Options, allocator := context.allocator) -> (string, pack.Error)", brief = "Renders a PowerShell 7 online installer script."}
	_docs_ir_arr_472[2] = docs_ir.Api_Item{name = "write_pwsh_script", sig = "write_pwsh_script :: proc(opts: Pwsh_Script_Options, out_dir: string, file_name := \"install.ps1\", allocator := context.allocator) -> (string, pack.Error)", brief = "Writes a PowerShell 7 installer script to disk."}
	_docs_ir_arr_476[0] = docs_ir.Api_Item{name = "wizard_state_init", sig = "wizard_state_init :: proc(state: ^Wizard_State, install_dir := \"\", already_installed := false)", brief = "Initializes wizard state with an install directory and preset."}
	_docs_ir_arr_476[1] = docs_ir.Api_Item{name = "wizard_add_part", sig = "wizard_add_part :: proc(state: ^Wizard_State, opt: Part_Option) -> bool", brief = "Adds an optional install part to the wizard."}
	_docs_ir_arr_476[2] = docs_ir.Api_Item{name = "wizard_build", sig = "wizard_build :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> (Wizard_Action, ui.Error)", brief = "Builds the wizard widgets inside a UI frame."}
	_docs_ir_arr_476[3] = docs_ir.Api_Item{name = "wizard_commit", sig = "wizard_commit :: proc(state: ^Wizard_State) -> Wizard_Action", brief = "Commits staged edits and navigation after frame_end."}
	_docs_ir_arr_476[4] = docs_ir.Api_Item{name = "run_window", sig = "run_window :: proc(cfg: Wizard_Config, state: ^Wizard_State, cb: Setup_Callbacks, th: ^theme.Theme, text: ui.Text_Iface, allocator := context.allocator) -> bool", brief = "Launches a ready-made themed installer window."}
	_docs_ir_arr_476[5] = docs_ir.Api_Item{name = "titlebar_drag_rect", sig = "titlebar_drag_rect :: proc(ctx: ^ui.Context, phys_w, scale_permille: i32) -> canvas.Rect", brief = "Returns the draggable custom titlebar rectangle."}
}

@(private)
_docs_ir_init_19 :: proc "contextless"() {
	_docs_ir_arr_476[6] = docs_ir.Api_Item{name = "stamp_window_chrome", sig = "stamp_window_chrome :: proc(ctx: ^ui.Context, surface: ^canvas.Canvas, th: ^theme.Theme, custom_titlebar: bool)", brief = "Paints caption buttons and window chrome overlays."}
	_docs_ir_arr_479[0] = docs_ir.Api_Item{name = "screen_init", sig = "screen_init :: proc(s: ^Screen, width, height: int, allocator := context.allocator) -> Error", brief = "Allocates front and back screen buffers for a grid size."}
	_docs_ir_arr_479[1] = docs_ir.Api_Item{name = "screen_clear", sig = "screen_clear :: proc(s: ^Screen) -> Error", brief = "Blanks the back screen buffer."}
	_docs_ir_arr_479[2] = docs_ir.Api_Item{name = "render_diff", sig = "render_diff :: proc(s: ^Screen, out: []u8, opts := Render_Options{}) -> (written: int, err: Error)", brief = "Writes only changed cells and style deltas as ANSI output."}
	_docs_ir_arr_479[3] = docs_ir.Api_Item{name = "screen_destroy", sig = "screen_destroy :: proc(s: ^Screen)", brief = "Frees screen buffers."}
	_docs_ir_arr_479[4] = docs_ir.Api_Item{name = "parser_next", sig = "parser_next :: proc(p: ^Parser, input: []u8) -> (ev: Event, consumed: int, ok: bool)", brief = "Parses one terminal input event from a byte buffer."}
	_docs_ir_arr_479[5] = docs_ir.Api_Item{name = "tty_enter_raw", sig = "tty_enter_raw :: proc(t: ^TTY) -> Error", brief = "Saves termios and enters raw mode on the Linux TTY."}
	_docs_ir_arr_479[6] = docs_ir.Api_Item{name = "tty_leave_raw", sig = "tty_leave_raw :: proc(t: ^TTY) -> Error", brief = "Restores the saved terminal mode."}
	_docs_ir_arr_479[7] = docs_ir.Api_Item{name = "tty_size", sig = "tty_size :: proc(t: ^TTY) -> (width, height: int, err: Error)", brief = "Queries the terminal grid size."}
	_docs_ir_arr_483[0] = docs_ir.Api_Item{name = "layout_split", sig = "layout_split :: proc(area: Rect, dir: Direction, constraints: []Constraint, out: []Rect, spacing := 0) -> (count: int, ok: bool)", brief = "Splits a rectangle by layout constraints."}
	_docs_ir_arr_483[1] = docs_ir.Api_Item{name = "block_render", sig = "block_render :: proc(s: ^term.Screen, area: Rect, blk: Block) -> (inner: Rect)", brief = "Draws a bordered block and returns its inner rectangle."}
	_docs_ir_arr_483[2] = docs_ir.Api_Item{name = "paragraph_render", sig = "paragraph_render :: proc(s: ^term.Screen, area: Rect, p: Paragraph)", brief = "Renders wrapped and aligned paragraph text."}
	_docs_ir_arr_483[3] = docs_ir.Api_Item{name = "list_render", sig = "list_render :: proc(s: ^term.Screen, area: Rect, list: List, state: ^List_State)", brief = "Renders a selectable list with scroll offset."}
	_docs_ir_arr_483[4] = docs_ir.Api_Item{name = "table_render", sig = "table_render :: proc(s: ^term.Screen, area: Rect, t: Table, state: ^Table_State)", brief = "Renders a selectable table with headers and columns."}
	_docs_ir_arr_483[5] = docs_ir.Api_Item{name = "tabs_render", sig = "tabs_render :: proc(s: ^term.Screen, area: Rect, tabs: Tabs)", brief = "Renders a tab bar."}
	_docs_ir_arr_483[6] = docs_ir.Api_Item{name = "gauge_render", sig = "gauge_render :: proc(s: ^term.Screen, area: Rect, g: Gauge)", brief = "Renders a proportional gauge."}
	_docs_ir_arr_483[7] = docs_ir.Api_Item{name = "text_prompt_init", sig = "text_prompt_init :: proc(p: ^Text_Prompt, prompt := \"\", password := false, validator: proc(value: string) -> bool = nil)", brief = "Initializes an inline text prompt state machine."}
	_docs_ir_arr_486[0] = docs_ir.Api_Item{name = "decode", sig = "decode :: proc(data: []u8, allocator := context.allocator) -> (Value, Error)", brief = "Decodes a complete strict bencoded value."}
	_docs_ir_arr_486[1] = docs_ir.Api_Item{name = "encode", sig = "encode :: proc(v: Value, allocator := context.allocator) -> ([]u8, Error)", brief = "Encodes a value as canonical bencode with sorted dict keys."}
	_docs_ir_arr_486[2] = docs_ir.Api_Item{name = "parse_torrent", sig = "parse_torrent :: proc(data: []u8, allocator := context.allocator) -> (Metainfo, Metainfo_Error)", brief = "Parses .torrent metainfo bytes into owned Metainfo."}
	_docs_ir_arr_486[3] = docs_ir.Api_Item{name = "parse_magnet", sig = "parse_magnet :: proc(uri: string, allocator := context.allocator) -> (Magnet, Magnet_Error)", brief = "Parses a magnet URI into a Magnet."}
	_docs_ir_arr_486[4] = docs_ir.Api_Item{name = "create_torrent", sig = "create_torrent :: proc(opts: Create_Torrent_Options, files: []Create_File, contents: [][]u8, allocator := context.allocator) -> ([]u8, Create_Error)", brief = "Creates a v1, v2, or hybrid .torrent in canonical bencode."}
	_docs_ir_arr_486[5] = docs_ir.Api_Item{name = "value_destroy", sig = "value_destroy :: proc(v: Value, allocator := context.allocator)", brief = "Frees a decoded bencode Value."}
	_docs_ir_arr_486[6] = docs_ir.Api_Item{name = "metainfo_destroy", sig = "metainfo_destroy :: proc(m: ^Metainfo, allocator := context.allocator)", brief = "Frees parsed torrent metadata."}
	_docs_ir_arr_486[7] = docs_ir.Api_Item{name = "magnet_destroy", sig = "magnet_destroy :: proc(m: ^Magnet, allocator := context.allocator)", brief = "Frees parsed magnet link fields."}
	_docs_ir_arr_490[0] = docs_ir.Api_Item{name = "tracker_http_announce", sig = "tracker_http_announce :: proc(base_url: string, req: Announce_Request, key: u32, tracker_id: []u8, allocator := context.allocator) -> (Announce_Response, Tracker_Error)", brief = "Performs an HTTP(S) tracker announce."}
	_docs_ir_arr_490[1] = docs_ir.Api_Item{name = "tracker_udp_announce", sig = "tracker_udp_announce :: proc(base_url: string, req: Announce_Request, key: u32, allocator := context.allocator) -> (Announce_Response, Tracker_Error)", brief = "Performs a UDP tracker announce."}
	_docs_ir_arr_490[2] = docs_ir.Api_Item{name = "parse_announce_response", sig = "parse_announce_response :: proc(data: []u8, allocator := context.allocator) -> (Announce_Response, Tracker_Error)", brief = "Parses a bencoded HTTP tracker announce response."}
	_docs_ir_arr_490[3] = docs_ir.Api_Item{name = "tracker_manager_init", sig = "tracker_manager_init :: proc(tiers: [][]string, seed: u64, allocator := context.allocator) -> (Tracker_Manager, Tracker_Error)", brief = "Initializes a tiered tracker manager from tracker URL tiers."}
	_docs_ir_arr_490[4] = docs_ir.Api_Item{name = "tracker_manager_next_action", sig = "tracker_manager_next_action :: proc(m: ^Tracker_Manager, now_secs: u64) -> Tracker_Manager_Action", brief = "Returns the next tracker action due at now_secs."}
	_docs_ir_arr_490[5] = docs_ir.Api_Item{name = "tracker_manager_on_success", sig = "tracker_manager_on_success :: proc(m: ^Tracker_Manager, resp: Announce_Response, now_secs: u64)", brief = "Records a successful announce and schedules the next interval."}
	_docs_ir_arr_490[6] = docs_ir.Api_Item{name = "tracker_manager_on_failure", sig = "tracker_manager_on_failure :: proc(m: ^Tracker_Manager, now_secs: u64)", brief = "Records a failure and applies tier backoff."}
	_docs_ir_arr_490[7] = docs_ir.Api_Item{name = "tracker_manager_shutdown", sig = "tracker_manager_shutdown :: proc(m: ^Tracker_Manager)", brief = "Queues Stopped for every contacted tracker."}
	_docs_ir_arr_494[0] = docs_ir.Api_Item{name = "node_init", sig = "node_init :: proc(node: ^Node, id: Node_Id, bind: Address, query_timeout: time.Duration, allocator := context.allocator) -> (bound: Address, ok: bool)", brief = "Initializes a DHT node and binds its IPv4 UDP socket."}
	_docs_ir_arr_494[1] = docs_ir.Api_Item{name = "node_close", sig = "node_close :: proc(node: ^Node)", brief = "Closes sockets and frees node state."}
	_docs_ir_arr_494[2] = docs_ir.Api_Item{name = "node_bootstrap", sig = "node_bootstrap :: proc(node: ^Node, options: Bootstrap_Options) -> (good: int, ok: bool)", brief = "Runs bootstrap resolution and initial routing-table fill."}
	_docs_ir_arr_494[3] = docs_ir.Api_Item{name = "node_handle_packet", sig = "node_handle_packet :: proc(node: ^Node, packet: []u8, from: Address) -> bool", brief = "Feeds one received KRPC packet to the node."}
	_docs_ir_arr_494[4] = docs_ir.Api_Item{name = "node_serve_once", sig = "node_serve_once :: proc(node: ^Node) -> bool", brief = "Handles one polling step for query traffic."}
	_docs_ir_arr_494[5] = docs_ir.Api_Item{name = "node_get_peers", sig = "node_get_peers :: proc(node: ^Node, hash: Node_Id, seeds: []Contact, timeout: time.Duration, out_peers: ^[]Address, allocator := context.allocator) -> bool", brief = "Runs an iterative get_peers lookup and returns discovered peers."}
	_docs_ir_arr_494[6] = docs_ir.Api_Item{name = "node_announce", sig = "node_announce :: proc(node: ^Node, hash: Node_Id, port: u16, seeds: []Contact, timeout: time.Duration) -> (acknowledged: int, ok: bool)", brief = "Announces a torrent port to the closest DHT nodes."}
	_docs_ir_arr_494[7] = docs_ir.Api_Item{name = "node_find_closest", sig = "node_find_closest :: proc(node: ^Node, target: Node_Id, seeds: []Contact, timeout: time.Duration) -> bool", brief = "Runs an iterative find_node lookup for a target id."}
	_docs_ir_arr_497[0] = docs_ir.Api_Item{name = "parse_hls_playlist", sig = "parse_hls_playlist :: proc(base, text: string, allocator := context.allocator) -> (playlist: Playlist, err: Error)", brief = "Parses an HLS master or media playlist."}
	_docs_ir_arr_497[1] = docs_ir.Api_Item{name = "parse_mpd", sig = "parse_mpd :: proc(manifest, text: string, allocator := context.allocator) -> (mpd: Mpd, err: Error)", brief = "Parses a DASH MPD manifest."}
	_docs_ir_arr_497[2] = docs_ir.Api_Item{name = "detect_page_menus", sig = "detect_page_menus :: proc(page_url: string, scripts: []string, target_id: string, target_code: string, allocator := context.allocator) -> [dynamic]Video_Menu", brief = "Detects all video menus for a page from its script payloads."}
	_docs_ir_arr_497[3] = docs_ir.Api_Item{name = "detect_page_scripts", sig = "detect_page_scripts :: proc(page_url: string, scripts: []string, allocator := context.allocator) -> (menu: Video_Menu, ok: bool, err: Error)", brief = "Detects the first video menu for a page."}
	_docs_ir_arr_497[4] = docs_ir.Api_Item{name = "detect_media_body", sig = "detect_media_body :: proc(url: string, body: string, config: ^Panel_Config, allocator := context.allocator) -> (menu: Video_Menu, ok: bool, err: Error)", brief = "Turns an HLS or DASH body into a video menu."}
	_docs_ir_arr_501[0] = docs_ir.Api_Item{name = "video_id_from_url", sig = "video_id_from_url :: proc(url: string) -> (string, bool)", brief = "Extracts the YouTube video ID from a URL."}
	_docs_ir_arr_501[1] = docs_ir.Api_Item{name = "resolve_video", sig = "resolve_video :: proc(page: Page_Data, options: Resolve_Options, allocator: runtime.Allocator) -> (Yt_Video, Youtube_Error)", brief = "Resolves page data through watch page and InnerTube steps."}
}

@(private)
_docs_ir_init_20 :: proc "contextless"() {
	_docs_ir_arr_501[2] = docs_ir.Api_Item{name = "solve_batch", sig = "solve_batch :: proc(solver: Solver_Context, player_js: string, tasks: []Solver_Task, allocator: runtime.Allocator) -> ([]Solver_Result, Youtube_Error)", brief = "Evaluates player challenge scripts through the supplied Js_Eval_Hook."}
	_docs_ir_arr_505[0] = docs_ir.Api_Item{name = "solver_create", sig = "solver_create :: proc(config: js.Config = {}, allocator := context.allocator) -> (solver: ^Solver, ok: bool)", brief = "Creates a solver owning one configured QuickJS engine."}
	_docs_ir_arr_505[1] = docs_ir.Api_Item{name = "solver_destroy", sig = "solver_destroy :: proc(solver: ^Solver)", brief = "Destroys the solver and its engine."}
	_docs_ir_arr_505[2] = docs_ir.Api_Item{name = "make_context", sig = "make_context :: proc(solver: ^Solver) -> youtube.Solver_Context", brief = "Wraps a solver as a youtube.Solver_Context."}
	_docs_ir_arr_505[3] = docs_ir.Api_Item{name = "js_eval_hook", sig = "js_eval_hook :: proc(ctx: rawptr, script: string, allocator: runtime.Allocator) -> (result: string, ok: bool)", brief = "Evaluates one patched-player script with js.engine_eval_string."}
	_docs_ir_arr_508[0] = docs_ir.Api_Item{name = "input_file", sig = "input_file :: proc(path: string, allocator := context.allocator) -> (input: Input, err: Error)", brief = "Opens one or a concatenated sequence of input files."}
	_docs_ir_arr_508[1] = docs_ir.Api_Item{name = "input_free", sig = "input_free :: proc(input: Input, allocator := context.allocator)", brief = "Frees input resources."}
	_docs_ir_arr_508[2] = docs_ir.Api_Item{name = "probe_input", sig = "probe_input :: proc(input: Input, allocator := context.allocator) -> (format: Format, err: Error)", brief = "Sniffs the container format of an input."}
	_docs_ir_arr_508[3] = docs_ir.Api_Item{name = "concat_reader_open", sig = "concat_reader_open :: proc(input: Input, allocator := context.allocator) -> (reader: Concat_Reader, err: Error)", brief = "Opens a sequential reader over concatenated input parts."}
	_docs_ir_arr_508[4] = docs_ir.Api_Item{name = "concat_reader_close", sig = "concat_reader_close :: proc(reader: ^Concat_Reader)", brief = "Closes a concatenated input reader."}
	_docs_ir_arr_508[5] = docs_ir.Api_Item{name = "mux_mkv", sig = "mux_mkv :: proc(video: Input, audio: Maybe(Input), out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error)", brief = "Remuxes video and optional audio to Matroska."}
	_docs_ir_arr_508[6] = docs_ir.Api_Item{name = "mux_mkv_with", sig = "mux_mkv_with :: proc(video: Input, audio: Maybe(Input), subtitles: []Subtitle_Track, out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error)", brief = "Remuxes video, optional audio, and subtitle tracks to Matroska."}
	_docs_ir_arr_508[7] = docs_ir.Api_Item{name = "mux_ts", sig = "mux_ts :: proc(video: Input, audio: Input, out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error)", brief = "Remuxes video and audio to MPEG-TS."}
	_docs_ir_arr_512[0] = docs_ir.Api_Item{name = "derive_thumbnail_url", sig = "derive_thumbnail_url :: proc(page_url: string, allocator: mem.Allocator = context.allocator) -> (string, Error)", brief = "Derives a thumbnail URL from a page URL."}
	_docs_ir_arr_512[1] = docs_ir.Api_Item{name = "fetch_and_store", sig = "fetch_and_store :: proc(cache_dir: string, download_id: u64, url: string, allocator: mem.Allocator = context.allocator) -> Error", brief = "Fetches a thumbnail once and stores it atomically in the cache."}
	_docs_ir_arr_512[2] = docs_ir.Api_Item{name = "load_thumbnail", sig = "load_thumbnail :: proc(cache_dir: string, download_id: u64, allocator: mem.Allocator = context.allocator) -> (gfx_image.Canvas_Image, bool, Error)", brief = "Loads and decodes a cached thumbnail."}
	_docs_ir_arr_512[3] = docs_ir.Api_Item{name = "delete_thumbnail", sig = "delete_thumbnail :: proc(cache_dir: string, download_id: u64, allocator: mem.Allocator = context.allocator) -> Error", brief = "Deletes a cached thumbnail file."}
	_docs_ir_arr_512[4] = docs_ir.Api_Item{name = "encode_image", sig = "encode_image :: proc(img: gfx_image.Canvas_Image, allocator: mem.Allocator = context.allocator) -> ([]u8, Error)", brief = "Encodes a canvas image into the compact cache format."}
	_docs_ir_arr_512[5] = docs_ir.Api_Item{name = "decode_cached", sig = "decode_cached :: proc(data: []u8, allocator: mem.Allocator = context.allocator) -> (gfx_image.Canvas_Image, Error)", brief = "Decodes cached image bytes."}
	_docs_ir_arr_515[0] = docs_ir.Api_Item{name = "normalize", sig = "normalize :: proc(address: string, allocator := context.allocator) -> (string, Batch_Error)", brief = "Trims an address and prepends http:// when needed."}
	_docs_ir_arr_515[1] = docs_ir.Api_Item{name = "name_pattern", sig = "name_pattern :: proc(name: string, allocator := context.allocator) -> (string, Batch_Error)", brief = "Derives the file-name pattern from a batch address."}
	_docs_ir_arr_515[2] = docs_ir.Api_Item{name = "batch_url", sig = "batch_url :: proc(b: Batch, allocator := context.allocator) -> (string, Batch_Error)", brief = "Returns the normalized address used for downloading."}
	_docs_ir_arr_515[3] = docs_ir.Api_Item{name = "check", sig = "check :: proc(b: Batch) -> Batch_Error", brief = "Validates address, wildcard, and range count without allocation."}
	_docs_ir_arr_515[4] = docs_ir.Api_Item{name = "items", sig = "items :: proc(b: Batch, allocator := context.allocator) -> ([]Item, Batch_Error)", brief = "Expands every wildcard replacement into owned items."}
	_docs_ir_arr_515[5] = docs_ir.Api_Item{name = "destroy_items", sig = "destroy_items :: proc(list: []Item, allocator := context.allocator)", brief = "Frees items and their strings."}
	_docs_ir_arr_515[6] = docs_ir.Api_Item{name = "preview", sig = "preview :: proc(b: Batch, allocator := context.allocator) -> (Preview, Batch_Error)", brief = "Builds first, second, and last preview addresses."}
	_docs_ir_arr_515[7] = docs_ir.Api_Item{name = "destroy_preview", sig = "destroy_preview :: proc(p: Preview, allocator := context.allocator)", brief = "Frees preview strings."}
	_docs_ir_arr_518[0] = docs_ir.Api_Item{name = "pool_make", sig = "pool_make :: proc(config: Config, allocator := context.allocator) -> (pool: ^Pool, err: Error)", brief = "Allocates and initializes a task pool."}
	_docs_ir_arr_518[1] = docs_ir.Api_Item{name = "pool_storage_size", sig = "pool_storage_size :: proc(config: Config) -> (bytes: int, err: Error)", brief = "Computes caller storage size for pool_init_into."}
	_docs_ir_arr_518[2] = docs_ir.Api_Item{name = "pool_init_into", sig = "pool_init_into :: proc(pool: ^Pool, storage: []u8, config: Config) -> Error", brief = "Initializes a pool over caller-owned storage."}
	_docs_ir_arr_518[3] = docs_ir.Api_Item{name = "submit", sig = "submit :: proc(pool: ^Pool, job: Job_Proc, user_data: rawptr) -> (id: Job_Id, err: Error)", brief = "Submits a normal-priority job without blocking."}
	_docs_ir_arr_518[4] = docs_ir.Api_Item{name = "submit_with", sig = "submit_with :: proc(pool: ^Pool, job: Job_Proc, user_data: rawptr, options: Submit_Options = Submit_Options{}) -> (id: Job_Id, err: Error)", brief = "Submits a job with priority or backpressure options."}
	_docs_ir_arr_518[5] = docs_ir.Api_Item{name = "cancel", sig = "cancel :: proc(pool: ^Pool, id: Job_Id) -> bool", brief = "Cancels a queued job or signals a running job."}
	_docs_ir_arr_518[6] = docs_ir.Api_Item{name = "pump", sig = "pump :: proc(pool: ^Pool, max_jobs: int = -1) -> int", brief = "Runs queued jobs on the calling thread for inline pools."}
	_docs_ir_arr_518[7] = docs_ir.Api_Item{name = "publish_result", sig = "publish_result :: proc(ctx: ^Job_Ctx, data: rawptr, size: int) -> bool", brief = "Publishes an owned result from inside a job."}
	_docs_ir_arr_518[8] = docs_ir.Api_Item{name = "publish_progress", sig = "publish_progress :: proc(ctx: ^Job_Ctx, permille: u32) -> bool", brief = "Publishes coalesced job progress in permille."}
	_docs_ir_arr_518[9] = docs_ir.Api_Item{name = "next_result", sig = "next_result :: proc(pool: ^Pool) -> (Result, bool)", brief = "Drains the next result or progress record."}
	_docs_ir_arr_518[10] = docs_ir.Api_Item{name = "release_result", sig = "release_result :: proc(pool: ^Pool, rec: Result)", brief = "Releases a result record back to the pool."}
	_docs_ir_arr_518[11] = docs_ir.Api_Item{name = "shutdown", sig = "shutdown :: proc(pool: ^Pool)", brief = "Stops accepting new submissions while draining existing work."}
	_docs_ir_arr_518[12] = docs_ir.Api_Item{name = "destroy", sig = "destroy :: proc(pool: ^Pool)", brief = "Joins workers and frees pool resources."}
	_docs_ir_arr_518[13] = docs_ir.Api_Item{name = "parallel_for", sig = "parallel_for :: proc(pool: ^Pool, count: int, work: Parallel_For_Proc, data: rawptr) -> Error", brief = "Runs indexed work chunks in parallel through the pool."}
	_docs_ir_arr_521[0] = docs_ir.Api_Item{name = "nfd", sig = "nfd :: proc(s: string, allocator := context.allocator) -> (string, Error)", brief = "Normalizes text to NFD."}
	_docs_ir_arr_521[1] = docs_ir.Api_Item{name = "nfc", sig = "nfc :: proc(s: string, allocator := context.allocator) -> (string, Error)", brief = "Normalizes text to NFC."}
	_docs_ir_arr_521[2] = docs_ir.Api_Item{name = "nfkd", sig = "nfkd :: proc(s: string, allocator := context.allocator) -> (string, Error)", brief = "Normalizes text to NFKD compatibility decomposition."}
	_docs_ir_arr_521[3] = docs_ir.Api_Item{name = "nfkc", sig = "nfkc :: proc(s: string, allocator := context.allocator) -> (string, Error)", brief = "Normalizes text to NFKC compatibility composition."}
	_docs_ir_arr_521[4] = docs_ir.Api_Item{name = "is_nfkd", sig = "is_nfkd :: proc(s: string) -> bool", brief = "Quick-checks whether text is already NFKD."}
	_docs_ir_arr_521[5] = docs_ir.Api_Item{name = "normalizer_init", sig = "normalizer_init :: proc(n: ^Normalizer, out: ^strings.Builder, form: Form, allocator := context.allocator) -> Error", brief = "Initializes a streaming normalizer writing to a builder."}
	_docs_ir_arr_521[6] = docs_ir.Api_Item{name = "normalizer_write_string", sig = "normalizer_write_string :: proc(n: ^Normalizer, s: string) -> Error", brief = "Feeds a string chunk into the streaming normalizer."}
}

@(private)
_docs_ir_init_21 :: proc "contextless"() {
	_docs_ir_arr_521[7] = docs_ir.Api_Item{name = "normalizer_finish", sig = "normalizer_finish :: proc(n: ^Normalizer) -> Error", brief = "Flushes remaining pending runes and finishes normalization."}
	_docs_ir_arr_524[0] = docs_ir.Api_Item{name = "get", sig = "get :: proc(catalog: Catalog, lang: int, key: int) -> string", brief = "Resolves a text following the language fallback chain."}
	_docs_ir_arr_524[1] = docs_ir.Api_Item{name = "get_plural", sig = "get_plural :: proc(catalog: Catalog, lang: int, key: int, n: i64) -> string", brief = "Selects the plural form for an integer count."}
	_docs_ir_arr_524[2] = docs_ir.Api_Item{name = "resolve_chain", sig = "resolve_chain :: proc(catalog: Catalog, tag: string) -> (Lang_Chain, bool)", brief = "Resolves a reusable fallback chain for a locale tag."}
	_docs_ir_arr_524[3] = docs_ir.Api_Item{name = "lang_from_code", sig = "lang_from_code :: proc(catalog: Catalog, tag: string) -> (int, bool)", brief = "Finds a language index by exact or primary subtag match."}
	_docs_ir_arr_524[4] = docs_ir.Api_Item{name = "lang_info", sig = "lang_info :: proc(catalog: Catalog, lang: int) -> Lang_Info", brief = "Returns code, native name, and RTL metadata for a language."}
	_docs_ir_arr_524[5] = docs_ir.Api_Item{name = "plural_category_for_code", sig = "plural_category_for_code :: proc(code: string, n: i64) -> Plural_Category", brief = "Computes the CLDR plural category for an integer count and code."}
	_docs_ir_arr_524[6] = docs_ir.Api_Item{name = "format_into", sig = "format_into :: proc(dst: []u8, template: string, params: []Placeholder) -> (string, bool)", brief = "Expands {name} placeholders into a caller buffer."}
	_docs_ir_arr_524[7] = docs_ir.Api_Item{name = "format_catalog_into", sig = "format_catalog_into :: proc(dst: []u8, catalog: Catalog, lang: int, key: int, params: []Placeholder) -> (string, bool)", brief = "Resolves a catalog text and formats placeholders in one call."}
	_docs_ir_arr_527[0] = docs_ir.Api_Item{name = "engine_create", sig = "engine_create :: proc(config: Config = {}, allocator := context.allocator) -> (^Engine, Js_Error)", brief = "Creates a sandboxed QuickJS engine with the supplied limits."}
	_docs_ir_arr_527[1] = docs_ir.Api_Item{name = "engine_destroy", sig = "engine_destroy :: proc(eng: ^Engine)", brief = "Destroys an engine and frees its runtime and tables."}
	_docs_ir_arr_527[2] = docs_ir.Api_Item{name = "engine_eval_string", sig = "engine_eval_string :: proc(eng: ^Engine, source: string, allocator := context.allocator) -> (string, Js_Error)", brief = "Evaluates JavaScript source and returns an owned result string."}
	_docs_ir_arr_527[3] = docs_ir.Api_Item{name = "engine_call", sig = "engine_call :: proc(eng: ^Engine, name: string, args: []string, allocator := context.allocator) -> (string, Js_Error)", brief = "Calls a global JavaScript function with string arguments."}
	_docs_ir_arr_527[4] = docs_ir.Api_Item{name = "engine_set_global_string", sig = "engine_set_global_string :: proc(eng: ^Engine, name: string, value: string) -> Js_Error", brief = "Sets a global string property."}
	_docs_ir_arr_527[5] = docs_ir.Api_Item{name = "engine_set_global_function", sig = "engine_set_global_function :: proc(eng: ^Engine, name: string, fn: Host_Proc, user: rawptr = nil, length: int = 0) -> Js_Error", brief = "Registers an Odin host function callable from JavaScript."}
	_docs_ir_arr_527[6] = docs_ir.Api_Item{name = "engine_set_timeout_ms", sig = "engine_set_timeout_ms :: proc(eng: ^Engine, timeout_ms: i64)", brief = "Sets the wall-clock evaluation timeout."}
	_docs_ir_arr_527[7] = docs_ir.Api_Item{name = "engine_set_memory_limit", sig = "engine_set_memory_limit :: proc(eng: ^Engine, bytes: uint)", brief = "Sets the heap memory limit."}
	_docs_ir_arr_527[8] = docs_ir.Api_Item{name = "engine_last_error_message", sig = "engine_last_error_message :: proc(eng: ^Engine) -> string", brief = "Returns the last exception message owned by the engine."}
	_docs_ir_arr_530[0] = docs_ir.Api_Item{name = "install", sig = "install :: proc(data_dir: string, process_label: string, mirror_stderr: bool, allocator := context.allocator) -> (logger: log.Logger, state: ^Data, ok: bool)", brief = "Installs the legacy app logger and optional stderr mirror."}
	_docs_ir_arr_530[1] = docs_ir.Api_Item{name = "install_with_options", sig = "install_with_options :: proc(data_dir: string, mirror_stderr: bool, options: Options, allocator := context.allocator) -> (logger: log.Logger, state: ^Data, ok: bool)", brief = "Installs a logger with custom file name, label, level, format, and outputs."}
	_docs_ir_arr_530[2] = docs_ir.Api_Item{name = "write_start", sig = "write_start :: proc(state: ^Data)", brief = "Writes a process start line."}
	_docs_ir_arr_530[3] = docs_ir.Api_Item{name = "write_exit", sig = "write_exit :: proc(state: ^Data, code: int)", brief = "Writes a process exit line with the exit code."}
	_docs_ir_arr_530[4] = docs_ir.Api_Item{name = "destroy", sig = "destroy :: proc(state: ^Data)", brief = "Closes outputs and frees logger state."}
	_docs_ir_arr_530[5] = docs_ir.Api_Item{name = "info_fields", sig = "info_fields :: proc(state: ^Data, text: string, fields: []Field, location := #caller_location)", brief = "Logs an INFO line with structured fields."}
	_docs_ir_arr_530[6] = docs_ir.Api_Item{name = "field_str", sig = "field_str :: proc(key: string, value: string) -> Field", brief = "Builds a string structured field."}
	_docs_ir_arr_530[7] = docs_ir.Api_Item{name = "output_file", sig = "output_file :: proc(format: Line_Format) -> Output", brief = "Returns a file output descriptor with the given line format."}
	_docs_ir_arr_530[8] = docs_ir.Api_Item{name = "output_stderr", sig = "output_stderr :: proc(format: Line_Format) -> Output", brief = "Returns a stderr output descriptor with the given line format."}
	_docs_ir_arr_530[9] = docs_ir.Api_Item{name = "redact_url", sig = "redact_url :: proc(url: string, buf: []byte) -> string", brief = "Returns scheme, host, and path only, dropping query and fragment."}
	_docs_ir_arr_531[0] = docs_ir.Package_Spec{import_path = "onaz:pack", name = "pack", path = "lib/pack", brief = "Single-config cross-platform application packager with YAML compose loading and Linux/Windows artifact runners.", status = "stable", guide = "pack", example = "import \"onaz:pack\"\n\nlc, _ := pack.load_yaml_file(\"pack.yml\")\ndefer pack.loaded_config_destroy(&lc)\nlrep, _ := pack.run_linux(&lc.config)\ndefer pack.run_report_destroy(&lrep)\nwrep, _ := pack.run_windows(&lc.config)\ndefer pack.run_report_destroy(&wrep)\n", wasm_safe = false, platforms = _docs_ir_arr_454[:], depends = _docs_ir_arr_455[:], highlights = _docs_ir_arr_456[:], api = _docs_ir_arr_457[:]}
	_docs_ir_arr_531[1] = docs_ir.Package_Spec{import_path = "onaz:pack/core", name = "pack_core", path = "lib/pack/core", brief = "Low-level packaging primitives: hashes, build IDs, tar/ar/cpio writers, compression, glibc scanning, and manifests.", status = "stable", guide = "pack", example = "import core \"onaz:pack/core\"\n\ndigest := core.sha256_bytes(data)\nhex, err := core.sha256_hex(data)\ndefer delete(hex)\n_ = digest; _ = err\n", wasm_safe = false, platforms = _docs_ir_arr_458[:], highlights = _docs_ir_arr_459[:], api = _docs_ir_arr_460[:]}
	_docs_ir_arr_531[2] = docs_ir.Package_Spec{import_path = "onaz:pack/squashfs", name = "pack_squashfs", path = "lib/pack/squashfs", brief = "Pure-Odin SquashFS v4.0 image writer using zlib compression.", status = "stable", guide = "pack", example = "import squashfs \"onaz:pack/squashfs\"\nimport pack \"onaz:pack/core\"\n\nimg, err := squashfs.build(entries, pack.DEFAULT_MTIME, context.allocator)\nif err == nil { defer delete(img) }\n", wasm_safe = false, platforms = _docs_ir_arr_461[:], depends = _docs_ir_arr_462[:], highlights = _docs_ir_arr_463[:], api = _docs_ir_arr_464[:]}
	_docs_ir_arr_531[3] = docs_ir.Package_Spec{import_path = "onaz:pack/linux", name = "pack_linux", path = "lib/pack/linux", brief = "App-agnostic Linux package and installer builders for deb, rpm, pacman, tarballs, run, AppImage, and install scripts.", status = "stable", guide = "pack", example = "import \"onaz:pack/linux\"\n\nres, err := linux.build_deb(info, files, opts, out_dir)\nif err == nil {\n    // res.path is the produced artifact\n    _ = res\n}\n", wasm_safe = false, platforms = _docs_ir_arr_465[:], depends = _docs_ir_arr_466[:], highlights = _docs_ir_arr_467[:], api = _docs_ir_arr_468[:]}
	_docs_ir_arr_531[4] = docs_ir.Package_Spec{import_path = "onaz:pack/windows", name = "pack_windows", path = "lib/pack/windows", brief = "Pure-Odin Windows Installer (.msi) builder plus PowerShell 7 install script generation.", status = "stable", guide = "pack", example = "import \"onaz:pack/windows\"\n\nres, err := windows.build_msi(info, files, opts, out_dir)\nif err == nil {\n    // res.path is the produced .msi\n    _ = res\n}\n", wasm_safe = false, platforms = _docs_ir_arr_469[:], depends = _docs_ir_arr_470[:], highlights = _docs_ir_arr_471[:], api = _docs_ir_arr_472[:]}
	_docs_ir_arr_531[5] = docs_ir.Package_Spec{import_path = "onaz:pack/setup_ui", name = "pack_setup_ui", path = "lib/pack/setup_ui", brief = "Customizable two-column graphical installer wizard built on the Onaz UI stack.", status = "stable", guide = "pack", example = "import setup \"onaz:pack/setup_ui\"\n\nstate: setup.Wizard_State\nsetup.wizard_state_init(&state, install_dir)\nok := setup.run_window(cfg, &state, callbacks, &th, text_iface)\n_ = ok\n", wasm_safe = false, platforms = _docs_ir_arr_473[:], depends = _docs_ir_arr_474[:], highlights = _docs_ir_arr_475[:], api = _docs_ir_arr_476[:]}
	_docs_ir_arr_531[6] = docs_ir.Package_Spec{import_path = "onaz:term", name = "term", path = "lib/term", brief = "Terminal core with double-buffered grapheme screen, diff renderer, sans-I/O input parser, and Linux TTY driver.", status = "stable", guide = "", example = "import \"onaz:term\"\n\ns: term.Screen\nif err := term.screen_init(&s, 80, 24); err != nil { return }\ndefer term.screen_destroy(&s)\nout: [4096]u8\nn, rerr := term.render_diff(&s, out[:])\n_ = n; _ = rerr\n", wasm_safe = false, platforms = _docs_ir_arr_477[:], highlights = _docs_ir_arr_478[:], api = _docs_ir_arr_479[:]}
	_docs_ir_arr_531[7] = docs_ir.Package_Spec{import_path = "onaz:term/widget", name = "widget", path = "lib/term/widget", brief = "Sans-I/O terminal widgets, layout constraints, and line prompts over both terminal screen buffers.", status = "stable", guide = "", example = "import \"onaz:term\"\nimport widget \"onaz:term/widget\"\n\ns: term.Screen\n_ = term.screen_init(&s, 80, 24)\ndefer term.screen_destroy(&s)\narea := widget.Rect{w = 80, h = 24}\ninner := widget.block_render(&s, area, widget.Block{title = \"Status\"})\ncols: [2]widget.Rect\n_, _ = widget.layout_split(inner, .Horizontal, []widget.Constraint{widget.Fill{}, widget.Length(12)}, cols[:])\nwidget.paragraph_render(&s, cols[0], widget.Paragraph{text = \"Ready\"})\n", wasm_safe = false, platforms = _docs_ir_arr_480[:], depends = _docs_ir_arr_481[:], highlights = _docs_ir_arr_482[:], api = _docs_ir_arr_483[:]}
	_docs_ir_arr_531[8] = docs_ir.Package_Spec{import_path = "onaz:bittorrent/bencode", name = "bencode", path = "lib/bittorrent/bencode", brief = "Strict bencode, .torrent metainfo parsing, hybrid v2 construction, and magnet links.", status = "stable", guide = "", example = "import \"onaz:bittorrent/bencode\"\n\nv, err := bencode.decode(data)\nif err == nil { defer bencode.value_destroy(v) }\nmeta, merr := bencode.parse_torrent(torrent_bytes)\nif merr == nil { defer bencode.metainfo_destroy(&meta) }\n", wasm_safe = false, platforms = _docs_ir_arr_484[:], highlights = _docs_ir_arr_485[:], api = _docs_ir_arr_486[:]}
	_docs_ir_arr_531[9] = docs_ir.Package_Spec{import_path = "onaz:bittorrent/tracker", name = "tracker", path = "lib/bittorrent/tracker", brief = "HTTP(S) and UDP tracker announce/scrape with a tiered pure-state tracker manager.", status = "stable", guide = "", example = "import \"onaz:bittorrent/tracker\"\n\nm, err := tracker.tracker_manager_init(tiers, 1)\nif err != nil { return }\ndefer tracker.tracker_manager_shutdown(&m)\naction := tracker.tracker_manager_next_action(&m, now_secs)\n_ = action\n", wasm_safe = false, platforms = _docs_ir_arr_487[:], depends = _docs_ir_arr_488[:], highlights = _docs_ir_arr_489[:], api = _docs_ir_arr_490[:]}
	_docs_ir_arr_531[10] = docs_ir.Package_Spec{import_path = "onaz:bittorrent/dht", name = "dht", path = "lib/bittorrent/dht", brief = "BEP-5 and BEP-32 IPv6 Kademlia DHT with KRPC codec, routing tables, tokens, and BEP-44 item storage.", status = "stable", guide = "", example = "import \"onaz:bittorrent/dht\"\n\nnode: dht.Node\nbound, ok := dht.node_init(&node, id, dht.loopback_address(6881), 5 * time.Second)\nif !ok { return }\ndefer dht.node_close(&node)\n_ = bound\n", wasm_safe = false, platforms = _docs_ir_arr_491[:], depends = _docs_ir_arr_492[:], highlights = _docs_ir_arr_493[:], api = _docs_ir_arr_494[:]}
	_docs_ir_arr_531[11] = docs_ir.Package_Spec{import_path = "onaz:download/detect", name = "detect", path = "lib/download/detect", brief = "Pure-Odin HLS/DASH manifest parsers and site media detection and menu builders.", status = "stable", guide = "", example = "import \"onaz:download/detect\"\n\nplaylist, err := detect.parse_hls_playlist(base_url, manifest_text, context.allocator)\nif err == nil {\n    defer detect.playlist_destroy(playlist)\n}\n_ = playlist\n", wasm_safe = false, platforms = _docs_ir_arr_495[:], highlights = _docs_ir_arr_496[:], api = _docs_ir_arr_497[:]}
	_docs_ir_arr_531[12] = docs_ir.Package_Spec{import_path = "onaz:download/detect/youtube", name = "youtube", path = "lib/download/detect/youtube", brief = "YouTube URL parsing, Innertube resolution, itag tables, captions, and JS challenge solver scripts.", status = "stable", guide = "", example = "import \"onaz:download/detect/youtube\"\n\nid, ok := youtube.video_id_from_url(page_url)\nif ok {\n    // fetch Page_Data with onaz:net/http, then call youtube.resolve_video\n    _ = id\n}\n", wasm_safe = false, platforms = _docs_ir_arr_498[:], depends = _docs_ir_arr_499[:], highlights = _docs_ir_arr_500[:], api = _docs_ir_arr_501[:]}
	_docs_ir_arr_531[13] = docs_ir.Package_Spec{import_path = "onaz:download/detect/youtube/jsdecipher", name = "jsdecipher", path = "lib/download/detect/youtube/jsdecipher", brief = "Ready-made onaz:js-backed Js_Eval_Hook for the YouTube challenge solver.", status = "stable", guide = "", example = "import jsdecipher \"onaz:download/detect/youtube/jsdecipher\"\n\nsolver, ok := jsdecipher.solver_create()\nif ok {\n    defer jsdecipher.solver_destroy(solver)\n    options.solver = jsdecipher.make_context(solver)\n}\n", wasm_safe = false, platforms = _docs_ir_arr_502[:], depends = _docs_ir_arr_503[:], highlights = _docs_ir_arr_504[:], api = _docs_ir_arr_505[:]}
	_docs_ir_arr_531[14] = docs_ir.Package_Spec{import_path = "onaz:download/mux", name = "mux", path = "lib/download/mux", brief = "Streaming MP4, TS, and Matroska demux/remux foundation with concatenated inputs, subtitles, and progress.", status = "stable", guide = "", example = "import \"onaz:download/mux\"\n\ninput, err := mux.input_file(\"video.mp4\")\nif err != nil { return }\ndefer mux.input_free(input)\nformat, perr := mux.probe_input(input)\nif perr != nil { return }\nreader, rerr := mux.concat_reader_open(input)\nif rerr != nil { return }\ndefer mux.concat_reader_close(&reader)\n_ = format\n", wasm_safe = false, platforms = _docs_ir_arr_506[:], highlights = _docs_ir_arr_507[:], api = _docs_ir_arr_508[:]}
	_docs_ir_arr_531[15] = docs_ir.Package_Spec{import_path = "onaz:download/thumbnail", name = "thumbnail", path = "lib/download/thumbnail", brief = "Fetches, decodes, shrinks, and caches site thumbnails for downloads.", status = "stable", guide = "", example = "import \"onaz:download/thumbnail\"\n\nurl, err := thumbnail.derive_thumbnail_url(page_url)\nif err == nil {\n    defer delete(url)\n    serr := thumbnail.fetch_and_store(cache_dir, download_id, url)\n    _ = serr\n}\n", wasm_safe = false, platforms = _docs_ir_arr_509[:], depends = _docs_ir_arr_510[:], highlights = _docs_ir_arr_511[:], api = _docs_ir_arr_512[:]}
	_docs_ir_arr_531[16] = docs_ir.Package_Spec{import_path = "onaz:download/batch", name = "batch", path = "lib/download/batch", brief = "Pure-Odin batch download URL expansion with numeric or letter wildcards and previews.", status = "stable", guide = "", example = "import \"onaz:download/batch\"\n\nb := batch.Batch{address = \"http://site/img*.jpg\", range = batch.Numbers{from = 1, to = 10, width = 3}}\nlist, err := batch.items(b, context.allocator)\nif err == nil { defer batch.destroy_items(list, context.allocator) }\n", wasm_safe = false, platforms = _docs_ir_arr_513[:], highlights = _docs_ir_arr_514[:], api = _docs_ir_arr_515[:]}
	_docs_ir_arr_531[17] = docs_ir.Package_Spec{import_path = "onaz:task", name = "task", path = "lib/task", brief = "Bounded inline or threaded task pool with ordered results, coalesced progress, cancellation, and wake callbacks.", status = "stable", guide = "", example = "import task \"onaz:task\"\n\nconfig := task.Config{\n    workers = 0, submit_capacity = 16, result_capacity = 64, max_result_bytes = 256,\n    wake = my_wake_proc, wake_ctx = &state,\n}\npool, err := task.pool_make(config)\nif err == nil {\n    defer task.destroy(pool)\n    id, serr := task.submit(pool, my_job, &ctx)\n    _ = task.pump(pool)\n    _ = id; _ = serr\n}\n", wasm_safe = false, platforms = _docs_ir_arr_516[:], highlights = _docs_ir_arr_517[:], api = _docs_ir_arr_518[:]}
	_docs_ir_arr_531[18] = docs_ir.Package_Spec{import_path = "onaz:text/unicode_norm", name = "unicode_norm", path = "lib/text/unicode_norm", brief = "Pure-Odin Unicode 17.0.0 normalization with NFD, NFC, NFKD, and NFKC forms.", status = "stable", guide = "", example = "import \"onaz:text/unicode_norm\"\n\nnormalized, err := unicode_norm.nfc(input, context.allocator)\nif err == nil {\n    defer delete(normalized)\n}\n_ = normalized\n", wasm_safe = true, platforms = _docs_ir_arr_519[:], highlights = _docs_ir_arr_520[:], api = _docs_ir_arr_521[:]}
	_docs_ir_arr_531[19] = docs_ir.Package_Spec{import_path = "onaz:i18n", name = "onaz_i18n", path = "lib/i18n", brief = "Build-time i18n runtime for packed string catalogs with fallback chains, CLDR plurals, and placeholders.", status = "stable", guide = "", example = "import i18n \"onaz:i18n\"\n\ntext := i18n.get(catalog, lang, key)\nbuf: [128]u8\nline, ok := i18n.format_catalog_into(buf[:], catalog, lang, key, []i18n.Placeholder{{\"size\", \"1.2 MB\"}})\n_ = text; _ = line; _ = ok\n", wasm_safe = false, platforms = _docs_ir_arr_522[:], highlights = _docs_ir_arr_523[:], api = _docs_ir_arr_524[:]}
}

@(private)
_docs_ir_init_22 :: proc "contextless"() {
	_docs_ir_arr_531[20] = docs_ir.Package_Spec{import_path = "onaz:js", name = "js", path = "lib/js", brief = "Sandboxed QuickJS-ng engine with limits, typed values, bytecode, and host callbacks.", status = "stable", guide = "", example = "import \"onaz:js\"\n\neng, err := js.engine_create(js.config_default())\nif err != nil { return }\ndefer js.engine_destroy(eng)\nout, eerr := js.engine_eval_string(eng, \"1 + 2\", context.allocator)\nif eerr == nil { defer delete(out) }\n", wasm_safe = false, platforms = _docs_ir_arr_525[:], highlights = _docs_ir_arr_526[:], api = _docs_ir_arr_527[:]}
	_docs_ir_arr_531[21] = docs_ir.Package_Spec{import_path = "onaz:log", name = "applog", path = "lib/log", brief = "Central rotating application log file with structured fields, multiple outputs, JSON lines, and URL redaction.", status = "stable", guide = "", example = "import applog \"onaz:log\"\nimport \"core:log\"\n\nlogger, state, ok := applog.install(data_dir, \"worker\", mirror_stderr, context.allocator)\nif ok {\n    context.logger = logger\n    applog.write_start(state)\n    defer applog.destroy(state)\n}\nlog.infof(\"download started id=%d file=%s\", id, name)\napplog.info_fields(state, \"download done\", {\n    applog.field_str(\"file\", \"a b.bin\"),\n    applog.field_u64(\"id\", 7),\n})\n", wasm_safe = false, platforms = _docs_ir_arr_528[:], highlights = _docs_ir_arr_529[:], api = _docs_ir_arr_530[:]}
	_docs_ir_arr_532[0] = docs_ir.Package_Group{id = "ui", title = "User Interface", description = "Headless retained UI core, theme tokens, and portable in-window controls that paint into caller-owned canvas pixels.", packages = _docs_ir_arr_217[:]}
	_docs_ir_arr_532[1] = docs_ir.Package_Group{id = "app_gfx_platform", title = "Application, Graphics, and Platform", description = "Opt-in application loop, software canvas and image/text rendering, and native window, input, accessibility, and desktop protocol layers.", packages = _docs_ir_arr_254[:]}
	_docs_ir_arr_532[2] = docs_ir.Package_Group{id = "net", title = "Networking", description = "Event-loop, DNS, HTTP, WebSocket, JSON-RPC, SSH, SFTP, and router port-mapping packages with sans-I/O protocol cores and native drivers.", packages = _docs_ir_arr_302[:]}
	_docs_ir_arr_532[3] = docs_ir.Package_Group{id = "db", title = "Databases", description = "Pure-Odin SQL engines and wire-protocol drivers behind one shared tagged-union SQL layer with bound parameters, transactions, and struct scanning.", packages = _docs_ir_arr_321[:]}
	_docs_ir_arr_532[4] = docs_ir.Package_Group{id = "crypto", title = "Cryptography", description = "Pure-Odin TLS clients, secp256k1 bindings, BIP-39/32 and SLIP-0010 key derivation, hashes, password KDFs, and encrypted key vaults.", packages = _docs_ir_arr_357[:]}
	_docs_ir_arr_532[5] = docs_ir.Package_Group{id = "encoding_compress", title = "Encoding and Compression", description = "YAML 1.2 and TOML 1.1 codecs, shared reflection helpers, Protobuf wire format, Ethereum RLP, Base58, BCS, and pure-Odin Zstandard.", packages = _docs_ir_arr_389[:]}
	_docs_ir_arr_532[6] = docs_ir.Package_Group{id = "chain", title = "Blockchain and Wallets", description = "EVM primitives, transactions, ABI, EIP-712, signing, ENS, RPC, clients and SIWE, plus Solana, Sui, Hedera, and a multi-chain encrypted wallet core.", packages = _docs_ir_arr_453[:]}
	_docs_ir_arr_532[7] = docs_ir.Package_Group{id = "utilities", title = "Utilities, Packaging, and Media Tools", description = "Cross-platform packaging and SquashFS builders, terminal core and widgets, BitTorrent metadata and discovery, download detectors and muxing, task pool, Unicode normalization, i18n, JavaScript, and logging.", packages = _docs_ir_arr_531[:]}
}

@(init)
@(private)
_docs_ir_init :: proc "contextless"() {
	_docs_ir_init_0()
	_docs_ir_init_1()
	_docs_ir_init_2()
	_docs_ir_init_3()
	_docs_ir_init_4()
	_docs_ir_init_5()
	_docs_ir_init_6()
	_docs_ir_init_7()
	_docs_ir_init_8()
	_docs_ir_init_9()
	_docs_ir_init_10()
	_docs_ir_init_11()
	_docs_ir_init_12()
	_docs_ir_init_13()
	_docs_ir_init_14()
	_docs_ir_init_15()
	_docs_ir_init_16()
	_docs_ir_init_17()
	_docs_ir_init_18()
	_docs_ir_init_19()
	_docs_ir_init_20()
	_docs_ir_init_21()
	_docs_ir_init_22()
}

EMBEDDED_CATALOG := docs_ir.Catalog{
	site = docs_ir.Site_Config{name = "Onaz", tagline = "Performance and low-RAM Odin library collection.", base_url = "https://odin-onaz.com", docs_base_path = "/docs", repo_url = "https://github.com/Naz-Ovh/odin-onaz", license = "zlib"},
	sections = _docs_ir_arr_188[:],
	package_groups = _docs_ir_arr_532[:],
}
