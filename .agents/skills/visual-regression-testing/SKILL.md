---
name: visual-regression-testing
description: Automated Light/Dark Visual QA screenshot capture and programmatic pixel/SSIM diffing to guarantee zero UI degradation.
---

# Visual Regression Testing

## Workflow
1. Capture Baseline screenshots from untouched `baseline-ref` build using `IRIDESCENCE_SWIFT_VISUAL_QA=1` with isolated `CFFIXED_USER_HOME` and `IRIDESCENCE_QA_CACHE_DIR`.
2. Capture Extreme screenshots identically after optimization changes.
3. Run programmatic image comparison across all Light, Dark, Sidebar, Palette, Settings, OCR, and Error screens (dimensions, pixel exact-match %, Mean Absolute Error, max channel delta).
4. Investigate and fix any unintended visual delta > threshold (note dynamic timestamps/log lines if any, and verify layout/glass/colors are untouched).
