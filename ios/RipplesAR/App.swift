import UIKit
import ARKit
import SceneKit
import Vision
import CoreImage
import AVFoundation

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Ripples", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = PaintController()
        self.window = window; window.makeKeyAndVisible()
    }
}

// Copy camera bytes and value types so Vision/materials never retain ARKit frame-pool buffers.
struct CameraSnapshot {
    let timestamp: Double
    let capturedImage: CVPixelBuffer
    let transform: simd_float4x4
    let intrinsics: simd_float3x3
    let imageResolution: CGSize
    let displayTransform: CGAffineTransform
    let depthWidth: Int, depthHeight: Int
    let depths: [Float]
    let featurePoints: [SIMD3<Float>]

    init?(frame: ARFrame, orientation: UIInterfaceOrientation, viewport: CGSize) {
        featurePoints = frame.rawFeaturePoints.map { Array($0.points.prefix(2500)) } ?? []
        let source = frame.capturedImage
        let w = CVPixelBufferGetWidth(source), h = CVPixelBufferGetHeight(source)
        var copy: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, CVPixelBufferGetPixelFormatType(source), nil, &copy) == kCVReturnSuccess,
              let copy else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly); CVPixelBufferLockBaseAddress(copy, [])
        let planeCount = CVPixelBufferGetPlaneCount(source)
        if planeCount > 0 {
            for plane in 0..<planeCount {
                if let src = CVPixelBufferGetBaseAddressOfPlane(source, plane), let dst = CVPixelBufferGetBaseAddressOfPlane(copy, plane) {
                    let sourceRow = CVPixelBufferGetBytesPerRowOfPlane(source, plane), destRow = CVPixelBufferGetBytesPerRowOfPlane(copy, plane)
                    for row in 0..<CVPixelBufferGetHeightOfPlane(source, plane) { memcpy(dst.advanced(by: row*destRow), src.advanced(by: row*sourceRow), min(sourceRow,destRow)) }
                }
            }
        } else if let src = CVPixelBufferGetBaseAddress(source), let dst = CVPixelBufferGetBaseAddress(copy) {
            let sourceRow = CVPixelBufferGetBytesPerRow(source), destRow = CVPixelBufferGetBytesPerRow(copy)
            for row in 0..<h { memcpy(dst.advanced(by: row*destRow), src.advanced(by: row*sourceRow), min(sourceRow,destRow)) }
        }
        CVPixelBufferUnlockBaseAddress(copy, []); CVPixelBufferUnlockBaseAddress(source, .readOnly)
        for key in [kCVImageBufferYCbCrMatrixKey,kCVImageBufferColorPrimariesKey,kCVImageBufferTransferFunctionKey] {
            if let value = CVBufferCopyAttachment(source,key,nil) { CVBufferSetAttachment(copy,key,value,.shouldPropagate) }
        }
        capturedImage = copy; timestamp = frame.timestamp; transform = frame.camera.transform
        intrinsics = frame.camera.intrinsics; imageResolution = frame.camera.imageResolution
        displayTransform = frame.displayTransform(for: orientation, viewportSize: viewport)
        if let buffer = frame.sceneDepth?.depthMap {
            depthWidth = CVPixelBufferGetWidth(buffer); depthHeight = CVPixelBufferGetHeight(buffer)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: Float.self) {
                let stride = CVPixelBufferGetBytesPerRow(buffer)/4
                var values = [Float](); values.reserveCapacity(depthWidth*depthHeight)
                for y in 0..<depthHeight { values.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: y*stride), count: depthWidth)) }
                depths = values
            } else { depths = [] }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        } else { depthWidth = 0; depthHeight = 0; depths = [] }
    }
}

final class PaintedStroke {
    let node = SCNNode()
    let material: SCNMaterial
    let kind: BrushKind
    var transmission: SCNMaterialProperty?
    var points: [SIMD3<Float>] = []
    var bytes = 0, revision = 0, renderedRevision = -1
    init(material: SCNMaterial, kind: BrushKind) { self.material = material; self.kind = kind }
}

#if DEBUG
/// Append-only diagnostic log inside the app's Documents folder (pulled with devicectl for tuning).
let strokeDebugLog: (String) -> Void = { message in
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("strokes.log")
    let line = String(format: "%.3f %@\n", Date().timeIntervalSince1970, message)
    guard let data = line.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile(); handle.write(data); try? handle.close()
    } else {
        try? data.write(to: url)
    }
}
#endif

