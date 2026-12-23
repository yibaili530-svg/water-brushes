import Foundation
import simd

struct StrokeFilter {
    private var previous: SIMD3<Float>?
    private var filtered: SIMD3<Float>?
    private var velocity = SIMD3<Float>(repeating: 0)
    private var previousTime: Double?
    mutating func reset() { previous = nil; filtered = nil; previousTime = nil; velocity = .zero }
    mutating func update(_ point: SIMD3<Float>, time: Double, latency: Double = 0) -> SIMD3<Float> {
        guard let last = previous, let output = filtered, let stamp = previousTime else {
            previous = point; filtered = point; previousTime = time; return point
        }
        let dt = Float(min(0.15, max(0.001, time-stamp)))
        func alpha(_ hz: Float) -> Float { let rate = 2*Float.pi*hz*dt; return rate/(1+rate) }
        let observedVelocity = (point-last)/dt
        velocity += (observedVelocity-velocity)*alpha(5.0)
        let cutoff: Float = 1.8 + 24*min(2,max(0,simd_length(velocity)-0.045))
        let next = output+(point-output)*alpha(cutoff)
        previous = point; previousTime = time; filtered = next
        // Compensate measured inference age and filter lag only for coherent motion.
        let speed = simd_length(velocity), observedSpeed = simd_length(observedVelocity)
        let alignment = speed>0.001 && observedSpeed>0.001 ? max(0,simd_dot(velocity,observedVelocity)/(speed*observedSpeed)) : 0
        let motion: Float = simd_distance(point,output)<0.0025 ? 0 : min(1,max(0,(observedSpeed-0.04)/0.12))*alignment*alignment
        let horizon = Float(min(0.070,max(0,latency))) + 1/(2*Float.pi*cutoff)
        var lead = velocity*min(0.11,horizon)*motion
        let distance = simd_length(lead)
        if distance>0.038 { lead *= 0.038/distance }
        return next+lead
    }
    /// Continue along the filtered velocity with exponential decay while the hand is briefly
    /// undetected, so a moving gesture keeps one continuous stroke instead of splitting.
    mutating func coast(to time: Double) -> SIMD3<Float>? {
        guard let current = filtered, let stamp = previousTime else { return nil }
        let dt = Float(min(0.10, max(0.001, time-stamp)))
        previousTime = time
        guard simd_length(velocity) > 0.05 else { return current }
        let decay: Float = 9.0
        let next = current + velocity*(1-exp(-decay*dt))/decay
        filtered = next; previous = next
        velocity *= exp(-decay*dt)
        return next
    }
}

enum BrushKind: Int { case water, neon }

struct RibbonMesh {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uv: [SIMD2<Float>] = []
    var indices: [UInt32] = []
    var pulseOffsets: [SIMD4<Float>] = []
    var tangents: [SIMD4<Float>] = []
    var bodyVertexCount = 0
    var byteCount: Int { positions.count*64 + indices.count*4 }
}

