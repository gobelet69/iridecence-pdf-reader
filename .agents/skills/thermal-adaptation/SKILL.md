---
name: thermal-adaptation
description: Adapt background indexing, OCR, and prefetch parallelism to ProcessInfo.thermalState on fanless Apple Silicon.
---
# Thermal Adaptation
1. Observe `ProcessInfo.thermalStateDidChangeNotification` (`.nominal`, `.fair`, `.serious`, `.critical`).
2. Throttle background/speculative concurrency and batch sizes under `.serious`/`.critical` thermal pressure.
3. Never artificially slow an explicit user-triggered foreground action unless system stability requires it.
