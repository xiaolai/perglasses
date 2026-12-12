# Perglasses icon

The layered `AppIcon.icon` uses the user-designed eyeglasses silhouette on an
opaque blue gradient. The source path is preserved in `Assets/Glasses.svg`.
The system supplies the mask and edge lighting on macOS 26 and later, with
dark and monochrome appearance variants. The legacy `AppIcon.icns` serves
earlier macOS versions.

Render `appicon-small.svg` at 16 and 32 px and `appicon.svg` at the remaining
sizes in an `AppIcon.iconset`, then run
`iconutil -c icns AppIcon.iconset -o AppIcon.icns`.

Render `perglasses-tray.svg` and `perglasses-tray-paused.svg` at 72 px with transparent
backgrounds. Derive `perglasses-tray-dim.png` by multiplying the alpha channel of
`perglasses-tray.png` by 0.38. AppKit tints the 18-point template for the current
menu bar. Indexing and model downloads reveal the full-opacity glasses as
progress advances. Pausing displays two bars.
