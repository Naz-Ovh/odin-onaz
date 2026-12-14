// Shared custom-hook registry lookup for format codecs.
package codec

// find_hook_index returns the index of the first entry whose id matches and
// whose callback is non-nil. Format packages keep their own strongly typed
// callback and option types so hook signatures remain format-specific.
@(require_results)
find_hook_index :: proc(entries: []$Entry, id: typeid) -> (index: int, found: bool) {
	for entry, i in entries {
		if entry.id == id && entry.fn != nil {
			return i, true
		}
	}
	return -1, false
}
