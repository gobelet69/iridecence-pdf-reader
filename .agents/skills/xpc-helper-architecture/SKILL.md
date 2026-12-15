---
name: xpc-helper-architecture
description: Design ephemeral out-of-process indexer helpers vs XPC vs in-process streaming.
---

# xpc-helper-architecture

Evaluate combined footprint/peak, IPC/spawn cost, SIGTERM temp cleanup, crash isolation, and atomic `rename` cache handoff.
