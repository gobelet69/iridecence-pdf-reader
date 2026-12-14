---
name: non-destructive-git-workflow
description: Strict isolation, clean staged commits, tags for every configuration, zero force/reset/push operations, and verified rollback scripts.
---

# Non-Destructive Git Workflow

## Rules
1. Never work in the original repository (`/Users/theodeville/Projets/Iridescence`), never touch `~/Documents/MASTER`, never modify `/Applications/*`, and **never** run `git push` or `git reset --hard`.
2. Keep all work on `experimental/extreme-performance` inside the independent clone.
3. Tag milestone stages locally (`baseline-ref`, `stage-swift-opt`, `stage-native-c-simd`, `stage-extreme-final`) so all 4+ configurations remain reproducible and inspectable.
4. Maintain `scripts/rollback.sh` to switch cleanly back to `baseline-ref` artifacts if needed.
