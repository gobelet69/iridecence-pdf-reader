# Apple Silicon Compatibility & Portability Report (Phase III)

**Target Product**: Iridescence PDF Reader Extreme III (`com.iridecence.pdfreader.extreme3`)  
**Target Platform**: Apple Silicon ARM64 native (`M1`–`M5+`, Standard/Pro/Max/Ultra), `macOS 26.0` minimum deployment target  
**Host Verification Machine**: MacBook Air `Apple M2` (`4P + 4E`, 8 GB unified memory, `Darwin 27.0.0`, macOS `27.0 (26A428)`, Xcode `27.3`, SDK `27.3`, Swift `6.4.4`, Apple Clang `21.0.0`)

---

## 1. Executive Summary
Phase II passed `-mcpu=apple-m2` in SwiftPM (`Package.swift`) and Xcode (`Iridescence.xcodeproj/project.pbxproj`). Phase III audits every compiler flag, object file, disassembly line, linked framework, and native C/ARM64 routine and standardizes builds on a portable `-mcpu=apple-m1` baseline paired with runtime feature discovery (`HardwareCapabilities`).

Static verification confirms **zero post-M1 instructions** across both executables (`213,522` disassembly lines in `Iridescence` and `10,422` lines in `IridescenceIndexer` in the Extreme II baseline scan; `post_m1_insns_app=0 post_m1_insns_helper=0` in `extreme3_bundle_audit.txt`), **zero private API dependencies**, and clean `minos 26.0` Mach-O headers.

---

## 2. Compiler Flag & ISA Disassembly Audit

### 2.1 Changes Implemented
| Target / File | Phase II Flag | Phase III Flag | Rationale |
|---|---|---|---|
| `Package.swift` (`cSettings`) | `-mcpu=apple-m2` | `-mcpu=apple-m1` | Baseline ARMv8.4-A/8.5-A codegen guaranteed on M1 through M5+ |
| `Iridescence.xcodeproj/project.pbxproj` | `OTHER_CFLAGS = -mcpu=apple-m2` | `OTHER_CFLAGS = -mcpu=apple-m1` | Eliminates accidental emission of M2+-only instructions |
| `iridx_simd.c` (`ir_is_ascii_fast`) | Always called `ir_is_ascii` or separate ASM | Dynamic length dispatch: `len < 256` -> `ir_is_ascii_arm64` (ASM), `len >= 256` -> `ir_is_ascii` (C+NEON) | Captures lower prologue overhead at short strings while keeping C+NEON peak bandwidth (`93.6 GB/s`) at larger buffers |

### 2.2 Object Diff & Microbenchmark A/B (`isa_audit/`)
- Object comparison (`diff_m1_vs_m2_iridx_simd.diff`, `diff_m1_vs_m2_iridx_store.diff`): compiling `iridx_simd.c` and `iridx_store.c` with `-mcpu=apple-m1` vs `-mcpu=apple-m2` produced **identical executable instructions** (diffs contained only object filenames).
- 5-round A/B microbenchmark comparison across 58 native cases (`isa_audit/isa_flag_ab_comparison.json`): `-mcpu=apple-m1` achieved a `-2.15%` median runtime delta vs `-mcpu=apple-m2` (`-1.87%` to `-10.73%` observed on representative `find_ci_decoy_arm64_asm` align=0/3 cases), confirming no throughput regression from targeting M1 baseline ISA.

### 2.3 Guarded Runtime Feature Detection
Instead of inferring microarchitecture capabilities from commercial marketing names (`"Apple M2"`), `HardwareCapabilities` (`Sources/IridescenceCore/HardwareCapabilities.swift`) queries public Darwin `sysctlbyname` booleans (`hw.optional.arm.AdvSIMD`, `FEAT_FP16`, `FEAT_DotProd`, `FEAT_LSE`, `FEAT_BF16`, `FEAT_I8MM`, `FEAT_SME`) alongside physical core topology (`hw.perflevel0.physicalcpu`, `hw.perflevel1.physicalcpu`, `hw.l1dcachesize`, `hw.l2cachesize`, `hw.cachelinesize`).

---

## 3. macOS 26.0+ & Bundle Verification

Verified directly in `benchmarks/results/phase3/extreme3_bundle_audit.txt`:
- **Bundle Identifier**: `com.iridecence.pdfreader.extreme3`
- **Version**: `3.0.0-extreme3`
- **URL Scheme**: `iridescence-reader-extreme3`
- **Mach-O Architectures**: `Iridescence` (`arm64` thin) and `IridescenceIndexer` (`arm64` thin)
- **Deployment Target**: `LC_BUILD_VERSION`: `platform 1 (macOS)`, `minos 26.0`, `sdk 27.3` (both app and helper)
- **Disassembly Gate**: `post_m1_insns_app=0`, `post_m1_insns_helper=0`
- **Code Signature**: `codesign --verify --deep --strict` valid on disk (`dSYM` preserved at `artifacts/extreme-v3/Iridescence.dSYM`)
- **Public Framework Linkage (`otool -L`)**: `Foundation`, `AppKit`, `CoreFoundation`, `CoreGraphics`, `CoreVideo`, `CryptoKit`, `IOKit`, `Metal`, `PDFKit`, `Vision`, plus standard weak Swift overlay libs. Suspicious-symbol grep (`isa_audit/suspicious_symbols.txt`) found only compiler Objective-C block runtime symbols (`__Block_copy`, `__Block_release`, `__NSConcreteStackBlock`); **0 private framework symbols**.

---

## 4. Compatibility Verification Matrix

| Dimension | Verification Level | Status & Notes |
|---|---|---|
| Apple M2 (4P+4E, 8 GB, macOS 27.0) | **Runtime & Physically Tested** | Full unit suite (`63/63`), Visual QA (`31/31`), Endurance, Fluidity, Security checks passed |
| Apple M1 Family | **Statically Verified** | `minos 26.0`, `arm64`, `-mcpu=apple-m1`, `0` post-M1 ISA instructions; not physically executed (hardware unavailable) |
| Apple M3 / M4 / M5+ & Pro/Max/Ultra | **Statically Verified / Architecturally Supported** | Clean ARMv8-A/NEON codegen, zero M2-specific assumptions, dynamic topology/memory scaling via `sysctl` (`8`–`128+` GB); not physically executed |
| macOS 26.0 Runtime Behavior | **Statically Verified Only** | Compiled with `minos 26.0`; physical host is macOS `27.0 (26A428)` (`macos-ai` Tart VM is macOS 14.8.7 and incompatible). macOS 26-specific runtime PDFKit internals remain unexecuted in this environment |
| Intel / x86_64 / Rosetta 2 | **Intentionally Excluded** | Thin `arm64` per Phase III specification |

---

## 5. Evidence Artifacts
- `benchmarks/results/phase3/isa_audit/isa_scan_extreme2.json`
- `benchmarks/results/phase3/isa_audit/isa_flag_ab_comparison.json`
- `benchmarks/results/phase3/isa_audit/static_compat.txt`
- `benchmarks/results/phase3/extreme3_bundle_audit.txt`
- `benchmarks/results/phase3/environment_baseline.json`
