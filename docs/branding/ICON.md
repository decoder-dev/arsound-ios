# Crossound · app icon

**Crossound by decoder-dev** uses a single mark: two rounded signal paths exchange places. One continues uninterrupted while the other recedes at the crossing. It reads as an X without lettering, an arrowhead or a third-party service logo. The warm default palette echoes the app’s terracotta accent. The primary silhouette, optical center and spacing stay the same in every appearance.

## Source and exports

`Crossound.svg` is the editable master. Its normal SVG colors are the default appearance; the `data-dark` and `data-tinted` attributes supply alternate colors for the same geometry. Inkscape 1.4 or newer and Python 3 can regenerate the checked-in assets; neither is needed for an app build:

```sh
python3 docs/branding/render.py
```

The `AppIcon` asset catalog ships three 1024 × 1024 masters. No bitmap has a baked-in corner mask, text, bevel or shadow.

| Asset | Purpose |
| --- | --- |
| `Crossound.png` | Opaque RGB. Unconditional default, including iOS 17 and the App Store icon. |
| `Crossound-dark.png` | Transparent background for the system’s dark tile, with two warm signal colors. |
| `Crossound-tinted.png` | Opaque 8-bit grayscale. The distinct brightness of the two bands survives the user’s selected tint. |

Use the unmasked source when packaging the app. Preview masking belongs to the system. See [Apple HIG: App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons/) and [Configuring your app icon using an asset catalog](https://developer.apple.com/documentation/xcode/configuring-your-app-icon).
