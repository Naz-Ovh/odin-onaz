package zstd

// encoder_init_max initializes a reusable Encoder with tables and buffers sized for one input of
// at most max_input bytes. compress_into must not receive a larger input; the caller switches to a
// larger encoder or to encoder_init. For a small max_input this avoids clearing the full tables of
// encoder_init on every frame.
@(require_results)
encoder_init_max :: proc(
	e: ^Encoder,
	max_input: int,
	cfg := Encoder_Config{},
	allocator := context.allocator,
) -> Error {
	if e == nil || max_input <= 0 {
		return .Invalid_Argument
	}
	if e.allocator.procedure != nil {
		encoder_destroy(e)
	}
	e^ = Encoder{}
	return encoder_setup(e, cfg, allocator, max_input)
}
