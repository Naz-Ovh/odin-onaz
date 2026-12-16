// Error values shared by every layer of the SQLite reader.
package sqlite

// Error is the result code of every fallible SQLite reader operation. None is
// the zero value and means success.
Error :: enum {
	None,
	Invalid_Header,
	Unsupported_Format,
	Corrupt_Database,
	Corrupt_Page,
	Corrupt_Record,
	Page_Out_Of_Range,
	Overflow_Cycle,
	IO_Error,
	Cache_Full,
	Not_Found,
	Invalid_Argument,
	Out_Of_Memory,
	Syntax_Error,
	Unexpected_Token,
	Unterminated_Literal,
	Nesting_Too_Deep,
	No_Such_Table,
	No_Such_Column,
	Type_Mismatch,
	Constraint_Violation,
	Unsupported_Query,
	Parameter_Out_Of_Range,
	Division_By_Zero,
	Read_Only,
}
