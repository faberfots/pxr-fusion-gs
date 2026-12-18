# Godot 4.8 desktop qualification

The desktop target for this work is Windows x86-64, Vulkan Forward+, NVIDIA RTX. Linux software Vulkan checks exercise portability. This record supplements the historical audit register.

## Loading

GSLoadJob streams the original header, vertex payload and any trailing data into the same bounded digest worker. GSRES files retain their separate payload checksum. A prepared-cache hit still verifies the mutable source against SHA-256 concurrently with validating the prepared chunks. Failed cache reads discard the partial upload and restart from source. Reopening an existing cache never depends on file dates alone.

The optional Windows extension uses CNG for the same SHA-256 contract. Build it with `rust/spatial_ml/build.ps1` or use the existing native setup tool. Without this extension the viewer uses Godot HashingContext. Machine-local DLLs and private assets stay out of Git. The GPU decoder accepts packed little-endian float blocks directly and continues to validate the input. Mixed types, ASCII and big-endian data use PLYDocument. A fragmented append can reuse the existing checkpoint and restore path once when free space is sufficient. Parked replacement and composition transactions keep their own allocation ownership.

### Repeated full-scene test

Godot 4.8 stable, Windows RTX 4070 Laptop, 1142 × 648, High, Bali plus Suzuki, 7,959,786 Gaussians. The same isolated project ran the prior d2d9e76 loaders and the updated loaders in alternating order with prepared caches and OS caching available. The scene test times the two load requests to ready, excluding engine startup. Each run passed all 16 scene checks.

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