/// Rounded, arc-length sampled sweep with transported frames and sealed, round "顿笔" ends.
enum BrushMath {
    static func mesh(_ input: [SIMD3<Float>], radius: Float = 0.012, sides: Int = 32, kind: BrushKind = .water, bristles: Bool = false) -> RibbonMesh {
        guard input.count >= 2 else { return RibbonMesh() }
        var path = [input[0]]
        for p in input.dropFirst() where simd_distance(p,path.last!) > 0.0002 { path.append(p) }
        guard path.count >= 2 else { return RibbonMesh() }
        for _ in 0..<3 {
            var rounded = [path[0]]
            for i in 0..<(path.count-1) {
                rounded.append(path[i]*0.75+path[i+1]*0.25)
                rounded.append(path[i]*0.25+path[i+1]*0.75)
            }
            rounded.append(path.last!); path = rounded
        }
        var lengths: [Float] = [0]
        for i in 1..<path.count { lengths.append(lengths.last!+simd_distance(path[i],path[i-1])) }
        let length = lengths.last!
        guard length > 0.0005 else { return RibbonMesh() }
        let rings = min(2048,max(12,Int(ceil(length/0.0022))))
        var centers: [SIMD3<Float>] = [], source = 0
        for i in 0...rings {
            let d = length*Float(i)/Float(rings)
            while source < path.count-2 && lengths[source+1] < d { source += 1 }
            let t = (d-lengths[source])/max(0.000001,lengths[source+1]-lengths[source])
            centers.append(path[source]+(path[source+1]-path[source])*t)
        }
        let taperLength = min(0.055,length*0.35)
        let capLength = min(radius*1.15,length*0.30)
        let flatten: Float = 0.88
        func radial(_ d: Float) -> Float {
            let edge = min(d,length-d)
            // Round "顿笔" ends: a hemispherical cap, slightly swollen just behind it like a pressed
            // brush-down, instead of a long drawn-out taper with bristle strands.
            let x = (edge-capLength)/(capLength*1.6)
            let swell: Float = 1 + 0.16*exp(-x*x)
            if edge >= capLength { return radius*swell }
            let u = max(0,min(1,edge/capLength))
            let round = sqrt(max(0,1-(1-u)*(1-u)))
            return radius*round*swell
        }
        var mesh = RibbonMesh(), normal = SIMD3<Float>(1,0,0), previousTangent = SIMD3<Float>(0,1,0)
        for i in 0...rings {
            let delta = centers[min(rings,i+1)]-centers[max(0,i-1)]
            let tangent = simd_length_squared(delta)>0.000000001 ? simd_normalize(delta) : previousTangent
            previousTangent = tangent
            var projected = normal-tangent*simd_dot(normal,tangent)
            if simd_length_squared(projected)<0.01 {
                let axis = abs(tangent.y)<0.8 ? SIMD3<Float>(0,1,0) : SIMD3<Float>(1,0,0)
                projected = simd_cross(tangent,axis)
            }
            normal = simd_normalize(projected)
            let binormal = simd_normalize(simd_cross(tangent,normal))
            let d = length*Float(i)/Float(rings), r = radial(d)
            let eps: Float = 0.0004
            let slope = (radial(min(length,d+eps))-radial(max(0,d-eps)))/max(eps,min(length,d+eps)-max(0,d-eps))
            for j in 0...sides {
                let angle = Float(j)/Float(sides)*2*Float.pi
                let groove: Float = 1 + 0.018*sin(angle*7+d*24)
                let offset = (normal*cos(angle)+binormal*sin(angle)*flatten)*r*groove
                mesh.positions.append(centers[i]+offset)
                let outward = normal*cos(angle)+binormal*sin(angle)/flatten
                mesh.normals.append(simd_normalize(outward-tangent*slope))
                mesh.uv.append(SIMD2(d/0.055,0.5-0.5*cos(angle)))
                mesh.pulseOffsets.append(SIMD4(offset.x,offset.y,offset.z,1))
                mesh.tangents.append(SIMD4(tangent.x,tangent.y,tangent.z,1))
                if i<rings && j<sides {
                    let a = UInt32(i*(sides+1)+j), b = a+UInt32(sides+1)
                    mesh.indices += [a,a+1,b,a+1,b+1,b]
                }
            }
        }
        mesh.bodyVertexCount = mesh.positions.count
        if bristles {
            // Distinct tapered strands merge into the body at varying lengths, creating true ragged silhouettes.
            for end in 0...1 {
                let baseIndex = end == 0 ? 0 : rings
                let base = centers[baseIndex]
                let travel = simd_normalize(centers[end == 0 ? min(rings,4) : max(0,rings-4)]-base)
                let crossAxis = abs(travel.y)<0.85 ? SIMD3<Float>(0,1,0) : SIMD3<Float>(1,0,0)
                let across = simd_normalize(simd_cross(travel,crossAxis))
                let up = simd_normalize(simd_cross(travel,across))
                for strand in 0..<22 {
                    let seed = Float(strand)*2.399963 + Float(end)*0.67
                    let reach = taperLength*(0.55+0.40*abs(sin(seed*3.1)))
                    let startD = taperLength*0.20*abs(sin(seed*1.7))
                    let spread = sin(seed)*radius*0.92
                    let lift = cos(seed)*radius*flatten*0.55
                    let sidesHair = 5, steps = 16, start = UInt32(mesh.positions.count)
                    for step in 0...steps {
                        let t = Float(step)/Float(steps), distance = startD+(reach-startD)*t
                        let f = min(Float(rings),distance/length*Float(rings))
                        let ix = min(rings-1,max(0,Int(f))), mix = f-Float(ix)
                        let a = end == 0 ? centers[ix] : centers[rings-ix]
                        let b = end == 0 ? centers[ix+1] : centers[rings-ix-1]
                        let line = a+(b-a)*mix
                        let width = (0.22+0.78*t)*sin(Float.pi*min(1,t*0.65+0.2))
                        let strandCenter = line + across*spread*width + up*lift*width
                        let hr = (0.00012+0.00032*abs(cos(seed)))*sin(Float.pi*t)
                        for j in 0...sidesHair {
                            let angle = Float(j)/Float(sidesHair)*2*Float.pi
                            let outward = across*cos(angle)+up*sin(angle)
                            let offset = strandCenter-line+outward*hr
                            mesh.positions.append(line+offset); mesh.normals.append(outward)
                            mesh.uv.append(SIMD2((end == 0 ? distance : length-distance)/0.055,Float(strand)/22))
                            mesh.pulseOffsets.append(SIMD4(offset.x,offset.y,offset.z,0.45))
                            mesh.tangents.append(SIMD4(travel.x,travel.y,travel.z,1))
                            if step<steps && j<sidesHair {
                                let u = start+UInt32(step*(sidesHair+1)+j), v = u+UInt32(sidesHair+1)
                                mesh.indices += [u,u+1,v,u+1,v+1,v]
                            }
                        }
                    }
                }
            }
        }
        return mesh
    }
}

