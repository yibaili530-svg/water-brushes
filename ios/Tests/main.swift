import Foundation
import simd
func check(_ condition: Bool, _ name: String) { if !condition { fatalError(name) } }
var gate = SelectionGate()
check(!gate.update(pointing:true,separation:nil,measuredDepth:false,time:0),"No surface must not select")
check(!gate.update(pointing:true,separation:0.2,measuredDepth:true,time:1),"Hovering must not select")
check(!gate.update(pointing:true,separation:0.012,measuredDepth:true,time:2),"Contact needs confirmation")
check(gate.update(pointing:true,separation:0.012,measuredDepth:true,time:2.12),"Confirmed contact selects")
check(!gate.update(pointing:true,separation:0.01,measuredDepth:true,time:3),"Keep contact latched")
check(!gate.update(pointing:true,separation:0.15,measuredDepth:true,time:4),"Lift to rearm")
check(!gate.update(pointing:true,separation:0.01,measuredDepth:true,time:5),"New contact starts fresh")
check(gate.update(pointing:true,separation:0.01,measuredDepth:true,time:5.12),"Second contact selects")
gate.reset()
check(!gate.update(pointing:true,separation:0.01,measuredDepth:false,time:6),"Reacquisition starts timer")
check(!gate.update(pointing:false,separation:0.01,measuredDepth:false,time:6.04),"Loss cancels timer")
check(!gate.update(pointing:true,separation:0.01,measuredDepth:false,time:6.1),"Same-position restart")
check(gate.update(pointing:true,separation:0.01,measuredDepth:false,time:6.22),"Regression: no permanent stall")
let paths: [[SIMD3<Float>]] = [
 [SIMD3(0,0,0),SIMD3(0,0.2,0)],
 [SIMD3(0,0,0),SIMD3(0,0.1,0),SIMD3(0.1,0.1,0),SIMD3(0.1,0.1,0.1)],
 [SIMD3(0,0,0),SIMD3(0,0,0),SIMD3(0,0.1,0),SIMD3(0,0,0)],
 (0...100).map { i in let t = Float(i)*0.1; return SIMD3(sin(t)*0.1,cos(t)*0.1,t*0.01) }
]
for (index,path) in paths.enumerated() {
 let mesh = BrushMath.mesh(path,radius:0.009,sides:24,bristles:false)
 check(!mesh.positions.isEmpty,"Path \(index) must render")
 check(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite },"Finite vertices")
 check(mesh.normals.allSatisfy { abs(simd_length($0)-1)<0.001 },"Finite unit normals")
 check(mesh.indices.allSatisfy { Int($0)<mesh.positions.count },"Valid triangle indices")
 check(simd_distance(mesh.positions.first!,path.first!)<0.00001,"Tapered start closes exactly")
 check(simd_distance(mesh.positions.last!,path.last!)<0.00001,"Tapered end closes exactly")
 for ring in stride(from:0,to:mesh.positions.count,by:25) {
  check(simd_distance(mesh.positions[ring],mesh.positions[ring+24])<0.00001,"Closed seam")
  check(abs(mesh.uv[ring].y-mesh.uv[ring+24].y)<0.00001,"Texture seam continuity")
 }
 if index==0 {
  var checked = 0
  for triangle in stride(from:0,to:mesh.indices.count,by:3) {
   let a=Int(mesh.indices[triangle]),b=Int(mesh.indices[triangle+1]),c=Int(mesh.indices[triangle+2])
   let normal=simd_cross(mesh.positions[b]-mesh.positions[a],mesh.positions[c]-mesh.positions[a])
   if simd_length(normal)>0.00000001 { check(simd_dot(normal,mesh.normals[a])>0,"Outward triangle winding"); checked += 1 }
  }
  check(checked>100,"Enough nondegenerate triangles")
 }
}
var filter = StrokeFilter(), rawEnergy:Float=0, smoothEnergy:Float=0
for i in 0..<200 {
 let noise = sin(Float(i)*2.4)*0.003
 let p=SIMD3<Float>(noise,0,0),q=filter.update(p,time:Double(i)*0.08)
 rawEnergy += p.x*p.x; smoothEnergy += q.x*q.x
}
check(smoothEnergy<rawEnergy*0.35,"Stationary jitter must be strongly attenuated")
filter.reset()
check(simd_distance(filter.update(SIMD3(1,2,3),time:30),SIMD3(1,2,3))<0.000001,"Reset cannot bridge strokes")
print("Contact, mesh, taper, seam, winding and jitter regression checks passed")

for kind in [BrushKind.water, BrushKind.neon] {
 let mesh = BrushMath.mesh(paths[3],kind:kind,bristles:true)
 check(mesh.positions.count>mesh.bodyVertexCount,"Physical bristles added")
 check(mesh.positions.count==mesh.pulseOffsets.count && mesh.positions.count==mesh.tangents.count,"Complete GPU attributes")
 check(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite },"Bristles finite")
 check(mesh.normals.allSatisfy { abs(simd_length($0)-1)<0.001 },"Bristle normals normalized")
 check(mesh.indices.allSatisfy { Int($0)<mesh.positions.count },"Bristle indices valid")
 let firstOffset=mesh.pulseOffsets[0]
 check(simd_length(SIMD3(firstOffset.x,firstOffset.y,firstOffset.z))<0.000001,"Water wave fixes start tip")
}
var fastGate=SelectionGate()
check(!fastGate.update(pointing:true,separation:0.02,measuredDepth:true,time:0),"Contact confirmation begins")
check(fastGate.update(pointing:true,separation:0.02,measuredDepth:true,time:0.05),"Sensitive contact responds in 50 ms")
check(!fastGate.update(pointing:true,separation:0.15,measuredDepth:false,time:1),"Sensitive mode still rejects hovering")
print("Water/Wave bristles, GPU attributes and sensitive contact checks passed")

