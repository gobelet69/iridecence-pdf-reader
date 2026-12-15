---
name: macos-memory-pressure
description: Handle DispatchSourceMemoryPressure cleanly on 8 GB Apple Silicon.
---

# macos-memory-pressure

Evict reconstructible caches, release temporary pixel/index slabs, keep dirty user edits intact, and avoid triggering global swap spikes.
