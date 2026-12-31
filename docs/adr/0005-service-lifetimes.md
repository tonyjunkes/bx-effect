# Tie service lifetimes to the work that uses them

In 2.x an ordinary child can inherit a service that its parent releases before the child finishes, and a Stream can rebuild a service between opening and reading its source.
In 3.0, providing a Layer gives the workflow a Scope that stops and awaits its ordinary children and releases local resources before releasing its own services, while supplying an existing Context only changes visible bindings.
A Stream keeps a single Layer lifetime per consumption through source cleanup.

## Work that outlives a Scope

Longer-lived work must have an explicit owner and cannot automatically inherit
shorter-lived services. Use an enclosing Scope for work that remains within a
run and a ManagedRuntime for application work. Removing `forkDetach()` in
favor of `ManagedRuntime.runFork()` gives shutdown a single way to find and
await application work before releasing services.

A Scope handle captures the bindings and Layer memo visible at its acquisition.
An ordinary child stays in the current lifetime. A targeted child crossing
lifetimes uses the captured target even when a different Fiber submits it.
Scanning the submitting interpreter's stack cannot recover another Fiber's
outer bindings. The same rule applies to FiberSet and cached executions.
For a cached execution falling back to the root, retain the bindings visible
before entering the first shorter lifetime on that branch. Within a lifetime,
supplying an existing Context remains a lightweight override.
