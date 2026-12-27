package request

// Timeout_Data is the prepared time limit that the timeout middleware stores on a request.
Timeout_Data :: struct {
	seconds: int,
	status:  u16,
	message: string,
	skip:    Skip,
}
