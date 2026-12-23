# water brushes

Paint with living water. This repository contains the native iPhone/iPad AR app and the browser canvas. Only **Water** and **Wave** remain; Pigment has been removed.

## Web

Open the deployed site, drag to paint, or choose **Start camera** and pinch thumb/index finger. Release to stop. **Rotate** inspects the 3D strokes. **Undo** and **Clear** remove artwork. Brush settings change width, motion and drawing depth. The first gesture replaces the example stroke. Camera frames are processed locally.

Run locally with `python3 -m http.server 8776` from the repository root. Camera access requires HTTPS or localhost. No bundler is needed; Three.js, MediaPipe WASM and the hand model are included in `vendor/`.

The browser has three explicit modes: 3D canvas, camera canvas, and Spatial AR. Ordinary camera mode estimates hand depth and overlays a 3D canvas; it does not anchor art to the physical room. **Enter AR** is shown only when the browser supports immersive WebXR. That path uses local-world tracking, hit tests, optional anchors and optional tracked hands. Native ARKit remains the iPhone/iPad route for world anchoring. Web materials use camera-background refraction and a stylized reflected view, not a full surrounding environment map.

Completed strokes continue moving. Geometry is bounded; old strokes are removed at an estimated 48 MiB artwork budget or 80 strokes. The camera can be stopped, inference is single-flight, hidden pages pause rendering, and obsolete geometry is disposed.

## iPhone / iPad

Open `ios/RipplesAR/RipplesAR.xcodeproj` in Xcode. Choose your signing team and an iOS 17+ device, then run the RipplesAR scheme. The scheme and bundle identifier remain stable for existing installations; the displayed name and upper-left title are **water brushes**.

Native features retained: ARKit anchoring, Vision pinch tracking, smooth round-capped strokes, short-dropout continuity, bounded prediction, Water/Wave shaders, hand-following depth of field, water-contact feedback and memory eviction. The source does not include signing certificates or build products.

## Checks

```sh
node tests/geometry.test.mjs
cd ios
swiftc -O -module-cache-path /tmp/water-brush-cache RipplesAR/SelectionGate.swift RipplesAR/BrushMath.swift Tests/main.swift -o /tmp/water-brush-tests
/tmp/water-brush-tests
```

Native arm64 compilation and deterministic regressions passed for the Water/Wave-only change. Camera/gesture tracking and spatial AR still require physical-device testing; do not equate build success with a visual acceptance test.

## Deploy

Cloudflare Pages serves the root static files; no build command is required for a web-only upload. The `ios/` sources are for Xcode, not a browser-installable app. Vendor code retains its included license notices.
