// What the muxers take for one subtitle language.

package mux

// Subtitle_Track is one language to put into the file. language and
// name are owned clones; cues transfers in and is owned.
Subtitle_Track :: struct {
	// BCP 47 tag (en, pt-BR); stored as ISO 639-2.
	language: string,
	// What players list it as (English (auto-generated)).
	name:     Maybe(string),
	// Shown without the viewer picking it.
	default:  bool,
	cues:     [dynamic]Subs_Cue,
}

subtitle_track_make :: proc(language: string, name: Maybe(string), is_default: bool, cues: [dynamic]Subs_Cue, allocator := context.allocator) -> (track: Subtitle_Track, err: Error) {
	owned_cues := cues
	language_clone, lerr := strings_clone_view(language, allocator)
	if lerr != nil {
		subs_free_cues(&owned_cues, allocator)
		return {}, lerr
	}
	name_clone: Maybe(string)
	if name != nil {
		cloned_name, cerr := strings_clone_view(name.(string), allocator)
		if cerr != nil {
			if len(language_clone) > 0 {
				delete(language_clone, allocator)
			}
			subs_free_cues(&owned_cues, allocator)
			return {}, cerr
		}
		name_clone = cloned_name
	}
	return Subtitle_Track{
		language = language_clone,
		name = name_clone,
		default = is_default,
		cues = owned_cues,
	}, nil
}

free_subtitle_track :: proc(track: ^Subtitle_Track, allocator := context.allocator) {
	if len(track.language) > 0 {
		delete(track.language, allocator)
	}
	track.language = ""
	if track.name != nil {
		name_value := track.name.(string)
		if len(name_value) > 0 {
			delete(name_value, allocator)
		}
		track.name = nil
	}
	subs_free_cues(&track.cues, allocator)
}

// free_subtitle_tracks frees each track in the slice (the slice array
// itself stays caller-owned).
free_subtitle_tracks :: proc(tracks: []Subtitle_Track, allocator := context.allocator) {
	for i in 0 ..< len(tracks) {
		free_subtitle_track(&tracks[i], allocator)
	}
}