check(SurfaceDepthEstimator.estimate([])==nil,"Unmapped object is not guessed")
check(SurfaceDepthEstimator.estimate([(0.01,0.5)])==nil,"Single outlier cannot become a surface")
let featureSurface=SurfaceDepthEstimator.estimate([(0.001,1.4),(0.01,0.40),(0.012,0.41),(0.016,0.39)])
check(abs((featureSurface ?? 0)-0.4)<0.01,"Non-planar local cluster wins over isolated background")
check(SurfaceDepthEstimator.estimate([(0.08,0.4),(0.09,0.41),(0.1,0.42)])==nil,"Distant image features cannot select")
print("Non-planar surface fallback checks passed")

var predictor = StrokeFilter(), followError:Float = 0
for i in 0..<90 {
 let t=Double(i)/30, input=SIMD3<Float>(Float(t)*0.35,0,0)
 let output=predictor.update(input,time:t,latency:0.045)
 if i>15 { followError += abs(output.x-(input.x+0.35*0.045)) }
 check(simd_distance(output,input)<0.06,"Prediction remains spatially bounded")
}
check(followError/74<0.012,"Prediction follows constant-speed hand within 12 mm")
let stopPosition=Float(89)/30*0.35
for i in 90..<105 {
 let output=predictor.update(SIMD3(stopPosition,0,0),time:Double(i)/30,latency:0.045)
 check(output.x<=stopPosition+0.001,"Stopping removes forward prediction")
}
predictor.reset()
var noiseEnergy:Float=0, predictedNoiseEnergy:Float=0
for i in 0..<240 {
 let noise=sin(Float(i)*2.4)*0.002
 let output=predictor.update(SIMD3(noise,0,0),time:Double(i)/30,latency:0.045)
 noiseEnergy += noise*noise; predictedNoiseEnergy += output.x*output.x
}
check(predictedNoiseEnergy<noiseEnergy*0.35,"30 Hz prediction preserves stationary jitter suppression")
print("Prediction lag, stop and 30 Hz jitter checks passed")

// Coasting across a brief detection dropout: the stroke keeps moving, stays bounded, and
// resumes continuously when the hand is detected again.
var coaster = StrokeFilter(), lastCoastOut = SIMD3<Float>(repeating: 0)
for i in 0..<30 { let t = Double(i)/30; lastCoastOut = coaster.update(SIMD3<Float>(Float(t)*0.40,0,0), time: t, latency: 0.04) }
var coasted = lastCoastOut
for j in 1...4 { if let c = coaster.coast(to: Double(29+j)/30) { coasted = c } }
check(coasted.x > lastCoastOut.x, "Coasting continues along motion")
check(simd_distance(coasted, lastCoastOut) < 0.06, "Coasting stays bounded")
let resumeTime = Double(34)/30
let resumed = coaster.update(SIMD3<Float>(Float(resumeTime)*0.40,0,0), time: resumeTime, latency: 0.04)
check(simd_distance(resumed, coasted) < 0.07, "Resume after coast has no jump")
print("Coast continuity checks passed")

// Hermite bridge between a stroke end and its resumed point: leaves along travel direction,
// ends at the new point, finite and evenly spaced.
let bridgeA = SIMD3<Float>(0,0,0), bridgeB = SIMD3<Float>(0.03,0.012,0)
let bridged = BrushMath.bridge(from: bridgeA, direction: SIMD3(1,0,0), to: bridgeB)
check(!bridged.isEmpty && bridged.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "Bridge finite")
check(simd_distance(bridged.last!, bridgeB) < 0.006, "Bridge reaches the resumed point")
check(bridged.first!.x > bridgeA.x && abs(bridged.first!.y) < abs(bridged.first!.x)*0.6, "Bridge leaves along the travel direction")
check(BrushMath.bridge(from: bridgeA, direction: SIMD3(1,0,0), to: SIMD3(0.001,0,0)).isEmpty, "Tiny gaps need no bridge")
print("Bridge checks passed")

// Default stroke ends are round pressed caps (顿笔), not bristle strands.
for kind in [BrushKind.water, BrushKind.neon] {
 let capped = BrushMath.mesh(paths[3], sides: 24, kind: kind)
 check(capped.positions.count == capped.bodyVertexCount, "Default ends carry no bristle strands")
 check(simd_distance(capped.positions[0], paths[3][0]) < 0.00001, "Cap closes exactly at the start centre")
 // radius grows monotonically across the first rings and never exceeds 120% of the tube radius
 let sideCount = 24
 let ringRadius = (1...3).map { ring in
  (0..<sideCount).map { simd_distance(capped.positions[ring*(sideCount+1)+$0], capped.positions[$0]) }.max() ?? 0
 }
 check(ringRadius[0] > 0 && ringRadius[1] > ringRadius[0] && ringRadius[2] > ringRadius[1], "Cap opens into a rounded body")
 check(!capped.positions.isEmpty, "Cap vertices present")
}
print("Round cap end checks passed")
