# Access log

This package writes buffered text and JSON access log lines. The `ono` middleware supplies request records.

`log_buffer_init` prepares a buffer, `log_buffer_add` writes a record, and `log_buffer_destroy` flushes and releases it.
