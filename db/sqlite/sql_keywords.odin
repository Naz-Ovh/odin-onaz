// SQLite keyword table shared by the SQL lexer.
package sqlite

@(private)
Keyword_Entry :: struct {
	text: string,
	kind: Token_Kind,
}

@(private)
KEYWORDS := [147]Keyword_Entry{
	{"abort", .Abort},
	{"action", .Action},
	{"add", .Add},
	{"after", .After},
	{"all", .All},
	{"alter", .Alter},
	{"always", .Always},
	{"analyze", .Analyze},
	{"and", .And},
	{"as", .As},
	{"asc", .Asc},
	{"attach", .Attach},
	{"autoincrement", .Autoincrement},
	{"before", .Before},
	{"begin", .Begin},
	{"between", .Between},
	{"by", .By},
	{"cascade", .Cascade},
	{"case", .Case},
	{"cast", .Cast},
	{"check", .Check},
	{"collate", .Collate},
	{"column", .Column},
	{"commit", .Commit},
	{"conflict", .Conflict},
	{"constraint", .Constraint},
	{"create", .Create},
	{"cross", .Cross},
	{"current", .Current},
	{"current_date", .Current_Date},
	{"current_time", .Current_Time},
	{"current_timestamp", .Current_Timestamp},
	{"database", .Database},
	{"default", .Default},
	{"deferrable", .Deferrable},
	{"deferred", .Deferred},
	{"delete", .Delete},
	{"desc", .Desc},
	{"detach", .Detach},
	{"distinct", .Distinct},
	{"do", .Do},
	{"drop", .Drop},
	{"each", .Each},
	{"else", .Else},
	{"end", .End},
	{"escape", .Escape},
	{"except", .Except},
	{"exclude", .Exclude},
	{"exclusive", .Exclusive},
	{"exists", .Exists},
	{"explain", .Explain},
	{"fail", .Fail},
	{"filter", .Filter},
	{"first", .First},
	{"following", .Following},
	{"for", .For},
	{"foreign", .Foreign},
	{"from", .From},
	{"full", .Full},
	{"generated", .Generated},
	{"glob", .Glob},
	{"group", .Group},
	{"groups", .Groups},
	{"having", .Having},
	{"if", .If},
	{"ignore", .Ignore},
	{"immediate", .Immediate},
	{"in", .In},
	{"index", .Index},
	{"indexed", .Indexed},
	{"initially", .Initially},
	{"inner", .Inner},
	{"insert", .Insert},
	{"instead", .Instead},
	{"intersect", .Intersect},
	{"into", .Into},
	{"is", .Is},
	{"isnull", .Isnull},
	{"join", .Join},
	{"key", .Key},
	{"last", .Last},
	{"left", .Left},
	{"like", .Like},
	{"limit", .Limit},
	{"match", .Match},
	{"materialized", .Materialized},
	{"natural", .Natural},
	{"no", .No},
	{"not", .Not},
	{"nothing", .Nothing},
	{"notnull", .Notnull},
	{"null", .Null},
	{"nulls", .Nulls},
	{"of", .Of},
	{"offset", .Offset},
	{"on", .On},
	{"or", .Or},
	{"order", .Order},
	{"others", .Others},
	{"outer", .Outer},
	{"over", .Over},
	{"partition", .Partition},
	{"plan", .Plan},
	{"pragma", .Pragma},
	{"preceding", .Preceding},
	{"primary", .Primary},
	{"query", .Query},
	{"raise", .Raise},
	{"range", .Range},
	{"recursive", .Recursive},
	{"references", .References},
	{"regexp", .Regexp},
	{"reindex", .Reindex},
	{"release", .Release},
	{"rename", .Rename},
	{"replace", .Replace},
	{"restrict", .Restrict},
	{"returning", .Returning},
	{"right", .Right},
	{"rollback", .Rollback},
	{"row", .Row},
	{"rows", .Rows},
	{"savepoint", .Savepoint},
	{"select", .Select},
	{"set", .Set},
	{"table", .Table},
	{"temp", .Temp},
	{"temporary", .Temporary},
	{"then", .Then},
	{"ties", .Ties},
	{"to", .To},
	{"transaction", .Transaction},
	{"trigger", .Trigger},
	{"unbounded", .Unbounded},
	{"union", .Union},
	{"unique", .Unique},
	{"update", .Update},
	{"using", .Using},
	{"vacuum", .Vacuum},
	{"values", .Values},
	{"view", .View},
	{"virtual", .Virtual},
	{"when", .When},
	{"where", .Where},
	{"window", .Window},
	{"with", .With},
	{"without", .Without},
}

@(private, require_results)
lexer_ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private, require_results)
keyword_compare_fold :: proc(text: string, keyword: string) -> int {
	n := min(len(text), len(keyword))
	for i in 0 ..< n {
		a := lexer_ascii_lower(text[i])
		b := keyword[i]
		if a < b {
			return -1
		}
		if a > b {
			return 1
		}
	}
	if len(text) < len(keyword) {
		return -1
	}
	if len(text) > len(keyword) {
		return 1
	}
	return 0
}

@(private, require_results)
keyword_lookup :: proc(text: string) -> Token_Kind {
	lo := 0
	hi := len(KEYWORDS)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		cmp := keyword_compare_fold(text, KEYWORDS[mid].text)
		if cmp == 0 {
			return KEYWORDS[mid].kind
		}
		if cmp < 0 {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return .Ident
}

