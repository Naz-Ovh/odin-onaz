package router

// Internal: one captured route parameter of a match. value is still encoded.
Param :: struct {
	key:   string,
	value: string,
}

// Internal: the most parameters one route may capture, host parameters included.
MAX_PARAMS :: 8
