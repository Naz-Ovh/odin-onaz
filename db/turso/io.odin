// Completion-driven sans-I/O boundary for the Turso storage engine.
package turso

import "core:os"

// Package error codes shared by all storage layers.
Error :: enum {
	None,
	IO_Pending,
	Invalid_Header,
	Invalid_WAL,
	Corrupt_Database,
	Corrupt_Page,
	Corrupt_Record,
	Page_Out_Of_Range,
	Overflow_Cycle,
	IO_Error,
	Cache_Full,
	Not_Found,
	Invalid_Argument,
	Out_Of_Memory,
}

// Kind of operation carried by a completion.
IO_Op :: enum u8 {
	Read,
	Write,
	Sync,
}

// Lifecycle state of a completion.
Completion_State :: enum u8 {
	Pending,
	Done,
	Failed,
}

// One asynchronous storage operation submitted to an IO driver.
Completion :: struct {
	op:         IO_Op,
	file_id:    u32,
	offset:     i64,
	buf:        []u8,
	state:      Completion_State,
	err:        Error,
	bytes_done: int,
}

// File ids for the storage IO drivers.
FILE_MAIN :: u32(0)
FILE_WAL :: u32(1)

// Capacity of the fixed deferred-completion queue in Memory_IO.
MEMORY_IO_PENDING_CAP :: 64

// In-memory storage driver over borrowed database and WAL byte slices.
Memory_IO :: struct {
	main_data:     []u8,
	wal_data:      []u8,
	deferred:      bool,
	pending:       [MEMORY_IO_PENDING_CAP]^Completion,
	pending_count: int,
}

// Portable file driver over main and optional WAL file handles.
File_IO :: struct {
	main_file: ^os.File,
	wal_file:  ^os.File,
	main_size: i64,
	wal_size:  i64,
}

// Tagged union of the Phase 1 IO drivers.
IO :: union {
	^Memory_IO,
	^File_IO,
}

// Initializes m over borrowed slices; deferred queues completions for io_step.
memory_io_init :: proc(m: ^Memory_IO, main_data: []u8 = nil, wal_data: []u8 = nil, deferred := false) -> Error {
	if m == nil {
		return .Invalid_Argument
	}
	m^ = Memory_IO{
		main_data = main_data,
		wal_data  = wal_data,
		deferred  = deferred,
	}
	return .None
}

// Initializes f over caller-owned files and records their sizes.
file_io_init :: proc(f: ^File_IO, main_file: ^os.File, wal_file: ^os.File = nil) -> Error {
	if f == nil || main_file == nil {
		return .Invalid_Argument
	}
	main_size, main_err := os.file_size(main_file)
	if main_err != nil {
		return .IO_Error
	}
	wal_size := i64(0)
	if wal_file != nil {
		ws, wal_err := os.file_size(wal_file)
		if wal_err != nil {
			return .IO_Error
		}
		wal_size = ws
	}
	f^ = File_IO{
		main_file = main_file,
		wal_file  = wal_file,
		main_size = main_size,
		wal_size  = wal_size,
	}
	return .None
}

// Closes handles owned by f and zeroes it.
file_io_close :: proc(f: ^File_IO) {
	if f == nil {
		return
	}
	if f.main_file != nil {
		_ = os.close(f.main_file)
	}
	if f.wal_file != nil {
		_ = os.close(f.wal_file)
	}
	f^ = {}
}

@(require_results)
io_submit :: proc(io: IO, c: ^Completion) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	c.state = .Pending
	c.err = .None
	c.bytes_done = 0
	switch x in io {
	case ^Memory_IO:
		if x == nil {
			return .Invalid_Argument
		}
		if x.deferred {
			if x.pending_count >= MEMORY_IO_PENDING_CAP {
				c.state = .Failed
				c.err = .Out_Of_Memory
				return .Out_Of_Memory
			}
			x.pending[x.pending_count] = c
			x.pending_count += 1
			return .None
		}
		return _memory_complete(x, c)
	case ^File_IO:
		if x == nil {
			return .Invalid_Argument
		}
		return _file_complete(x, c)
	case nil:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

@(require_results)
io_step :: proc(io: IO) -> (completed: int, err: Error) {
	switch x in io {
	case ^Memory_IO:
		if x == nil || x.pending_count == 0 {
			return 0, .None
		}
		c := x.pending[0]
		x.pending_count -= 1
		for i in 0 ..< x.pending_count {
			x.pending[i] = x.pending[i + 1]
		}
		x.pending[x.pending_count] = nil
		if c == nil {
			return 1, .Invalid_Argument
		}
		return 1, _memory_complete(x, c)
	case ^File_IO:
		return 0, .None
	case nil:
		return 0, .Invalid_Argument
	}
	return 0, .Invalid_Argument
}

@(private = "package")
_memory_complete :: proc(m: ^Memory_IO, c: ^Completion) -> Error {
	err := _memory_apply(m, c)
	c.err = err
	if err == .None {
		c.state = .Done
	} else {
		c.state = .Failed
	}
	return err
}

@(private = "package")
_memory_apply :: proc(m: ^Memory_IO, c: ^Completion) -> Error {
	if c.offset < 0 {
		return .IO_Error
	}
	data: []u8
	switch c.file_id {
	case FILE_MAIN:
		data = m.main_data
	case FILE_WAL:
		data = m.wal_data
	case:
		return .IO_Error
	}
	switch c.op {
	case .Read:
		if c.offset > i64(len(data)) {
			return .IO_Error
		}
		start := int(c.offset)
		if len(c.buf) > len(data) - start {
			return .IO_Error
		}
		copy(c.buf, data[start:start + len(c.buf)])
		c.bytes_done = len(c.buf)
		return .None
	case .Write:
		if c.offset > i64(len(data)) {
			return .IO_Error
		}
		start := int(c.offset)
		if len(c.buf) > len(data) - start {
			return .IO_Error
		}
		copy(data[start:start + len(c.buf)], c.buf)
		c.bytes_done = len(c.buf)
		return .None
	case .Sync:
		return .None
	}
	return .Invalid_Argument
}

@(private = "package")
_file_complete :: proc(f: ^File_IO, c: ^Completion) -> Error {
	err := _file_apply(f, c)
	c.err = err
	if err == .None {
		c.state = .Done
	} else {
		c.state = .Failed
	}
	return err
}

@(private = "package")
_file_apply :: proc(f: ^File_IO, c: ^Completion) -> Error {
	if c.offset < 0 {
		return .IO_Error
	}
	file: ^os.File
	switch c.file_id {
	case FILE_MAIN:
		file = f.main_file
	case FILE_WAL:
		file = f.wal_file
	case:
		return .IO_Error
	}
	if file == nil {
		return .IO_Error
	}
	switch c.op {
	case .Read:
		n, oserr := os.read_at(file, c.buf, c.offset)
		c.bytes_done = n
		if oserr != nil || n != len(c.buf) {
			return .IO_Error
		}
		return .None
	case .Write:
		n, oserr := os.write_at(file, c.buf, c.offset)
		c.bytes_done = n
		if oserr != nil || n != len(c.buf) {
			return .IO_Error
		}
		return .None
	case .Sync:
		oserr := os.sync(file)
		if oserr != nil {
			return .IO_Error
		}
		return .None
	}
	return .Invalid_Argument
}
