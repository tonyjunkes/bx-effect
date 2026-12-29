# Make Fiber operations compose inside a program

Wrapping the blocking 2.x `join()` in a synchronous Effect can turn a child's expected failure into a defect when the join throws.
In 3.0, `join()`, `await()` and `interrupt()` describe lazy Effects so a program can propagate the child's Cause, inspect its Exit or wait for interruption and cleanup.
Blocking calls take a `Sync` suffix, and a separate request-only operation lets callers signal cancellation without waiting for termination.
