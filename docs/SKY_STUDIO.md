# Sky3D in PXRFusion

Open the red PXRFusion control, choose **Lighting**, then **Sky & time**. **Ctrl+Shift+L** jumps directly to this tab while you explore. The shortcut leaves typing, placement and Drive alone.

## Try a sunset

1. Choose **Atmosphere → Golden Hour**. The app asks the installed Sky3D plugin when the evening sun reaches about 7° above the horizon for the current scene date and location.
2. Hold **Compare** to view the starting atmosphere. Release to return to the preview.
3. Choose **Clouds** to adjust the low cumulus layer and high clouds independently. Scroll down for the high layer. Zero drift speed freezes a layer. Negative speed reverses it.
4. Choose **Apply** to keep the changes together or **Cancel** to discard them. **Undo** restores the last applied group. Closing the panel, leaving the tab or starting a composition operation keeps the current preview. Holding Compare never saves the comparison image.

## Choose a time or an atmosphere

- **Jump to time** pauses the clock without changing the weather. Morning, Daylight, Sunset and Night jump to fixed local hours. Local sunrise and Local sunset find the horizon crossing simulated by Sky3D. A crossing may be unavailable near the poles. The colored timeline is a guide to the 24-hour day.
- **Atmosphere** changes multiple settings at once. Try Clear Morning, Overcast, Golden Hour or Moonlit Night. Golden Hour needs a descending sun that reaches the target elevation that day.
- **Clock** accepts local hours and minutes such as `09:42`. Enter a time or drag the strip to pause the cycle and disconnect the computer clock. **Cycle** runs a simulated day. Select **Time** to adjust its duration.
- **Time** also accepts a date in `YYYY-MM-DD` format, latitude, longitude and UTC offset in hours. North and east are positive. Fractional offsets such as `5.5` are supported. **Use computer clock** follows your computer's local date and time. Set the coordinates and UTC offset manually. No location service is contacted. The date, coordinates and clock choice are included when sharing a scene.

## What changes in a captured scene?

| Section | What to expect |
| --- | --- |
| Sky | Toggle Sky3D, generated sky, clouds, sun and moon, or fog. Switching Sky3D off and on preserves the previous layer choices. |
| Clouds | Change coverage, thickness, direction and drift speed for each layer. Low clouds also have a brightness control. |
| Fog | Set density, start distance and the distance where full strength is reached. The effect uses Godot scene depth. Captured Gaussian surfaces can respond differently from native meshes. |
| Light | Adjust sun, moon and ambient fill. Try **Soft mesh lighting** for dark GLB materials. Expand **Advanced atmosphere & exposure** for camera and tonemap exposure, shadow opacity, night transitions and diagnostic grids. |

Sky3D lights native geometry. A photographically captured sky can cover the generated sky, and light or shadows captured in a scan can remain visible. World exposure can change the final image. The source files, Gaussian color grade and Gaussian shadow opt-in remain separate. Use the **Gaussian** tab to adjust dynamic Gaussian shadows.

## Keep a look with a project

Choose **Save look**, enter a unique name and choose **Save**. You can store up to 12 custom looks per composition. Select a saved look from **Atmosphere**. To remove it, select it, open **Save look** and choose **Delete**. Use **Cancel** to reverse an uncommitted removal.

**Save the .pxrscene** to keep these looks on disk. Opening a composition restores its sky and looks. Adding a composition to an existing populated scene keeps your active sky. **Restore scene atmosphere** recalls the sky at scene open. Files saved before these settings were introduced remain readable.

A scene without Sky3D displays an unavailable message. A host may set `viewer.atmosphere.read_only` to revoke local atmosphere edits and discard any pending preview. These controls do not grant any new Cortex permissions.

## Verification

The existing `tests/sky_controls_checks.gd` suite exercises the main scene with actual controls, invalid input, comparison, undo, local permissions, serialization, legacy data and scene append. Run at 1142 × 648 and 1908 × 960 with the repository's isolated Godot checks. The optional third argument `sky` in `tests/large_scene_checks.gd` exercises a preview and cancellation with two resident Gaussian assets and checks the GPU buffer, population, transforms and color grade.
