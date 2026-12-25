package main

import "core:encoding/hex"
import "core:os"
import "core:strings"

// The record holds one "<fingerprint> <package>" line per passing package.
// Losing or damaging it only means those packages are tested again.

// load_record sets passed on every package the record names. A missing file
// is a first run; damaged lines are ignored.
@(require_results)
load_record :: proc(path: string, pkgs: []Package) -> os.Error {
	data, err := os.read_entire_file(path, context.allocator)
	if err == .Not_Exist {
		return nil
	}
	if err != nil {
		return err
	}
	defer delete(data)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if len(line) < 2 * size_of(Digest) + 2 || line[2 * size_of(Digest)] != ' ' {
			continue
		}
		digest: Digest
		if _, ok := hex.decode_into_buffer(transmute([]u8)line[:2 * size_of(Digest)], digest[:]); !ok {
			continue
		}
		for &pkg in pkgs {
			if pkg.dir == line[2 * size_of(Digest) + 1:] {
				pkg.passed = digest
				break
			}
		}
	}
	return nil
}

// save_record replaces the record crash-safely: write, sync, rename.
@(require_results)
save_record :: proc(path: string, pkgs: []Package) -> os.Error {
	text := strings.builder_make() or_return
	defer strings.builder_destroy(&text)
	for &pkg in pkgs {
		if pkg.passed == {} {
			continue
		}
		digest := hex.encode(pkg.passed[:]) or_return
		defer delete(digest)
		strings.write_bytes(&text, digest)
		strings.write_byte(&text, ' ')
		strings.write_string(&text, pkg.dir)
		strings.write_byte(&text, '\n')
	}
	temporary := strings.concatenate({path, ".tmp"}) or_return
	defer delete(temporary)
	write_synced(temporary, strings.to_string(text)) or_return
	return os.rename(temporary, path)
}

@(require_results)
write_synced :: proc(path: string, text: string) -> (err: os.Error) {
	file := os.open(path, {.Write, .Create, .Trunc}) or_return
	defer if close_err := os.close(file); err == nil {
		err = close_err
	}
	os.write_string(file, text) or_return
	return os.sync(file)
}
