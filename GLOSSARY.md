# BX Effect

BX Effect lets an application describe work, decide how to handle failures and
control how long resources and concurrent work may live.

## Language

### Describing and running work

**Effect**

A reusable, immutable description of work that can succeed or fail. Combining **Effects**
describes more work without starting it.

**Runtime**

The execution environment in which an **Effect** runs. A **Runtime** can
execute the same **Effect** many times.

**Run**

One execution of an **Effect** by a **Runtime**. Each **Run** has its own root
**Scope**.

**Fiber**

An independently executing branch of work whose outcome can be observed and
whose interruption can be requested. A **Fiber** can report interruption while
its cleanup is still in progress.

**Fiber Set**

A group of **Fibers** owned by one **Scope**. Membership can change as work
starts and finishes.

**Fiber termination**

The point at which a **Fiber** has finished its work and its **Finalizers**.
An interruption request can precede termination.

**Join**

A way to continue with a **Fiber**'s value on success or propagate its
**Cause** on failure. Awaiting a **Fiber** instead yields its **Exit** for
inspection.

**Scope**

The lifetime that owns a set of child **Fibers** and cleanup actions. It waits
for its children to finish before releasing the resources it owns.

**Finalizer**

A cleanup action owed when work ends, including when it fails or is interrupted.

**Stream**

A reusable description of a sequence whose consumer requests values as needed.
Each consumption has its own position and lifetime.

**Schedule**

A policy for deciding whether and when to retry or repeat work within a **Run**.

**Retry budget**

The time available to start further attempts, measured from the start of the
first attempt. An attempt already in progress can finish after the budget expires.

### Outcomes

**Expected failure**

A problem the application deliberately identifies as a possible outcome of
the work, such as a rejected input row.

**Defect**

An unexpected problem in the program or its dependencies, such as a missing
required service.

**Interruption**

An outcome indicating that work was cancelled. Requesting interruption does
not guarantee that the work has already stopped.

**Cause**

The complete account of an unsuccessful outcome. It preserves **expected
failures**, **defects** and **interruptions**, including which arose during
cleanup and which occurred in sequence or in parallel.

**Exit**

The outcome of an **Effect**, either a successful value or a **Cause**.

**Result**

A value representing success or an **expected failure**. A **defect** or
**interruption** falls outside those two alternatives.

**Retained cleanup failure**

A failure from a **Finalizer** that remains part of the **Cause**, even when
the original work also failed. Recovery aimed at an **expected failure**
cannot discard it.

**Accumulation**

A collection policy that waits for all selected work and combines unsuccessful
outcomes into one **Cause** in input order.

**Result mode**

A collection policy that preserves each item's success or **expected failure**
as a **Result**. A **defect**, **interruption** or **retained cleanup failure**
still affects the whole collection.

### Services

**Context**

The set of service bindings available to a piece of work. Access to a service
does not confer ownership of its lifetime.

**Layer**

A reusable recipe for supplying services to a **Context**. A single recipe can
produce separate service instances with different lifetimes.

**Managed Runtime**

A **Runtime** that owns application services shared across **Runs**. Each
**Run** still has its own lifetime within the application's lifetime.
