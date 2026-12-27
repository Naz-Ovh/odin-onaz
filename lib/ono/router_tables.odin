package ono

// The compiled router is a set of flat tables in one allocation. Matching only reads
// them, so many threads share one router. Indexes are u32 and ROUTER_NONE means "none".

@(private)
ROUTER_NONE :: max(u32)

// Method bits in a mask. Router_Method gives the bit number.
@(private)
BIT_GET :: u16(1) << u16(Router_Method.Get)
@(private)
BIT_HEAD :: u16(1) << u16(Router_Method.Head)

// STATIC_LINEAR is the largest set of whole-path routes that is scanned without a hash.
@(private)
STATIC_LINEAR :: 4

// NARROW_KIDS is the most static children a node finds with one 16-byte compare.
@(private)
NARROW_KIDS :: 16

// TEXT_PAD and KIDS_PAD are the zero bytes after the text and the first-byte tables,
// so a compare that reads a whole word at the last entry stays inside the table.
@(private)
TEXT_PAD :: 8
@(private)
KIDS_PAD :: 16

// A route is one u32: its definition index below ENTRY_BITS and its parameter count above.
@(private)
ENTRY_BITS :: 28
@(private)
ENTRY_MASK :: u32(1) << ENTRY_BITS - 1

// Router_Node is one node of the compressed prefix tree. All of its static children are
// contiguous nodes starting at kids, and their first bytes are Router_Tables.kid_bytes[kids:].
// The text of a node follows the `/` after a parameter, so a parameter edge ends in a node
// whose text starts with the next segment.
@(private)
Router_Node :: struct {
	text_off: u32, // Static text of this node, in Router_Tables.text.
	text_len: u32,
	kids:     u32, // First static child.
	leaf:     u32, // Routes that end after this node's text.
	wild:     u32, // Routes with a `*` after this node's text.
	param:    u32, // First parameter edge.
	wide:     u32, // Router_Wide of a node with more than NARROW_KIDS children.
	nkids:    u16,
	nparam:   u16,
}

// Router_Edge leads from a node over one parameter segment. Rules for a segment will
// be more fields here; a node already owns a list of edges, tried in order.
@(private)
Router_Edge :: struct {
	leaf: u32, // Routes that end with this parameter.
	next: u32, // Node that follows the parameter and its slash, or ROUTER_NONE.
}

// Router_Back says where to go on when the search fails below a node: the nearest
// ancestor with an untried choice, and what the search state was there.
@(private)
Router_Back :: struct {
	node:   u32, // ROUTER_NONE: nothing left to try.
	runoff: u32, // Static bytes from the last parameter's slash (or the start) to the end of that node's text.
	count:  u32, // Parameters taken before that node.
	stage:  u32, // 1 + edge number for a parameter edge, 1 + nparam for the `*`.
}

// Router_Leaf holds the routes that end at one place, at most one per method. The route
// of the lowest method is inline; the others follow in Router_Tables.entries, in method order.
@(private)
Router_Leaf :: struct {
	mask:  u16, // Methods that have a route here.
	first: u32, // Entry of the lowest method.
	more:  u32, // Index in Router_Tables.entries of the entry of the next method.
}

// Router_Route is what a found route needs to name its parameters.
@(private)
Router_Route :: struct {
	keys: u32, // First name in Router_Tables.keys.
}

// Router_Slot is one place of the whole-path hash table.
@(private)
Router_Slot :: struct {
	tag:     u32, // High half of the hash, so most misses skip the byte comparison.
	key_off: u32, // The path, in Router_Tables.text.
	key_len: u32,
	leaf:    u32, // ROUTER_NONE marks a free slot.
}

// Router_Wide indexes the first bytes of a node with many static children.
@(private)
Router_Wide :: struct {
	bits: [4]u64,
}

// Router_Tables is everything router_match reads.
@(private)
Router_Tables :: struct {
	block:      []u8, // The one allocation behind the slices below.
	nodes:      []Router_Node,
	kid_bytes:  []u8, // First byte of every node, then KIDS_PAD zero bytes.
	edges:      []Router_Edge,
	back:       []Router_Back,
	wides:      []Router_Wide,
	leaves:     []Router_Leaf,
	entries:    []u32, // Packed routes: see ENTRY_BITS.
	routes:     []Router_Route,
	keys:       []string,
	text:       []u8, // Node texts and whole paths, then TEXT_PAD zero bytes.
	slots:      []Router_Slot,
	static_n:   int, // Whole-path routes.
	static_min: int, // Shortest and longest whole path.
	static_max: int,
	slot_mask:  u64,
	seed:       u64,
	max_probe:  int, // Longest run of used slots a lookup can meet.
	methods:    u16, // Methods that have at least one route.
}
