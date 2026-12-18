# GS compositions

Use **Scene → Save scene** to save a `.pxrscene` composition. Use **Import**, drag and drop, recent files or **Open scene** in Scene Navigator to load one. Import adds to the current scene by default. **Clear scene before importing** replaces the current composition. Opening in an empty viewer also restores the saved camera and atmosphere.

Linked scenes keep a relative source path and the original absolute path. If an original moved, use [Find missing scene files](MIXED_SCENES.md#recover-moved-originals). For a portable copy, enable **Include asset files** and move the adjacent assets folder with the document. Repeated instances of the same source share storage and keep separate transforms.

Each model retains its stable identity, full world-space Transform3D matrix, import kind, name, visibility, cast/receive settings and complete population. Matrices preserve XYZ translation, rotation, nonuniform scale, reflection and shear without converting through Euler angles. The active/multiple selection, camera mode/pose/lens, orbit center, protection setting, image grade, renderer basis/scale and directional-light settings are also restored. GPU allocation preferences stay local; opening a scene that exceeds the current atlas is rejected without downsampling.

The model toolbar has a **vertical dotted grip on its left edge**. Drag it to move the toolbar; its normalized position is saved in the existing layout preferences. **System → Reset floating layout** returns it to automatic placement. The 67% UI scale, 33% background opacity, world-aligned gizmos and existing transform undo/redo remain in effect.

## Import an object or environment

The Import panel offers **Auto**, **Object**, and **Environment**. The same choice applies to Browse, file drop and recent files; the placement HUD also allows an override while a file loads or an object preview is pending. Auto uses the existing configurable 10-metre longest rendered-bounds threshold for each scan. Auto resolves once when the interactive import is ready, so later object scaling cannot turn it into an environment. This is a size heuristic, not semantic recognition: choose Object for a large vehicle or sculpture, or Environment for a small room.

**Object** retains surface placement. **Environment** skips placement and preserves its original full transform. After loading, the free-look camera enters the environment using the established sample-weighted horizontal centre and the 10th-percentile floor height plus 1.7 metres, subject to the existing floor/collider protection. Other loaded objects do not bias this entry calculation. A pending object changed to Environment first restores its initial source transform.

**Home view** returns to the selected environment, or the most recently loaded visible environment when an object is selected. **Frame selected** also enters a selected environment; Frame all retains the overall composition view. Scene Navigator includes the per-node type override and **Enter environment**. XYZ movement, rotation, scale, selection, undo/redo and floating toolbar movement remain available for all nodes. If a previously misplaced environment has already been confirmed, select it, use the existing **Reset transform** to restore its original pose, choose Environment, then **Enter environment**. Reset changes that selected transform; it does not rebuild the rest of the scene.

Opening a `.pxrscene` never runs interactive object placement or automatic environment entry: all saved matrices and the saved camera restore as authored. Version-one scenes without the optional `import_kind` field remain compatible and default to Auto. Scans have no added file-size cap and remain subject to the existing atlas capacity.

## Place an imported model

Choose a PLY/GSRES through Import, drop it into the viewport, or choose it from recent files. The complete model loads into the existing atlas while remaining hidden. A marker and, once ready, a bounds outline preview the placement. Move the pointer onto a GS surface, an ordinary collision surface or the reference floor. **Left click**, **Enter** or **Place here** confirms; **Escape** or **Cancel** removes only the pending import. **Keep original** completes the import at its original transform, including the established first-import framing behavior. Orientation and scale stay as imported; the existing transform tools handle later adjustments.

**Base centre** uses the full rendered-world bounding box. **Model origin** uses the imported origin. Bounds include captured ground patches and outliers, so the origin option and existing XYZ controls remain useful for asset-specific adjustment. GS placement uses the renderer's picked Gaussian point; it does not reconstruct a physical surface or add GS collision geometry. Ordinary surfaces require physical colliders. The reference grid remains a fallback and cannot override a visible GS hit, including scans below the guide floor. Other collision geometry competes by distance.

Camera navigation stays available. Confirmation is tied to its cursor/view snapshot, and asynchronous picks use request identities; moving the view invalidates an uncommitted confirmation. The hidden pending model cannot pick itself. Saved-scene commands wait for placement to finish, so an unfinished import cannot leak into a composition document. Clearing the scene cancels pending placement, and teardown releases its worker/atlas ownership. The placement HUD uses an authored scene and the shared theme/density, with a position that keeps the marker clear.

## Move the main control

Hold the **left mouse button on the PXRFusion medallion** and drag. A short click still expands/collapses the orbit; movement beyond a small threshold starts a drag. Both expanded and compact states save their current position in the existing layout file. Focus loss releases the gesture and camera blocker. Screen-edge clamping keeps the control reachable, and System's layout reset remains available. The startup layout establishes the correct dimensions before restoring the saved position.

Current documents use version 2 of the UTF-8 JSON format `PXRFusion GS scene`. The loader also accepts version 1. Each transform has 12 numbers covering three basis columns and an origin. Source fingerprints are checked with SHA-256 before replacement and during loading. Scene descriptions are limited to 16 MiB and 16,384 models. The loader also enforces GPU capacity and validates native mesh dependencies.

Raw replacement imports keep the prior scene recoverable until loading and placement succeed. The viewer can retain the original atlas allocations or checkpoint them to disk when space is tight. Saved-scene replacement uses a disk checkpoint. Cancelling or failing an import restores the previous models, poses and selection. If device recovery itself fails, the viewer reports the retained checkpoint path.

Scene saving and relinking are local user actions. No assistant command can choose a folder, relink or save a scene. The files describe Gaussian and GLB/glTF assets and their view. Arbitrary scripts and project plugins are outside this format.

## Sky & time

Open **Lighting → Sky & time** with **Ctrl+Shift+L** or search for clouds with **Ctrl+K**. The [Sky3D guide](SKY_STUDIO.md) covers preview, undo, saved looks, clock and visibility settings.

Sky3D lighting affects the world and enabled dynamic shadows; exposure can affect the whole rendered frame. Captured GS lighting/shadows are already baked into the data and cannot be removed or physically relit by moving the sun. Image studio remains the owner of the GS grade. These controls do not alter source splats, transforms, atlas settings or Gaussian-shadow opt-in. Scenes without a Sky3D node show an unavailable state. No new plugin is needed.
