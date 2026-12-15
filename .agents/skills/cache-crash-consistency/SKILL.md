---
name: cache-crash-consistency
description: Guarantee crash-safe atomic persistence and corruption recovery for binary caches.
---

# cache-crash-consistency

Write `.tmp` off-path, fsync/validate before `rename()`, unlink aborted `.tmp`, reject truncated/corrupt headers, never crash on launch.
