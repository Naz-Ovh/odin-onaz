package youtube

// Shared result types: what resolving one video returns (port of
// crates/fdm-youtube/src/video.rs), plus the crate error enum.

// Container is the output container of a video + audio pair.
Container :: enum {
	Mp4,
	Mkv,
}

container_ext :: proc "contextless" (container: Container) -> string {
	switch container {
	case .Mp4:
		return "MP4"
	case .Mkv:
		return "MKV"
	}
	return "MP4"
}

// Obj_Range is an inclusive byte range (initRange / indexRange).
Obj_Range :: struct {
	start: u64,
	end:   u64,
}

// Yt_Stream is one downloadable stream (a videoplayback URL with s, n and
// pot applied). Empty strings mean absent.
Yt_Stream :: struct {
	itag:        u32,
	url:         string,
	size:        Maybe(u64),
	mime:        string,
	init_range:  Maybe(Obj_Range),
	index_range: Maybe(Obj_Range),
	duration_ms: Maybe(u64),
	fps:         u32,
	width:       u32,
	height:      u32,
	bitrate:     u32,
	user_agent:  string,
	client:      string,
}

// Yt_Choice is one menu entry.
Yt_Choice :: struct {
	label:     string,
	menu_ext:  string,
	size:      Maybe(u64),
	video:     Yt_Stream,
	audio:     Maybe(Yt_Stream),
	container: Maybe(Container),
	scheme:    string,
}

// Yt_Caption is one offered caption track.
Yt_Caption :: struct {
	label:    string,
	ext:      string,
	url:      string,
	language: string,
	asr:      bool,
}

// Yt_Hls is the HLS manifest fallback.
Yt_Hls :: struct {
	url:        string,
	user_agent: string,
}

// Attempt is one player response that was tried (diagnostics).
Attempt :: struct {
	source:  string,
	status:  string,
	reason:  string,
	error:   string,
	formats: int,
	usable:  int,
}

// Yt_Video is the result of resolve_video.
Yt_Video :: struct {
	video_id:       string,
	title:          string,
	length_seconds: Maybe(u64),
	choices:        []Yt_Choice,
	captions:       []Yt_Caption,
	subtitles:      []Yt_Caption,
	hls:            Maybe(Yt_Hls),
	player_id:      string,
	attempts:       []Attempt,
}

// Youtube_Menu is an alias for Yt_Video.
Youtube_Menu :: Yt_Video

// Youtube_Error mirrors crates/fdm-youtube/src/error.rs.
Youtube_Error :: enum {
	None,
	Http,
	Json,
	No_Video_Id,
	No_Player,
	Player_Scan,
	Js,
	Unsolved,
	Io,
	Worker,
}

error_string :: proc "contextless" (err: Youtube_Error) -> string {
	switch err {
	case .None:
		return ""
	case .Http:
		return "network"
	case .Json:
		return "bad JSON"
	case .No_Video_Id:
		return "no video id"
	case .No_Player:
		return "no player JS known"
	case .Player_Scan:
		return "player"
	case .Js:
		return "player JS"
	case .Unsolved:
		return "not solved"
	case .Io:
		return "file"
	case .Worker:
		return "solver worker unavailable"
	}
	return ""
}

