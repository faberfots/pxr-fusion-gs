# Godot 4.8 desktop qualification

The desktop target for this work is Windows x86-64, Vulkan Forward+, NVIDIA RTX. Linux software Vulkan checks exercise portability. This record supplements the historical audit register.

## Loading

GSLoadJob streams the original header, vertex payload and any trailing data into the same bounded digest worker. GSRES files retain their separate payload checksum. A prepared-cache hit still verifies the mutable source against SHA-256 concurrently with validating the prepared chunks. Failed cache reads discard the partial upload and restart from source. Reopening an existing cache never depends on file dates alone.

The optional Windows extension uses CNG for the same SHA-256 contract. Build it with `rust/spatial_ml/build.ps1` or use the existing native setup tool. Without this extension the viewer uses Godot HashingContext. Machine-local DLLs and private assets stay out of Git. The GPU decoder accepts packed little-endian float blocks directly and continues to validate the input. Mixed types, ASCII and big-endian data use PLYDocument. A fragmented append can reuse the existing checkpoint and restore path once when free space is sufficient. Parked replacement and composition transactions keep their own allocation ownership.

### Repeated full-scene test

Godot 4.8 stable, Windows RTX 4070 Laptop, 1142 × 648, High, Bali plus Suzuki, 7,959,786 Gaussians. The same isolated project ran the prior d2d9e76 loaders (A) and the updated loaders (B) in the order A, B, B, A, A, B with prepared caches and OS caching available. Timing starts immediately after submitting the two requests and ends when loading completes. Each run passed all 14 scene checks. The [machine-readable comparison](audit/desktop-load-48.json) includes the six log digests.

| Loader | Times in ms | Mean | Median |
| --- | --- | ---: | ---: |
| Previous | 8669, 8591, 8838 | 8699 | 8669 |
| Updated with native verification | 3788, 4311, 4317 | 4139 | 4311 |

The mean improved by 2.10× on this fixture. A separate first import into an empty prepared-cache folder took 5651 ms with the updated loader. That run could still benefit from OS caching. The sample is too small to estimate tail latency or generalize to other hardware. The test scripts include loading_cache, loading_gpu, loading_parallel, loading_scheduler, loading_progressive, loading_checkpoint, migration_recovery, native_inference and large_scene.

## Dynamic resolution

Open Workspace settings → Performance. Automatic (default), Balanced and Maximum responsiveness reserve progressively more tile space. Maximum fidelity keeps the requested resolution. These are session settings. The quality preset still owns the target resolution and atlas budget. The panel reports tile usage, tracked GS memory, the last import or cache timing, and any temporary change.

The viewer can reduce render resolution to 25% of native. It takes six consecutive healthy samples with headroom before each recovery step. It discards pressure from retired targets and invalidates outstanding screen picks on resize. At minimum scale or in Maximum fidelity the viewer reports the limit and continues trying as the view changes. Reducing resolution cannot solve every case, for example when even a single tile exceeds capacity. Resolution control never changes the source files or resident population.

The rendering suite exercises a real one-pair GPU limit, recovery to a visible image, two consecutive injected overflows, late feedback, resource counts, full resolution restoration and fidelity mode. The same test passed locally at project defaults and with MSAA disabled. The workspace controls passed at 1142 × 648 and 1908 × 960.

## Cortex

The [Cortex guide](CORTEX.md) describes temporary history, session limits, reviewed commands and Undo. The conversation test compares persisted bytes before and after a discarded temporary session. The rendered panel checks exercise a temporary draft, restoration, command rejection, stale approval, approval, Undo and loss of permission. Layout and chat checks ran at 1142 × 648 and 1908 × 960.

The Windows native 0.4.4 build passed real local Qwen startup, cancellation, private questions, follow-up recall, MobileSAM image inference and ten tokenizer fixtures. The existing transport tests use synthetic requests. These results make no assertion about live cloud accounts, old credential revocation or external identity providers.

## Repeatable measurements

Run `large_scene_checks.gd` with the same two sources and the optional third argument `profile-source` to disable the prepared cache, or `profile-cache` to enable it. Populate the cache before timing warm trials. Neither option clears the OS file cache. Use an isolated candidate and the same GPU, editor, preset, window size and power conditions. The test drives a 0.25 m side-to-side camera motion, allows 12 initial frames and measures the following 120 presentation intervals. It checks every camera pose, population, tile overflow and scale. The nine pixel samples come after returning home, outside the timer.

Three source-mode runs on the same laptop with 7,959,786 Gaussians returned these results. The OS was under memory and disk pressure. Treat these numbers as a diagnostic sample. They cannot establish a cache speedup, a minimum FPS or a device-independent threshold.

| Run | Load ms | Frame median ms | Frame p95 ms | Frame max ms | Peak working set in bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 4121 | 57.62 | 60.26 | 61.18 | 1130553344 |
| 2 | 4327 | 57.89 | 61.11 | 62.23 | 1134956544 |
| 3 | 5003 | 58.22 | 60.94 | 61.57 | 1131008000 |

The working set was sampled on the Windows Godot process. Peak tracked GS GPU allocations were 3,435,972,892 bytes in all three trials. They exclude untracked driver and other engine allocations.

```text
python tools/check_load_regression.py --population 7959786 --before old1.log old2.log old3.log --after new1.log new2.log new3.log
```

The check compares medians and nearest-rank p95 load times. The default 10% tolerance is configurable with `--max-regression-percent`. With fixed-path logs it also compares the medians of the runs' frame medians and p95s and limits changes in median reference channels to 8/255. These nine samples are a smoke check. They cannot certify visual equivalence. With three trials the load p95 is the maximum. Use more trials for tail estimates. Logs without frame profiles support load-only comparisons. Match source versions and cache conditions independently.

## Windows packaging

Use a fresh destination. Build native dependencies first for local inference. The production route verifies the editor series and the pinned optimized template, keeps the real main scene, omits QA scripts, unused images, icons, video and debug libraries, and checks credits and notices in the export log. The default production build retains the project's app-data name. Use an isolated name for local smoke tests.

```powershell
python tools/package_candidate.py --production --godot $editor --engine $template --engine-kind release-template --output build/app --user-data-name "GS Main Smoke"
python tools/package_integrity.py --package build/app --receipt-sha256 $trustedReceiptDigest
python tools/check_packaged_startup.py --package build/app --gpu
python tools/qualify_release.py --godot $editor --template $template --output build/qa
```

Keep the receipt digest from the build in a separate trusted record. Both launch checks verify the complete file inventory, including native libraries and optional resources. The adjacent receipt alone cannot establish publisher identity. The application candidate is unsigned. Publisher signing, the remaining asset rights review and testing on a separate clean computer are still outstanding. Do not distribute test logs, private datasets or account settings.

On Windows the production export contained 717 logged resource entries and 133 external files covered by its receipt. Vulkan startup completed at 1142 × 648 with zero export warnings. The separate optimized QA build passed 35 checks, including Drive, floor contact, the grid below Y=0, mixed scenes, native image inference and transform isolation. The QA package used generated fixtures.

For a separate offline pack use `powershell.exe -NoProfile -File tools/verify_cortex_bundle.ps1 -Destination X:\Transfer\cortex` with a new destination. Use `-BundleRoot` to verify an existing offline folder against the matching trusted checkout. Packaging with `--include-cortex` uses that same copy routine. Only declared models, libraries, dependencies, licenses and metadata travel. The transfer verifies source and destination and publishes the folder after verification. The local 5.28 GiB set passed 84 file checks. A small isolated transfer tested refusal to overwrite an existing folder, rejection of altered data and omission of unlisted files. A second full offline installation has not been tested.
