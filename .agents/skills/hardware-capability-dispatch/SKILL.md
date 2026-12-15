---
name: hardware-capability-dispatch
description: Separate cached static hardware capabilities from dynamic thermal, memory-pressure, and power conditions.
---
# Hardware Capability Dispatch
1. Query static hardware traits (`memsize`, P/E cores, cache lines, GPU name) once at startup in `HardwareCapabilities`.
2. Track dynamic signals (`ProcessInfo.thermalState`, `DispatchSourceMemoryPressure`, `isLowPowerModeEnabled`) via observers, never hot polling.
3. Compute `AdaptiveResourcePolicy` budgets cleanly from static tier + dynamic pressure/thermal state.