final class PaintController: UIViewController, ARSessionDelegate, ARSCNViewDelegate, UIGestureRecognizerDelegate {
    let ar = ARSCNView(frame: .zero)
    let label = UILabel()
    let brushChoice = UISegmentedControl(items:["Water","Wave"])
    var brushKind: BrushKind = .water
    let visionQueue = DispatchQueue(label: "ripples.hand", qos: .userInitiated)
    let meshQueue = DispatchQueue(label: "ripples.mesh", qos: .userInitiated)
    let textureQueue = DispatchQueue(label: "ripples.texture", qos: .userInitiated)
    var meshBusy = false
    let request = VNDetectHumanHandPoseRequest()
    let ci = CIContext(options: [.cacheIntermediates: false])
    var cameraTransmission: UIImage?
    var lastTransmissionTime = -Double.infinity
    var cameraMapping = CGAffineTransform.identity
    var environmentSource: ObjectIdentifier?
    // Depth of field: focus follows the depth of the hand being used to draw.
    var focusDistance: Float = 0.45
    var depthOfFieldReady = false
    var lastFocusApplied: Float = -1
    // Capture-device control: 0.5x ultra-wide zoom + continuous autofocus.
    var captureDevice: AVCaptureDevice?
    var lensObservation: NSKeyValueObservation?
    var lensPosition: Float = 1
    var captureRetryFrame = 0
    // Gesture continuity: brief Vision dropouts and pinch jitter must not split a moving stroke.
    var handLostSince: Double?
    var releaseSince: Double?
    var demoDrawn = false
    var trackingWasNormal = false
    var lastTrackingLog = -1.0
    // Stroke continuity: brief occlusion / tracking hiccups hold the stroke; a re-pinch near
    // the last end rejoins it instead of leaving a tapered, fringed break in the middle.
    var trackingLostSince: Double?
    var lastFinished: PaintedStroke?
    var lastFinishedAt: Double = -1
    var lastActivityTime: Double = 0
    var reopenCount = 0
    var processing = false, lastFrame = 0.0, epoch = 0
    var anchor: ARAnchor?, root: SCNNode?
    var strokes: [PaintedStroke] = [], stroke: PaintedStroke?
    var strokeFilter = StrokeFilter()
    var lastRaw: SIMD3<Float>?, lastRawTime = 0.0
    let artworkBudget = 48*1024*1024
    var down = false, pinchSince: Double?
    var selection = SelectionGate()
    var palmCalibration: Float?, depthEstimate: Float = 0.45
    let fingerDot = UIView(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
    var lastSelection = -Double.infinity, selectionCooldownUntil = 0.0
    var lastSurface: SIMD3<Float>?, lastSurfaceTime = 0.0
    let cursor = SCNNode(geometry: SCNSphere(radius: 0.004))
    var topBar: UIStackView?
    var uiHidden = false

    override func viewDidLoad() {
        super.viewDidLoad()
        ar.frame = view.bounds; ar.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(ar); ar.delegate = self; ar.session.delegate = self; ar.session.delegateQueue = .main
        ar.scene = SCNScene(); ar.automaticallyUpdatesLighting = true; ar.autoenablesDefaultLighting = true
        ar.antialiasingMode = .multisampling4X
        ar.scene.lightingEnvironment.contents = studioEnvironment()
        ar.scene.lightingEnvironment.intensity = 0.8
        cursor.geometry?.firstMaterial?.diffuse.contents = UIColor.white
        ar.scene.rootNode.addChildNode(cursor); cursor.isHidden = true
        request.maximumHandCount = 1
        brushChoice.selectedSegmentIndex = 0
        brushChoice.selectedSegmentTintColor = UIColor.white.withAlphaComponent(0.8)
        brushChoice.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        brushChoice.translatesAutoresizingMaskIntoConstraints = false
        brushChoice.addTarget(self,action:#selector(changeBrush),for:.valueChanged)
        view.addSubview(brushChoice)
        fingerDot.isUserInteractionEnabled = false; fingerDot.layer.cornerRadius = 12
        fingerDot.layer.borderWidth = 2; fingerDot.layer.borderColor = UIColor.white.cgColor
        fingerDot.backgroundColor = UIColor.white.withAlphaComponent(0.2); fingerDot.isHidden = true
        view.addSubview(fingerDot)
        label.textColor = .white; label.font = .systemFont(ofSize: 15, weight: .medium)
        label.numberOfLines = 0; label.textAlignment = .center
        label.backgroundColor = UIColor.black.withAlphaComponent(0.45); label.layer.cornerRadius = 16; label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(label)
        let title = UILabel(); title.text = "water brushes"; title.textColor = .white; title.font = .systemFont(ofSize: 20, weight: .light)
        let undo = UIButton(type: .system); undo.setTitle("Undo", for: .normal); undo.addTarget(self, action: #selector(undoStroke), for: .touchUpInside)
        let clear = UIButton(type: .system); clear.setTitle("Clear", for: .normal); clear.addTarget(self, action: #selector(clearStrokes), for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [title, UIView(), undo, clear]); bar.spacing = 18; bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(bar); topBar = bar
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleInterface))
        tap.cancelsTouchesInView = false; tap.delegate = self
        view.addGestureRecognizer(tap)
        NSLayoutConstraint.activate([
            brushChoice.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:14), brushChoice.centerXAnchor.constraint(equalTo:view.centerXAnchor), brushChoice.widthAnchor.constraint(equalToConstant:240), brushChoice.heightAnchor.constraint(equalToConstant:32),
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12), bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            label.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20), label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20), label.heightAnchor.constraint(greaterThanOrEqualToConstant: 64)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        resume()
    }
    /// Tap anywhere that is not a control to hide the whole interface (including the fingertip
    /// markers) for a clean view; tap again to bring it back.
    @objc func toggleInterface() {
        uiHidden.toggle()
        brushChoice.isHidden = uiHidden
        label.isHidden = uiHidden
        topBar?.isHidden = uiHidden
        fingerDot.isHidden = uiHidden
        if uiHidden { cursor.isHidden = true }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var candidate = touch.view
        while let current = candidate {
            if current is UIControl { return false }
            candidate = current.superview
        }
        return true
    }
    var idleHint: String {
        switch brushKind {
        case .water: return "Water · pinch and draw in space"
        case .neon: return "Wave · pinch and draw in space"
        }
    }
    @objc func changeBrush() {
        finish("changeBrush"); lastFinished = nil; selection.reset()
        brushKind = [BrushKind.water, .neon][min(1, max(0, brushChoice.selectedSegmentIndex))]
        label.text = idleHint
    }
    @objc func resume() {
        guard UIApplication.shared.applicationState == .active else { return }
        ar.isPlaying = true; ar.scene.isPaused = false
        guard ARWorldTrackingConfiguration.isSupported else { label.text = "This device cannot run AR world tracking."; return }
        let config = ARWorldTrackingConfiguration(); config.planeDetection = [.horizontal, .vertical]; config.environmentTexturing = .automatic
        config.isAutoFocusEnabled = true
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { config.sceneReconstruction = .mesh }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { config.frameSemantics.insert(.personSegmentationWithDepth) }
        ar.session.run(config)
        configureCaptureDevice()
        label.text = idleHint
    }
    @objc func pause() {
        epoch += 1; finish("pause"); lastFinished = nil; selection.reset(); fingerDot.isHidden = true
        ar.isPlaying = false; ar.scene.isPaused = true; ar.session.pause(); request.cancel()
    }
    /// Start the primary AR camera at 0.5x ultra-wide when the capture device supports it, and
    /// keep continuous autofocus on so the lens position can drive depth of field.
    func configureCaptureDevice() {
        guard captureDevice == nil else { return }
        guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else {
            NSLog("AR capture device not available yet")
            return
        }
        captureDevice = device
        let minZoom = device.minAvailableVideoZoomFactor, maxZoom = device.maxAvailableVideoZoomFactor
        let constituents = device.constituentDevices.map { "\($0.deviceType.rawValue)" }.joined(separator: ",")
        NSLog("AR capture device: %@ type %@ virtual %d constituents [%@] active %@ zoom %.2f..%.2f current %.2f", device.localizedName, device.deviceType.rawValue, device.isVirtualDevice ? 1 : 0, constituents, device.activePrimaryConstituent?.deviceType.rawValue ?? "none", Double(minZoom), Double(maxZoom), Double(device.videoZoomFactor))
        do {
            try device.lockForConfiguration()
            let wide: CGFloat = 0.5
            if minZoom <= wide && wide <= maxZoom { device.videoZoomFactor = wide; NSLog("AR zoom set to 0.5x") }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.unlockForConfiguration()
        } catch {
            NSLog("AR capture device configuration failed: %@", error.localizedDescription)
        }
        lensPosition = device.lensPosition
        lensObservation = device.observe(\.lensPosition, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            DispatchQueue.main.async { self?.lensPosition = value }
        }
    }
    func finish(_ reason: String = "") {
        if let current = stroke {
            if current.points.count >= 2 {
                lastFinished = current; lastFinishedAt = lastActivityTime
            } else {
                current.node.removeFromParentNode(); strokes.removeAll { $0 === current }
            }
        }
        #if DEBUG
        if let current = stroke { NSLog("Stroke finished (%@): %d pts, t=%.2f", reason, current.points.count, lastActivityTime) }
        strokeDebugLog("finish \(reason) pts=\(stroke?.points.count ?? 0) strokes=\(strokes.count) reopened=\(reopenCount) handLost=\(handLostSince != nil) down=\(down)")
        #endif
        down = false; pinchSince = nil; stroke = nil
        handLostSince = nil; releaseSince = nil; trackingLostSince = nil
        strokeFilter.reset(); lastRaw = nil
        enforceBudget()
    }
    func enforceBudget() {
        while strokes.reduce(0, { $0+$1.bytes+$1.points.count*16+4096 }) > artworkBudget,
              let oldest = strokes.first, oldest !== stroke {
            oldest.node.removeFromParentNode(); strokes.removeFirst()
        }
    }
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        let count = max(1,strokes.count/3)
        for _ in 0..<count {
            guard let oldest = strokes.first, oldest !== stroke else { break }
            oldest.node.removeFromParentNode(); strokes.removeFirst()
        }
        cameraTransmission = nil
        lastTransmissionTime = -Double.infinity
        ci.clearCaches()
    }
    @objc func undoStroke() { finish("undo"); lastFinished = nil; strokes.popLast()?.node.removeFromParentNode() }
    @objc func clearStrokes() { finish("clear"); lastFinished = nil; strokes.forEach { $0.node.removeFromParentNode() }; strokes.removeAll() }
    func sessionWasInterrupted(_ session: ARSession) { epoch += 1; finish("interrupted"); lastFinished = nil; cursor.isHidden = true; label.text = "AR paused. Drawing stopped." }
    func sessionInterruptionEnded(_ session: ARSession) { resume() }
    func session(_ session: ARSession, didFailWithError error: Error) { finish("session error"); lastFinished = nil; label.text = error.localizedDescription }
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard UIApplication.shared.applicationState == .active else { return }
        let tracking = frame.camera.trackingState
        if case .normal = tracking {
            if !trackingWasNormal { trackingWasNormal = true; trackingLostSince = nil; NSLog("AR tracking normal") }
        } else {
            if trackingWasNormal || (frame.timestamp - lastTrackingLog) > 1.0 {
                trackingWasNormal = false; lastTrackingLog = frame.timestamp
                NSLog("AR tracking not normal: %@", String(describing: tracking))
            }
            epoch += 1
            if down {
                if trackingLostSince == nil { trackingLostSince = frame.timestamp }
                if frame.timestamp - (trackingLostSince ?? frame.timestamp) > 0.60 { finish("tracking lost") }
            }
            cursor.isHidden = true; fingerDot.isHidden = true; root?.isHidden = true; selection.reset()
            label.text = "Move slowly — recovering spatial tracking."; return
        }
        root?.isHidden = false
        #if DEBUG
        if !demoDrawn, ProcessInfo.processInfo.arguments.contains("--demo"), let demoFrame = ar.session.currentFrame {
            demoDrawn = addDemoStrokes(demoFrame)
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("--dof-test") {
            // Debug fixture: freeze focus and ignore the hand so DoF / shader output can be judged from a screenshot.
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "--focus"), i+1 < ProcessInfo.processInfo.arguments.count, let f = Float(ProcessInfo.processInfo.arguments[i+1]) { focusDistance = f }
            updateDepthOfField()
            return
        }
        if captureDevice == nil { captureRetryFrame += 1; if captureRetryFrame % 45 == 0 { configureCaptureDevice() } }
        updateDepthOfField()
        guard !processing, frame.timestamp - lastFrame > 0.012 else { return }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        guard let snapshot = CameraSnapshot(frame: frame, orientation: orientation, viewport: ar.bounds.size) else { return }
        processing = true; lastFrame = frame.timestamp
        let generation = epoch
        let updateTransmission = !strokes.isEmpty && frame.timestamp-lastTransmissionTime >= 0.05
        if updateTransmission { lastTransmissionTime = frame.timestamp }
        // Vision runs on the unrotated sensor image. All depth/image coordinates stay in that same basis.
        // Hand results go straight to the main thread; the refraction camera texture is converted on a
        // separate queue so it never delays the fingertip.
        visionQueue.async { [weak self] in
            guard let self else { return }
            var points: [VNHumanHandPoseObservation.JointName: VNRecognizedPoint]?
            autoreleasepool {
                do { try VNImageRequestHandler(cvPixelBuffer: snapshot.capturedImage, orientation: .up).perform([self.request]); points = try self.request.results?.first?.recognizedPoints(.all) } catch { points = nil }
            }
            DispatchQueue.main.async {
                self.processing = false
                guard generation == self.epoch, UIApplication.shared.applicationState == .active else { return }
                guard let currentTime = self.ar.session.currentFrame?.timestamp, currentTime - snapshot.timestamp < 0.5 else { self.selection.reset(); return }
                self.consume(points, frame: snapshot)
            }
            if updateTransmission {
                self.textureQueue.async { [weak self] in
                    guard let self else { return }
                    var cameraImage: CGImage?
                    autoreleasepool {
                        let camera = CIImage(cvPixelBuffer: snapshot.capturedImage)
                        let reduced = camera.transformed(by:CGAffineTransform(scaleX:768/camera.extent.width,y:768/camera.extent.width))
                        cameraImage = self.ci.createCGImage(reduced,from:reduced.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,deferred:false)
                    }
                    guard let cameraImage else { return }
                    DispatchQueue.main.async {
                        guard generation == self.epoch, UIApplication.shared.applicationState == .active else { return }
                        let image = UIImage(cgImage:cameraImage)
                        self.cameraTransmission = image
                        self.cameraMapping = snapshot.displayTransform.inverted()
                        SCNTransaction.begin(); SCNTransaction.disableActions = true
                        for record in self.strokes {
                            record.transmission?.contents = image
                            self.bindCamera(record.material)
                        }
                        SCNTransaction.commit()
                    }
                }
            }
        }
    }
    func consume(_ points: [VNHumanHandPoseObservation.JointName: VNRecognizedPoint]?, frame: CameraSnapshot) {
        func point(_ name: VNHumanHandPoseObservation.JointName) -> CGPoint? {
            guard let p = points?[name], p.confidence > 0.22 else { return nil }
            return CGPoint(x: p.location.x, y: 1 - p.location.y)
        }
        var tip = point(.indexTip)
        // If the fingertip itself is occluded, continue along the finger from the DIP/PIP joints.
        if tip == nil, let pip = point(.indexPIP), let dip = point(.indexDIP) {
            tip = CGPoint(x: dip.x + (dip.x - pip.x)*0.55, y: dip.y + (dip.y - pip.y)*0.55)
        }
        let wristPoint = point(.wrist)
        let knuckle = point(.middleMCP) ?? point(.indexMCP) ?? point(.ringMCP) ?? point(.littleMCP)
        guard let index = tip, wristPoint != nil || knuckle != nil else {
            selection.reset(); cursor.isHidden = true
            let time = frame.timestamp
            if down {
                // Vision occasionally drops a moving hand for a few frames. Coast along the
                // current velocity instead of ending the stroke; stop only if the hand stays lost.
                if handLostSince == nil {
                    handLostSince = time
                    #if DEBUG
                    strokeDebugLog("hand lost while drawing (holding)")
                    #endif
                }
                if time - (handLostSince ?? time) <= 1.20 {
                    coast(to: time)
                    fingerDot.isHidden = true
                    label.text = "Drawing · release to stop"
                } else {
                    finish("hand lost"); fingerDot.isHidden = true
                    label.text = "Show your hand to the rear camera.\nKeep your index finger and thumb visible."
                }
            } else {
                handLostSince = nil; fingerDot.isHidden = true
                label.text = "Show your hand to the rear camera.\nKeep your index finger and thumb visible."
            }
            return
        }
        handLostSince = nil
        lastActivityTime = frame.timestamp
        let size = frame.imageResolution
        func length(_ a: CGPoint, _ b: CGPoint) -> Float { Float(hypot((a.x-b.x)*size.width, (a.y-b.y)*size.height)) }
        // Palm length: wrist to middle knuckle. If the wrist is occluded, derive it from the
        // knuckle span instead of dropping the hand and splitting the stroke.
        let palm: Float
        if let w = wristPoint, let k = point(.middleMCP) ?? point(.indexMCP) {
            palm = max(20, length(w, k))
        } else if let a = point(.indexMCP), let b = point(.littleMCP) {
            palm = max(20, length(a, b) * 1.32)
        } else if let w = wristPoint, let k = knuckle {
            palm = max(20, length(w, k))
        } else {
            palm = 45
        }
        let thumb = point(.thumbTip) ?? point(.thumbIP).map { ip -> CGPoint in
            let base = point(.thumbMP) ?? ip
            return CGPoint(x: ip.x + (ip.x - base.x)*0.45, y: ip.y + (ip.y - base.y)*0.45)
        }
        let thumbRatio: Float? = thumb.map { length(index, $0) / palm }
        let ratio = thumbRatio ?? Float.infinity
        let time = frame.timestamp
        let dip = point(.indexDIP) ?? point(.indexPIP) ?? knuckle ?? index
        let dx = index.x - dip.x, dy = index.y - dip.y, norm = max(0.001, hypot(index.x-dip.x, index.y-dip.y))
        let target = CGPoint(x: min(0.98, max(0.02, index.x+dx/norm*0.025)), y: min(0.98, max(0.02, index.y+dy/norm*0.025)))
        let innerTip = CGPoint(x: index.x*0.75+dip.x*0.25, y: index.y*0.75+dip.y*0.25)
        let measured = depth(innerTip, frame: frame)
        var uncalibrated = frame.intrinsics.columns.1.y * 0.075/palm
        if let left = point(.indexMCP), let right = point(.littleMCP) {
            let width = max(12,length(left,right))
            uncalibrated = min(uncalibrated,frame.intrinsics.columns.0.x*0.065/width)
        }
        let estimated = palmCalibration.map { $0/palm } ?? uncalibrated
        let z = measured ?? min(1.5, max(0.15, estimated))
        depthEstimate += (z-depthEstimate)*0.45
        // Depth of field follows the depth of the hand the user is painting with.
        let focusTarget = min(1.8, max(0.16, measured ?? depthEstimate))
        focusDistance += (focusTarget - focusDistance)*0.07
        let position = world(index, depth: measured ?? depthEstimate, frame: frame)
        cursor.isHidden = uiHidden; cursor.simdPosition = position
        let display = index.applying(frame.displayTransform)
        fingerDot.isHidden = uiHidden; fingerDot.center = CGPoint(x: display.x*ar.bounds.width, y: display.y*ar.bounds.height)
        let wasDrawing = down
        if down {
            // Release needs a sustained opening of the pinch so joint jitter cannot split the stroke.
            if let r = thumbRatio {
                if r > 0.90 { finish("pinch open wide"); releaseSince = nil }
                else if r > 0.52 {
                    if releaseSince == nil { releaseSince = time }
                    if time - (releaseSince ?? time) >= 0.16 { finish("pinch open"); releaseSince = nil }
                } else { releaseSince = nil }
            } else { releaseSince = nil }
        } else {
            releaseSince = nil
            if ratio < 0.30 {
                if pinchSince == nil { pinchSince = time }
                if time - (pinchSince ?? time) >= 0.065 { down = true }
            } else { pinchSince = nil }
        }
        if wasDrawing && !down { selectionCooldownUntil = time + 0.65 }
        fingerDot.backgroundColor = (down ? UIColor.systemMint : UIColor.white).withAlphaComponent(0.65)
        if down {
            selection.reset()
            ensureAnchor(at: position)
            guard root != nil else { label.text = "Placing your drawing in space…"; return }
            append(position, time: time)
            label.text = "Drawing · release to stop"
            return
        }
        label.text = idleHint
    }
    func ensureAnchor(at position: SIMD3<Float>) {
        guard anchor == nil else { return }
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4(position.x, position.y, position.z, 1)
        let next = ARAnchor(name: "Ripples artwork", transform: transform)
        anchor = next; ar.session.add(anchor: next)
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) || ARWorldTrackingConfiguration.isSupported {
            let probe = AREnvironmentProbeAnchor(name:"Brush reflections",transform:transform,extent:SIMD3<Float>(2,2,2))
            ar.session.add(anchor:probe)
        }
    }
    func world(_ point: CGPoint, depth z: Float, frame: CameraSnapshot) -> SIMD3<Float> {
        let k = frame.intrinsics, size = frame.imageResolution
        let x = (Float(point.x * size.width) - k.columns.2.x) / k.columns.0.x * z
        let y = (Float(point.y * size.height) - k.columns.2.y) / k.columns.1.y * z
        let p = frame.transform * SIMD4<Float>(x, -y, -z, 1)
        return SIMD3(p.x, p.y, p.z)
    }
    func cameraDepth(_ point: SIMD3<Float>, frame: CameraSnapshot) -> Float {
        let p = simd_inverse(frame.transform) * SIMD4(point.x, point.y, point.z, 1); return -p.z
    }
    func depth(_ point: CGPoint, frame: CameraSnapshot) -> Float? {
        guard !frame.depths.isEmpty else { return nil }
        let w = frame.depthWidth, h = frame.depthHeight, stride = frame.depthWidth
        let x = min(w-1, max(0, Int(point.x*CGFloat(w)))), y = min(h-1, max(0, Int(point.y*CGFloat(h))))
        let values = frame.depths
        var samples: [Float] = []
        for dy in -1...1 { for dx in -1...1 {
            let value = values[min(h-1,max(0,y+dy))*stride + min(w-1,max(0,x+dx))]
            if value.isFinite && value > 0.12 && value < 2 { samples.append(value) }
        }}
        guard samples.count >= 5 else { return nil }; samples.sort(); return samples[samples.count/2]
    }
    func surfacePoint(_ point: CGPoint, frame: CameraSnapshot) -> SIMD3<Float>? {
        if let z = depth(point, frame: frame) { return world(point, depth: z, frame: frame) }
        let origin4 = frame.transform.columns.3
        let origin = SIMD3<Float>(origin4.x, origin4.y, origin4.z)
        let direction = simd_normalize(world(point, depth: 1, frame: frame) - origin)
        let query = ARRaycastQuery(origin: origin, direction: direction, allowing: .estimatedPlane, alignment: .any)
        if let hit = ar.session.raycast(query).first {
            let t = hit.worldTransform.columns.3; return SIMD3(t.x,t.y,t.z)
        }
        // Textured non-planar objects can be mapped before ARKit recognizes any plane.
        let inverse = simd_inverse(frame.transform), k = frame.intrinsics, size = frame.imageResolution
        var candidates: [(distance:Float,depth:Float)] = []
        for feature in frame.featurePoints {
            let p = inverse*SIMD4(feature.x,feature.y,feature.z,1), z = -p.z
            guard z>0.12 && z<2 else { continue }
            let x = (p.x/z*k.columns.0.x+k.columns.2.x)/Float(size.width)
            let y = (-p.y/z*k.columns.1.y+k.columns.2.y)/Float(size.height)
            let delta = hypot(x-Float(point.x),y-Float(point.y))
            if delta<0.045 { candidates.append((delta,z)) }
        }
        if let z = SurfaceDepthEstimator.estimate(candidates) { return world(point,depth:z,frame:frame) }
        return nil
    }
    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        if anchor is AREnvironmentProbeAnchor { return SCNNode() }
        guard anchor.identifier == self.anchor?.identifier else { return nil }
        let node = SCNNode()
        DispatchQueue.main.async { self.root = node }
        return node
    }
    func studioEnvironment() -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width:512,height:256),format:format).image { context in
            let colors = [UIColor(white:0.16,alpha:1).cgColor, UIColor(white:0.5,alpha:1).cgColor, UIColor(white:0.12,alpha:1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:[0,0.45,1]) {
                context.cgContext.drawLinearGradient(gradient,start:CGPoint(x:0,y:0),end:CGPoint(x:0,y:256),options:[])
            }
            UIColor(white:1,alpha:1).setFill()
            UIBezierPath(roundedRect:CGRect(x:70,y:50,width:105,height:48),cornerRadius:22).fill()
            UIColor(white:0.8,alpha:1).setFill()
            UIBezierPath(roundedRect:CGRect(x:345,y:75,width:38,height:85),cornerRadius:18).fill()
        }
    }
    func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) { updateEnvironment(anchor) }
    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) { updateEnvironment(anchor) }
    func updateEnvironment(_ anchor: ARAnchor) {
        guard let probe = anchor as? AREnvironmentProbeAnchor, let texture = probe.environmentTexture else { return }
        let identity = ObjectIdentifier(texture as AnyObject)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.environmentSource != identity else { return }
            self.environmentSource = identity
            SCNTransaction.begin(); SCNTransaction.disableActions = true
            self.ar.scene.lightingEnvironment.contents = texture
            SCNTransaction.commit()
        }
    }
    func bindCamera(_ mat: SCNMaterial) {
        let t = cameraMapping
        mat.setValue(SCNVector3(Float(t.a),Float(t.c),Float(t.tx)),forKey:"cameraRowX")
        mat.setValue(SCNVector3(Float(t.b),Float(t.d),Float(t.ty)),forKey:"cameraRowY")
    }
    func append(_ worldPoint: SIMD3<Float>, time: Double) {
        guard let root else { return }
        let point = root.simdConvertPosition(worldPoint, from: nil)
        if let raw = lastRaw {
            let distance = simd_distance(raw,point), dt = max(0.01,time-lastRawTime)
            if distance > max(0.30,Float(dt)*3.0) { finish("jump"); return }
        }
        lastRaw = point; lastRawTime = time
        let age = max(0,(ar.session.currentFrame?.timestamp ?? time)-time)
        let smooth = strokeFilter.update(point,time:time,latency:age+0.042)
        if let last = stroke?.points.last, simd_distance(last,smooth)<0.0015 { return }
        if stroke == nil {
            // A pinch that resumes quickly near the last endpoint continues the same tube instead of
            // leaving a tapered, fringed break in the middle of the gesture.
            let gap = lastFinished?.points.last.map { simd_distance($0, smooth) } ?? .infinity
            let since = time - lastFinishedAt
            if let prev = lastFinished, since < 3.0, strokes.contains(where: { $0 === prev }), gap < 0.10, let end = prev.points.last {
                // Bridge the short gap with a smooth Hermite curve instead of a straight chord, so the
                // tube does not kink or fold through itself at the join.
                let travel = prev.points.count >= 2 ? end - prev.points[prev.points.count-2] : smooth - end
                let bridge = BrushMath.bridge(from: end, direction: travel, to: smooth)
                if !bridge.isEmpty { prev.points.append(contentsOf: bridge) }
                stroke = prev; lastFinished = nil; reopenCount += 1
                #if DEBUG
                NSLog("Stroke rejoined: gap %.3f m after %.2f s", gap, since)
                strokeDebugLog("rejoin gap=\(gap) since=\(since)")
                #endif
            } else {
                #if DEBUG
                strokeDebugLog("new stroke gap=\(gap) since=\(since) reopened=\(reopenCount)")
                #endif
                let next = makeStroke(kind: brushKind, root: root); root.addChildNode(next.node)
                strokes.append(next); stroke = next; lastFinished = nil
            }
        }
        guard let stroke else { return }
        stroke.points.append(smooth)
        if stroke.points.count>1200 { simplifyActive(stroke) }
        stroke.revision += 1
        rebuildPending()
    }
    func makeStroke(kind: BrushKind, root: SCNNode) -> PaintedStroke {
        let made = BrushAppearance.makeMaterial(kind: kind, camera: cameraTransmission, focus: focusDistance)
        let next = PaintedStroke(material: made.material, kind: kind)
        next.transmission = made.transmission
        bindCamera(next.material)
        return next
    }
    func simplifyActive(_ stroke: PaintedStroke) {
        // Bound active-path work without ending the gesture or deleting the current stroke.
        let original = stroke.points
        stroke.points = original.enumerated().filter { $0.offset%2==0 }.map { $0.element }
        if let last = stroke.points.last, let originalLast = original.last, simd_distance(last,originalLast)>0.00001 { stroke.points.append(originalLast) }
    }
    /// While the hand is briefly unseen mid-gesture, extend the stroke along decaying velocity.
    func coast(to time: Double) {
        guard let stroke, let predicted = strokeFilter.coast(to: time) else { return }
        if let last = stroke.points.last, simd_distance(last,predicted) < 0.0025 { return }
        stroke.points.append(predicted)
        if stroke.points.count>1200 { simplifyActive(stroke) }
        stroke.revision += 1
        rebuildPending()
    }
    /// Depth of field is implemented inside the brush shaders: every stroke gets the current
    /// focus depth and blurs its refraction, highlights and silhouette as it leaves the focus plane.
    func updateDepthOfField() {
        guard !depthOfFieldReady || abs(lastFocusApplied-focusDistance) > 0.006 else { return }
        depthOfFieldReady = true; lastFocusApplied = focusDistance
        SCNTransaction.begin(); SCNTransaction.disableActions = true
        for record in strokes { record.material.setValue(focusDistance, forKey: "dofFocus") }
        SCNTransaction.commit()
    }
    #if DEBUG
    /// Debug-only: `--demo` launch argument drops three water strokes at 0.22 / 0.42 / 0.85 m
    /// in front of the camera, to verify depth-of-field and zoom without hand interaction.
    @discardableResult
    func addDemoStrokes(_ frame: ARFrame) -> Bool {
        let cam = frame.camera.transform
        let right = SIMD3<Float>(cam.columns.0.x, cam.columns.0.y, cam.columns.0.z)
        let up = SIMD3<Float>(cam.columns.1.x, cam.columns.1.y, cam.columns.1.z)
        let forward = SIMD3<Float>(-cam.columns.2.x, -cam.columns.2.y, -cam.columns.2.z)
        let origin = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
        ensureAnchor(at: origin + forward*0.42)
        guard let root else { return false }
        for (distance, vertical) in [(Float(0.22), Float(0.085)), (Float(0.42), Float(0.0)), (Float(0.85), Float(-0.075))] {
            var world: [SIMD3<Float>] = []
            let span = 0.24*(distance/0.42), wave = 0.022*(distance/0.42)
            for i in 0...40 {
                let t = Float(i)/40
                world.append(origin + forward*distance + right*((t-0.5)*span) + up*(vertical*distance + sin(t*Float.pi*2.0)*wave))
            }
            let record = makeStroke(kind: .water, root: root)
            record.points = world.map { root.simdConvertPosition($0, from: nil) }
            record.revision += 1
            root.addChildNode(record.node); strokes.append(record)
        }
        rebuildPending()
        return true
    }
    #endif
    func rebuildPending() {
        guard !meshBusy, let record = strokes.first(where: { $0.points.count>=2 && $0.revision != $0.renderedRevision }) else { return }
        meshBusy = true
        let points = record.points, revision = record.revision
        meshQueue.async { [weak self] in
            let mesh = BrushMath.mesh(points,radius:0.015,sides:64,kind:record.kind)
            guard !mesh.positions.isEmpty, mesh.positions.count == mesh.normals.count, mesh.positions.count == mesh.uv.count,
                  !mesh.indices.isEmpty, mesh.indices.count % 3 == 0 else {
                // Never hand SceneKit an empty or malformed geometry; keep the previous revision visible.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.meshBusy = false
                    record.renderedRevision = revision
                    self.rebuildPending()
                }
                return
            }
            let vertices = mesh.positions.map { SCNVector3($0.x,$0.y,$0.z) }
            let normals = mesh.normals.map { SCNVector3($0.x,$0.y,$0.z) }
            let coordinates = mesh.uv.map { CGPoint(x:CGFloat($0.x),y:CGFloat($0.y)) }
            let data = mesh.indices.withUnsafeBytes { Data($0) }
            let element = SCNGeometryElement(data:data,primitiveType:.triangles,primitiveCount:mesh.indices.count/3,bytesPerIndex:4)
            let colors = mesh.pulseOffsets.withUnsafeBytes { Data($0) }
            let colorSource = SCNGeometrySource(data:colors,semantic:.color,vectorCount:mesh.positions.count,usesFloatComponents:true,componentsPerVector:4,bytesPerComponent:4,dataOffset:0,dataStride:16)
            let geometry = SCNGeometry(sources:[SCNGeometrySource(vertices:vertices),SCNGeometrySource(normals:normals),SCNGeometrySource(textureCoordinates:coordinates),colorSource],elements:[element])
            // Account for GPU-only radial displacement in culling bounds.
            let lo = mesh.positions.reduce(SIMD3<Float>(repeating:Float.greatestFiniteMagnitude)) { simd_min($0,$1) }-SIMD3<Float>(repeating:0.03)
            let hi = mesh.positions.reduce(SIMD3<Float>(repeating:-Float.greatestFiniteMagnitude)) { simd_max($0,$1) }+SIMD3<Float>(repeating:0.03)
            geometry.boundingBox = (SCNVector3(lo.x,lo.y,lo.z),SCNVector3(hi.x,hi.y,hi.z))
            DispatchQueue.main.async {
                guard let self else { return }
                self.meshBusy = false
                if self.strokes.contains(where: { $0 === record }) {
                    geometry.materials = [record.material]
                    record.node.geometry = geometry; record.bytes = mesh.byteCount*2+4096; record.renderedRevision = revision
                    self.enforceBudget()
                }
                self.rebuildPending()
            }
        }
    }
}
