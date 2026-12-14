package mirror

import "core:testing"

// Optional live check: run with
// -define:HEDERA_MIRROR_URL=https://testnet.mirrornode.hedera.com
// (or another mirror base). Skipped when the define is empty.
HEDERA_MIRROR_URL :: #config(HEDERA_MIRROR_URL, "")

@(test)
test_live_exchange_rate :: proc(t: ^testing.T) {
	if HEDERA_MIRROR_URL == "" {
		return
	}
	c := http_client_init(HEDERA_MIRROR_URL)
	defer client_destroy(&c)
	rates, err := exchange_rate(&c)
	if err != nil {
		testing.expect(t, false, "live exchange_rate failed")
		return
	}
	testing.expect(t, rates.current_rate.hbar_equivalent > 0)
	fees, ferr := network_fees(&c)
	if ferr != nil {
		testing.expect(t, false, "live network_fees failed")
		return
	}
	testing.expect(t, len(fees.fees) > 0)
	network_fees_destroy(&fees)
}
