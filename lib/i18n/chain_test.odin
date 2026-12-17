// Fallback chains: pt-BR -> pt -> en resolved once at language
// selection, get walking the chain, and degenerate catalogs.
package onaz_i18n

import "core:testing"

expect_chain :: proc(t: ^testing.T, chain: Lang_Chain, want: []int) {
	testing.expectf(t, chain.count == len(want), "chain count: got %d want %d", chain.count, len(want))
	for w, i in want {
		if i < chain.count {
			testing.expectf(t, chain.entries[i] == w, "chain[%d]: got %d want %d", i, chain.entries[i], w)
		}
	}
}

@(test)
test_fallback_chain_pt_br :: proc(t: ^testing.T) {
	// en=0, pt=1, pt-BR=2. pt-BR key 0 is empty, so the chain
	// must reach pt (not jump straight to the en default).
	plain := []string{"files-en", "only-en", "ficheiros-pt", "only-pt", "", "only-br"}
	catalog := packed_test_catalog({"en", "pt", "pt-BR"}, 2, plain, nil)
	testing.expect_value(t, get(catalog, 2, 0), "ficheiros-pt")
	testing.expect_value(t, get(catalog, 2, 1), "only-br")
	testing.expect_value(t, get(catalog, 1, 0), "ficheiros-pt")
	testing.expect_value(t, get(catalog, 0, 0), "files-en")

	chain, found := resolve_chain(catalog, "pt-BR")
	testing.expect(t, found, "pt-BR found")
	expect_chain(t, chain, {2, 1, 0})
	testing.expect_value(t, get_in_chain(catalog, chain, 0), "ficheiros-pt")

	chain, found = resolve_chain(catalog, "pt-BR-x-variant")
	testing.expect(t, found, "stripped pt-BR found")
	expect_chain(t, chain, {2, 1, 0})

	chain, found = resolve_chain(catalog, "pt-PT")
	testing.expect(t, found, "stripped pt found")
	expect_chain(t, chain, {1, 0})

	chain, found = resolve_chain(catalog, "PT_br.UTF-8")
	testing.expect(t, found, "case/underscore/suffix-insensitive")
	expect_chain(t, chain, {2, 1, 0})

	chain, found = resolve_chain(catalog, "fr-FR")
	testing.expect(t, !found, "fr not shipped")
	expect_chain(t, chain, {0})

	chain, found = resolve_chain(catalog, "")
	testing.expect(t, !found, "empty tag misses")
	expect_chain(t, chain, {0})

	// The default is not duplicated when stripping reaches it.
	chain, found = resolve_chain(catalog, "en-US")
	testing.expect(t, found, "en-US found")
	expect_chain(t, chain, {0})

	expect_chain(t, chain_for_lang(catalog, 2), {2, 1, 0})
	expect_chain(t, chain_for_lang(catalog, 1), {1, 0})
	expect_chain(t, chain_for_lang(catalog, -1), {0})
	expect_chain(t, chain_for_lang(catalog, 99), {0})
}

@(test)
test_fallback_chain_custom_default :: proc(t: ^testing.T) {
	// Default pt (index 1): en is never reached through the chain.
	catalog := packed_test_catalog({"en", "pt", "pt-BR"}, 1, {"en-x", "pt-x", ""}, nil, 1)
	expect_chain(t, chain_for_lang(catalog, 2), {2, 1})
	testing.expect_value(t, get(catalog, 2, 0), "pt-x")
	empty := packed_test_catalog({"en", "pt", "pt-BR"}, 1, {"en-x", "", ""}, nil, 1)
	testing.expect_value(t, get(empty, 2, 0), "")
	// A caller-built chain skips the stripped language.
	manual: Lang_Chain
	manual.entries[0] = 2
	manual.entries[1] = 0
	manual.count = 2
	testing.expect_value(t, get_in_chain(catalog, manual, 0), "en-x")
}

@(test)
test_fallback_chain_degenerate :: proc(t: ^testing.T) {
	chain, found := resolve_chain(Catalog{}, "pt-BR")
	testing.expect(t, !found && chain.count == 0, "empty catalog has no chain")
	testing.expect_value(t, chain_for_lang(Catalog{}, 0).count, 0)
	testing.expect_value(t, get_in_chain(Catalog{}, chain, 0), "")
	testing.expect_value(t, get(Catalog{}, 0, 0), "")
	testing.expect_value(t, get_plural(Catalog{}, 0, 0, 1), "")
	// A manual chain naming a missing language fails safe.
	bogus: Lang_Chain
	bogus.entries[0] = 99
	bogus.count = 1
	testing.expect_value(t, get_in_chain(mini_catalog(), bogus, 0), "")
}
