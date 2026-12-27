package ono

import access_log_core "onaz:ono/middleware/access_log"

// Log_Format chooses the access log line form: Text key=value lines, or Json objects.
Log_Format :: access_log_core.Format

// Log_Field is one fact a log line may carry, named in middleware.Access_Log.fields.
Log_Field :: access_log_core.Field

// Log_Fields is the set of Log_Field values a log line carries. Empty means the seven common fields.
Log_Fields :: access_log_core.Fields
