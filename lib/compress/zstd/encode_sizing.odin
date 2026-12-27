package zstd

// ENCODER_INPUT_ANY sizes an encoder for any input and for streams.
ENCODER_INPUT_ANY :: -1
ENCODER_MIN_HASH_LOG :: 8
// ENCODER_BLOCK_SLACK is output room past the block size, enough for a Huffman tree trial.
ENCODER_BLOCK_SLACK :: 512

// Encoder_Sizes holds the lengths of the tables and buffers an encoder allocates.
Encoder_Sizes :: struct {
	hash4_log: uint,
	hash8_log: uint,
	hist:      int,
	literals:  int,
	seqs:      int,
	out:       int,
}

// encoder_sizes fits the scratch to one input of input_len bytes, or to anything with ENCODER_INPUT_ANY.
// A one-shot input needs no history. Above 32 KiB both hash tables are full, as for ENCODER_INPUT_ANY.
@(private, require_results)
encoder_sizes :: proc(window_size, input_len: int) -> Encoder_Sizes {
	if input_len == ENCODER_INPUT_ANY {
		return {
			hash4_log = ENCODER_HASH4_LOG,
			hash8_log = ENCODER_HASH8_LOG,
			hist      = window_size + MAX_BLOCK_SIZE + 16,
			literals  = MAX_LITERAL_SIZE,
			seqs      = MAX_SEQUENCES,
			out       = ENCODER_OUT_CAP,
		}
	}
	block := min(input_len, MAX_BLOCK_SIZE)
	log := uint(ENCODER_MIN_HASH_LOG)
	if input_len >= 1 << ENCODER_HASH8_LOG {
		log = ENCODER_HASH8_LOG
	} else if input_len > 1 {
		// ceil(log2(input_len)): about one slot per input byte.
		log = max(uint(high_bit_u32(u32(input_len - 1)) + 1), ENCODER_MIN_HASH_LOG)
	}
	// Every match is at least 4 bytes long, so a block holds at most block/4 sequences.
	return {
		hash4_log = min(log, ENCODER_HASH4_LOG),
		hash8_log = min(log, ENCODER_HASH8_LOG),
		literals  = block,
		seqs      = block / 4 + 8,
		out       = min(block + ENCODER_BLOCK_SLACK, ENCODER_OUT_CAP),
	}
}
