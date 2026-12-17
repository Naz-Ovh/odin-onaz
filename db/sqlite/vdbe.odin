// VDBE bytecode program, SQLite dynamic value registers and value helpers.
package sqlite

import "base:runtime"
import vmem "core:mem/virtual"

// Opcode is one VDBE bytecode instruction kind.
Opcode :: enum u8 {
	Halt,
	Init,
	Goto,
	Open_Read,
	Close,
	Rewind,
	Next,
	Seek_Rowid,
	Seek_Index,
	Rowid,
	Column,
	Null,
	Integer,
	Real,
	String,
	Blob,
	Copy,
	Param,
	Add,
	Sub,
	Mul,
	Div,
	Mod,
	Concat,
	Neg,
	Not,
	Bit_Not,
	Bit_And,
	Bit_Or,
	Shift_Left,
	Shift_Right,
	Eq,
	Ne,
	Lt,
	Le,
	Gt,
	Ge,
	Is_Null,
	Not_Null,
	And,
	Or,
	Like,
	Glob,
	Cast,
	If,
	If_Not,
	Result_Row,
	Make_Record,
	Sorter_Open,
	Sorter_Insert,
	Sorter_Sort,
	Sorter_Data,
	Sorter_Next,
	Agg_Step,
	Agg_Final,
	Function,
	Count,
}

// P4_Value carries an instruction's optional literal or descriptor payload.
P4_Value :: union {
	i64,
	f64,
	string,
	[]u8,
}

// Instruction is one record of the flat VDBE program.
Instruction :: struct {
	op: Opcode,
	p1: i32,
	p2: i32,
	p3: i32,
	p4: P4_Value,
	p5: u16,
}

// Mem_Kind tags a VDBE register value with its SQLite storage class.
Mem_Kind :: enum u8 {
	Null,
	Int,
	Real,
	Text,
	Blob,
}

// Mem is one VDBE register (or result column) holding a SQLite value.
Mem :: struct {
	kind:  Mem_Kind,
	i:     i64,
	r:     f64,
	bytes: []u8,
}

// Step_Result is the outcome of executing a prepared statement step.
Step_Result :: enum u8 {
	Row,
	Done,
}

// Column_Type is the public storage class reported for a result column.
Column_Type :: enum u8 {
	Null,
	Integer,
	Real,
	Text,
	Blob,
}

// Sort_Spec describes one sorter's key/data register ranges and directions.
Sort_Spec :: struct {
	key_start:  i32,
	key_count:  i32,
	data_start: i32,
	data_count: i32,
	dedup:      bool,
	dirs:       []u8,
}

// Sorter_Row is one buffered row in an execution sorter.
Sorter_Row :: struct {
	key:  []Mem,
	data: []Mem,
}

// Sorter holds buffered rows and the current iteration cursor.
Sorter :: struct {
	spec:       Sort_Spec,
	rows:       [dynamic]Sorter_Row,
	pos:        int,
	sorted:     bool,
	has_spec:   bool,
}

// Agg_Kind is one SQL aggregate implementation.
Agg_Kind :: enum u8 {
	Count_Star,
	Count,
	Sum,
	Total,
	Avg,
	Min,
	Max,
}

// Agg_Spec describes an aggregate call.
Agg_Spec :: struct {
	kind:     Agg_Kind,
	dedup:    bool,
}

// Agg_State is one aggregate accumulator bucket.
Agg_State :: struct {
	count:         i64,
	isum:          i64,
	rsum:          f64,
	seen:          bool,
	has_real:      bool,
	overflow:      bool,
	minmax:        Mem,
	distinct_vals: [dynamic]Mem,
}

// Cursor_State is one open B-tree cursor plus its decoded record cache.
Cursor_State :: struct {
	cursor:    BTree_Cursor,
	open:      bool,
	decoded:   bool,
	col_count: int,
	values:    [dynamic]Value,
	mems:      [dynamic]Mem,
}

// Arena_State lazily owns a reusable virtual-memory arena.
Arena_State :: struct {
	arena:   vmem.Arena,
	alloc:   runtime.Allocator,
	ready:   bool,
}

// VDBE holds all runtime state of one prepared statement.
VDBE :: struct {
	pager:          ^Pager,
	allocator:      runtime.Allocator,
	regs:           []Mem,
	output:         []Mem,
	cursors:        []Cursor_State,
	sorters:        []Sorter,
	aggs:           []Agg_State,
	bindings:       []Mem,
	binding_bufs:   [][]u8,
	binding_owned:  []bool,
	pc:             int,
	started:        bool,
	done:           bool,
	failed:         bool,
	yielded:        bool,
	fail_err:       Error,
	scratch:        Arena_State,
	exec:           Arena_State,
}

@(private, require_results)
arena_ensure :: proc(st: ^Arena_State, fallback: runtime.Allocator) -> Error {
	if st.ready {
		return .None
	}
	if err := vmem.arena_init_growing(&st.arena, 64 * 1024); err != nil {
		return .Out_Of_Memory
	}
	st.alloc = vmem.arena_allocator(&st.arena)
	st.ready = true
	if fallback.procedure == nil {
		return .Invalid_Argument
	}
	return .None
}

@(private)
arena_free_all :: proc(st: ^Arena_State) {
	if st.ready {
		vmem.arena_free_all(&st.arena)
	}
}

@(private)
arena_destroy_state :: proc(st: ^Arena_State) {
	if st.ready {
		vmem.arena_destroy(&st.arena)
	}
	st^ = {}
}

@(private, require_results)
arena_make_bytes :: proc(st: ^Arena_State, allocator: runtime.Allocator, n: int) -> ([]u8, Error) {
	if n <= 0 {
		return nil, .None
	}
	if err := arena_ensure(st, allocator); err != .None {
		return nil, err
	}
	data, aerr := make([]u8, n, st.alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	return data, .None
}

@(private, require_results)
vm_scratch_bytes :: proc(vm: ^VDBE, n: int) -> ([]u8, Error) {
	return arena_make_bytes(&vm.scratch, vm.allocator, n)
}

@(private, require_results)
vm_exec_bytes :: proc(vm: ^VDBE, n: int) -> ([]u8, Error) {
	return arena_make_bytes(&vm.exec, vm.allocator, n)
}

@(private, require_results)
bytes_as_string :: proc(b: []u8) -> string {
	return transmute(string)b
}

@(private, require_results)
string_as_bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

