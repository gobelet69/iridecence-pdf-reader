# Reader profiling on synthetic fixtures

Run from the Reader checkout on macOS with Xcode and Python 3. Each invocation compiles optimized sources and creates fresh synthetic data in a unique directory under `/tmp`. The output shows that directory. The third argument selects an optional local Git revision as the source baseline, using the same measurement code and fixtures.

```bash
./perf/phase2/run.sh index 1 0e95000
./perf/phase2/run.sh index
./perf/phase2/run.sh serialize
./perf/phase2/run.sh geometry
./perf/phase2/run.sh scan-100 100
./perf/phase2/run.sh text-500
./perf/phase2/run.sh ocr
```

The index scenario includes 2,900 small PDFs, two 1,000-page PDFs, a corrupt input and a separate workspace. The matrix accepts `text-100`, `text-500`, `text-1000`, `scan-100`, `scan-500` and `scan-1000`. Use `scan-100` for repeated workspace and tab switches.

Each measurement row lists the stage, elapsed milliseconds, physical footprint in bytes, current and peak RSS in bytes, and cumulative process CPU in seconds. Thumbnail bytes measure image row stride times height. Image storage, physical footprint and resident memory are different quantities. Page jumps and zoom run without a compositor or input-to-display timing.

For process inspection, set `READER_PROBE_READY_FILE` to an unused path inside the profiling directory before running a reader scenario. The probe writes the observed surviving document addresses after the settle interval and keeps the offscreen window available for 20 seconds. Profile a disposable copy of the probe if the tools require debugging entitlements. Keep Instruments traces local because they can contain process metadata.