extension BrushMath {
    /// Cubic Hermite bridge used when a stroke resumes after a short gap: it leaves the previous
    /// endpoint along the old travel direction and eases into the new point, so the tube stays one
    /// smooth liquid body instead of folding through itself at a sharp chord.
    static func bridge(from a: SIMD3<Float>, direction: SIMD3<Float>, to b: SIMD3<Float>, spacing: Float = 0.004) -> [SIMD3<Float>] {
        let chord = b - a
        let gap = simd_length(chord)
        guard gap > spacing*0.5, simd_length_squared(direction) > 0.0000001 else { return [] }
        let steps = max(2, Int(ceil(gap/spacing)))
        let m0 = simd_normalize(direction) * gap
        let m1 = simd_normalize(chord) * gap
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(steps-1)
        for i in 1..<steps {
            let t = Float(i)/Float(steps), t2 = t*t, t3 = t2*t
            let h00 = 2*t3 - 3*t2 + 1, h10 = t3 - 2*t2 + t, h01 = -2*t3 + 3*t2, h11 = t3 - t2
            out.append(a*h00 + m0*h10 + b*h01 + m1*h11)
        }
        return out
    }
}

/// Local consensus rejects isolated background features and does not invent a surface from a single point.
enum SurfaceDepthEstimator {
    static func estimate(_ candidates: [(distance:Float,depth:Float)]) -> Float? {
        let nearest = Array(candidates.filter { $0.distance<0.045 && $0.depth>0.12 && $0.depth<2 }.sorted { $0.distance<$1.distance }.prefix(16))
        for candidate in nearest {
            let cluster = nearest.filter { abs($0.depth-candidate.depth)<0.045 }
            if cluster.count>=3 {
                let depths = cluster.map { $0.depth }.sorted()
                return depths[depths.count/2]
            }
        }
        return nil
    }
}
