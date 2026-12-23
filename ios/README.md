# water brushes — native iPhone / iPad

Open `RipplesAR/RipplesAR.xcodeproj` in Xcode. The RipplesAR scheme and bundle ID are unchanged; the displayed name is **water brushes**. Select your own signing team on another Mac.

Only Water and Wave remain. Pigment and material picking were removed at the user's request. Both brushes draw immediately with an index/thumb pinch and retain their animated surface after release. Camera frames remain local.

The latest native implementation retains ARKit world anchoring, Vision hand tracking, optional scene depth, smooth round-cap tube geometry, short-loss coasting/rejoin, bounded motion prediction, hand-depth-following blur, continuous autofocus, and stroke-contact droplets/feedback. Tap the canvas to hide or restore the interface. Undo/Clear remain available. Artwork is session-local; restart persistence is not implemented.

Water/Wave use per-material transmission properties and copied camera images. Do not reintroduce a single shared SCNMaterialProperty across different stroke materials, or retrieve it through KVC; PaintedStroke retains the property returned by makeMaterial. These changes address the earlier texture-update crash path. Sustained device testing is still required for general stability.

A bounded artwork budget removes oldest completed strokes first. Tracking loss stops or briefly coasts strokes; unrelated hand locations must never be bridged.

Run checks from this folder:

```sh
swiftc -O -module-cache-path /tmp/water-brush-cache RipplesAR/SelectionGate.swift RipplesAR/BrushMath.swift Tests/main.swift -o /tmp/water-brush-tests
/tmp/water-brush-tests
```

Native arm64 compilation and current regression tests passed after removing Pigment. Visual quality, room anchoring, real-hand prediction and long-session stability require device acceptance. The web version lives one directory above; ordinary browser camera mode is not ARKit world tracking.
