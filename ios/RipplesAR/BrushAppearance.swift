import UIKit
import SceneKit

/// GPU displacement keeps completed water strokes moving without remeshing the scene.
enum BrushAppearance {
    static let initialTransmission: UIImage = {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size:CGSize(width:2,height:2),format:format).image { context in
            UIColor(white:0.75,alpha:1).setFill(); context.fill(CGRect(x:0,y:0,width:2,height:2))
        }
    }()
    /// Returns the material and, for Water, the SCNMaterialProperty bound to the fragment shader's
    /// cameraImage argument. Callers keep that property reference: it is not reliably readable back
    /// through KVC (`value(forKey:)`) once a shader modifier argument has been set.
    static func makeMaterial(kind: BrushKind, camera: UIImage? = nil, focus: Float = 0.45) -> (material: SCNMaterial, transmission: SCNMaterialProperty?) {
        let mat = SCNMaterial(); mat.lightingModel = .physicallyBased
        mat.diffuse.contents = UIColor.white
        mat.roughness.contents = kind == .neon ? 0.04 : 0.075
        mat.metalness.contents = 0.0
        mat.clearCoat.contents = 1.0; mat.clearCoatRoughness.contents = 0.025
        mat.fresnelExponent = 3.2
        mat.shaderModifiers = [.geometry:neonMotion,.surface:neonSurface,.fragment:kind == .water ? waterNeonTransmission : neonTransmission]
        mat.setValue(focus,forKey:"dofFocus")
        let transmission = SCNMaterialProperty(contents:camera ?? initialTransmission)
        transmission.minificationFilter = .linear; transmission.magnificationFilter = .linear; transmission.mipFilter = .none
        mat.setValue(transmission,forKey:"cameraImage")
        mat.setValue(SCNVector3(1,0,0),forKey:"cameraRowX")
        mat.setValue(SCNVector3(0,1,0),forKey:"cameraRowY")
        mat.writesToDepthBuffer = false
        return (mat,transmission)
    }
    static let neonMotion = """
    #pragma body
    float d = _geometry.texcoords[0].x * 0.055;
    float t = scn_frame.time;
    float phase = d * 31.0 - t * 3.3;
    float wave = 0.20 * sin(phase) + 0.06 * sin(d * 57.0 + t * 2.0);
    float3 offset = _geometry.color.xyz;
    float weight = _geometry.color.w;
    _geometry.position.xyz += offset * wave * weight;
    _geometry.color = float4(1.0);
    """
    static let neonSurface = """
    #pragma body
    float2 q = _surface.diffuseTexcoord;
    float3 px = dfdx(_surface.position), py = dfdy(_surface.position);
    float2 ux = dfdx(q), uy = dfdy(q);
    float determinant = ux.x*uy.y-ux.y*uy.x;
    float3 direction = (px*uy.y-py*ux.y)*(determinant<0.0 ? -1.0 : 1.0);
    float3 axisU = length(direction)>0.000001 ? normalize(direction) : normalize(px+float3(0.000001,0,0));
    float3 axisV = normalize(cross(_surface.normal,axisU));
    float t = scn_frame.time;
    float n1 = sin(q.x*9.0 + sin(q.y*15.0 - t*1.1)*1.6 - t*2.1);
    float n2 = sin(q.y*26.0 - q.x*6.0 + t*1.7 + sin(q.x*4.5)*0.9);
    float n3 = sin(q.x*13.0 + q.y*7.0 + t*3.1);
    float n4 = sin(q.y*31.0 + q.x*9.0 - t*2.4);
    float n5 = sin(q.x*45.0 + q.y*53.0 + t*3.9);
    float3 perturb = axisU*(0.42*n1 + 0.15*n3 + 0.035*n5) + axisV*(0.32*n2 + 0.085*n4 + 0.025*n5);
    _surface.normal = normalize(_surface.normal + perturb);
    _surface.diffuse = float4(0.012,0.020,0.050,1.0);
    _surface.roughness = 0.03 + 0.03*(0.5+0.5*n3);
    _surface.clearCoat = 1.0;
    _surface.clearCoatNormal = _surface.normal;
    _surface.clearCoatRoughness = 0.02;
    _surface.metalness = 0.0;
    """
    static let neonTransmission = """
    #pragma arguments
    texture2d<float> cameraImage;
    float3 cameraRowX;
    float3 cameraRowY;
    float dofFocus;
    #pragma transparent
    #pragma body
    constexpr sampler liquidSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 wq = _surface.diffuseTexcoord;
    float wt = scn_frame.time;
    float3 wn = normalize(_surface.normal);
    float3 wv = normalize(_surface.view);
    float wRaw = dot(wn,wv);
    if (wRaw < 0.0) { wn = -wn; wRaw = -wRaw; }
    float wFacing = clamp(wRaw,0.0,1.0);
    float wFresnel = 0.03 + 0.97*pow(1.0-wFacing,5.0);
    float4 wClip = scn_frame.projectionTransform*float4(_surface.position,1.0);
    float2 wScreen = float2(wClip.x/wClip.w*0.5+0.5,0.5-wClip.y/wClip.w*0.5);
    float wDepth = length(_surface.position);
    float wCoc = smoothstep(0.10,0.55,abs(wDepth-dofFocus)/max(dofFocus,wDepth));
    float wSharp = 1.0 - wCoc;
    // Clear-water refraction with a spectral split along the ripple axis.
    float3 wRay = refract(-wv,wn,1.0/1.333);
    float2 wDev = wRay.xy/max(0.25,-wRay.z) + wv.xy/max(0.25,wv.z);
    wDev = clamp(wDev,float2(-3.0),float2(3.0));
    float2 wAxis = wDev/max(0.001,length(wDev));
    float2 wBendG = wDev*0.160;
    float2 wBendR = wDev*0.160 + wAxis*0.030;
    float2 wBendB = wDev*0.160 - wAxis*0.030;
    float2 wUvG = float2(dot(cameraRowX,float3(wScreen+wBendG,1.0)),dot(cameraRowY,float3(wScreen+wBendG,1.0)));
    float2 wUvR = float2(dot(cameraRowX,float3(wScreen+wBendR,1.0)),dot(cameraRowY,float3(wScreen+wBendR,1.0)));
    float2 wUvB = float2(dot(cameraRowX,float3(wScreen+wBendB,1.0)),dot(cameraRowY,float3(wScreen+wBendB,1.0)));
    // Refractive blur through the front wall, stronger where the optical path is thicker.
    float wBlur = mix(0.015,0.0035,pow(wFacing,2.0))*(0.55+0.45*wSharp);
    float wSeed = fract(sin(dot(wScreen,float2(12.9898,78.233)))*43758.5453);
    float3 wTrans = float3(0.0);
    if (wCoc > 0.02) {
        float wRadius = wCoc*0.05 + wBlur;
        for (int i = 0; i < 10; i++) {
            float fi = float(i);
            float fr = sqrt((fi+0.5)/10.0)*wRadius;
            float fa = fi*2.399963 + wSeed*6.2831853;
            float2 wOff = float2(cos(fa),sin(fa))*fr;
            wTrans.r += cameraImage.sample(liquidSampler,wUvR+wOff).r;
            wTrans.g += cameraImage.sample(liquidSampler,wUvG+wOff).g;
            wTrans.b += cameraImage.sample(liquidSampler,wUvB+wOff).b;
        }
        wTrans /= 10.0;
    } else {
        for (int i = 0; i < 6; i++) {
            float fi = float(i);
            float fr = sqrt((fi+0.5)/6.0)*wBlur;
            float fa = fi*2.399963 + wSeed*6.2831853;
            float2 wOff = float2(cos(fa),sin(fa))*fr;
            wTrans.r += cameraImage.sample(liquidSampler,wUvR+wOff).r;
            wTrans.g += cameraImage.sample(liquidSampler,wUvG+wOff).g;
            wTrans.b += cameraImage.sample(liquidSampler,wUvB+wOff).b;
        }
        wTrans /= 6.0;
    }
    float wThick = mix(0.36,1.10,1.0-wFacing);
    wTrans *= exp(-float3(0.75,0.46,0.26)*wThick);
    float wTLuma = dot(wTrans,float3(0.299,0.587,0.114));
    wTrans = max(float3(0.0),mix(float3(wTLuma),wTrans,1.22));
    // Ripple waves drive bright water lines and deeper dark troughs.
    float wW1 = sin(wq.x*9.0 + sin(wq.y*15.0 - wt*1.1)*1.6 - wt*2.1);
    float wW2 = sin(wq.y*26.0 - wq.x*6.0 + wt*1.7 + sin(wq.x*4.5)*0.9);
    float wCrest = pow(max(0.0,0.5+0.5*wW1),3.0);
    float wBand = pow(max(0.0,0.5+0.5*sin(wq.y*9.0 + wq.x*2.2 - wt*1.8 + wW1*1.0)),5.0);
    float wLine = pow(max(0.0,0.5+0.5*sin(wq.x*6.5 - wq.y*3.5 + wt*1.5)),3.0);
    float wRidge = min(1.6, 0.55*wCrest + 0.85*wBand + 0.45*wLine);
    float wTrough = smoothstep(-0.05,-0.95,wW1);
    float wTrough2 = smoothstep(0.10,0.90,0.5-0.5*wW2);
    float wDark = clamp(wTrough*0.75 + wTrough2*0.45, 0.0, 1.0);
    float wThrough = mix(0.46,0.88,pow(wFacing,1.1));
    float3 wBody = mix(float3(0.004,0.020,0.060), float3(0.10,0.24,0.34), 0.5+0.5*wW1);
    float3 wColor = wTrans*wThrough*(1.0-0.5*wFresnel) + wBody*(1.0-wThrough)*(1.0-0.6*wFresnel);
    // Wave structure: bright water lines on crests, deeper shadow in the troughs.
    wColor *= mix(1.0, 0.32, wDark*(0.55+0.45*wSharp));
    wColor += float3(0.72,0.88,1.0)*wRidge*(0.34+0.30*wSharp)*(1.0-0.5*wFresnel);
    // Darker silhouette than Water.
    float wEdge = 1.0 - wFacing;
    wColor *= mix(1.0, 0.22, smoothstep(0.62,1.0,wEdge));
    // Strong reflections.
    float3 wRefl = reflect(-wv,wn);
    float wH1 = pow(max(0.0,dot(wRefl,normalize(float3(-0.38,0.62,0.68)))),150.0);
    float wH2 = pow(max(0.0,dot(wRefl,normalize(float3(0.55,0.30,0.78)))),80.0);
    float wH3 = pow(max(0.0,dot(wRefl,normalize(float3(0.15,-0.72,0.68)))),60.0);
    float3 wStreak = (float3(1.0,0.99,0.97)*wH1*5.6 + float3(0.72,0.86,1.0)*wH2*2.6 + float3(0.35,0.55,0.80)*wH3*1.8)*(0.22+0.78*wSharp);
    float3 wEnv = max(float3(0.0),_output.color.rgb);
    wColor += wEnv*(1.45+2.0*wFresnel)*(0.6+0.4*wSharp) + wStreak*(0.72+1.0*wFresnel);
    wColor += float3(0.78,0.92,1.0)*pow(wEdge,7.0)*(0.30+0.40*(0.5+0.5*sin(wq.x*22.0+wt*2.2+wq.y*4.0)))*wSharp;
    // Grade: vivid, contrasty, ready for both light and dark rooms.
    float wLuma = dot(wColor,float3(0.2126,0.7152,0.0722));
    wColor = max(float3(0.0),mix(float3(wLuma),wColor,1.25));
    wColor = max(float3(0.0),(wColor-0.10)*1.22+0.10);
    float wAlpha = mix(0.50,1.0,max(wFresnel,smoothstep(0.10,0.90,wEdge)));
    wAlpha *= mix(1.0,smoothstep(0.0,0.60,wFacing),wCoc);
    _output.color = float4(wColor,wAlpha);
    """
    static let waterNeonTransmission = """
    #pragma arguments
    texture2d<float> cameraImage;
    float3 cameraRowX;
    float3 cameraRowY;
    float dofFocus;
    #pragma transparent
    #pragma body
    constexpr sampler liquidSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 wq = _surface.diffuseTexcoord;
    float wt = scn_frame.time;
    float3 wn = normalize(_surface.normal);
    float3 wv = normalize(_surface.view);
    float wRaw = dot(wn,wv);
    if (wRaw < 0.0) { wn = -wn; wRaw = -wRaw; }
    float wFacing = clamp(wRaw,0.0,1.0);
    float wFresnel = 0.03 + 0.97*pow(1.0-wFacing,5.0);
    float4 wClip = scn_frame.projectionTransform*float4(_surface.position,1.0);
    float2 wScreen = float2(wClip.x/wClip.w*0.5+0.5,0.5-wClip.y/wClip.w*0.5);
    float wDepth = length(_surface.position);
    float wCoc = smoothstep(0.10,0.55,abs(wDepth-dofFocus)/max(dofFocus,wDepth));
    float wSharp = 1.0 - wCoc;
    // Clear-water refraction with a spectral split along the ripple axis.
    float3 wRay = refract(-wv,wn,1.0/1.333);
    float2 wDev = wRay.xy/max(0.25,-wRay.z) + wv.xy/max(0.25,wv.z);
    wDev = clamp(wDev,float2(-3.0),float2(3.0));
    float2 wAxis = wDev/max(0.001,length(wDev));
    float2 wBendG = wDev*0.160;
    float2 wBendR = wDev*0.160 + wAxis*0.030;
    float2 wBendB = wDev*0.160 - wAxis*0.030;
    float2 wUvG = float2(dot(cameraRowX,float3(wScreen+wBendG,1.0)),dot(cameraRowY,float3(wScreen+wBendG,1.0)));
    float2 wUvR = float2(dot(cameraRowX,float3(wScreen+wBendR,1.0)),dot(cameraRowY,float3(wScreen+wBendR,1.0)));
    float2 wUvB = float2(dot(cameraRowX,float3(wScreen+wBendB,1.0)),dot(cameraRowY,float3(wScreen+wBendB,1.0)));
    // Refractive blur through the front wall, stronger where the optical path is thicker.
    float wBlur = mix(0.015,0.0035,pow(wFacing,2.0))*(0.55+0.45*wSharp);
    float wSeed = fract(sin(dot(wScreen,float2(12.9898,78.233)))*43758.5453);
    float3 wTrans = float3(0.0);
    if (wCoc > 0.02) {
        float wRadius = wCoc*0.05 + wBlur;
        for (int i = 0; i < 10; i++) {
            float fi = float(i);
            float fr = sqrt((fi+0.5)/10.0)*wRadius;
            float fa = fi*2.399963 + wSeed*6.2831853;
            float2 wOff = float2(cos(fa),sin(fa))*fr;
            wTrans.r += cameraImage.sample(liquidSampler,wUvR+wOff).r;
            wTrans.g += cameraImage.sample(liquidSampler,wUvG+wOff).g;
            wTrans.b += cameraImage.sample(liquidSampler,wUvB+wOff).b;
        }
        wTrans /= 10.0;
    } else {
        for (int i = 0; i < 6; i++) {
            float fi = float(i);
            float fr = sqrt((fi+0.5)/6.0)*wBlur;
            float fa = fi*2.399963 + wSeed*6.2831853;
            float2 wOff = float2(cos(fa),sin(fa))*fr;
            wTrans.r += cameraImage.sample(liquidSampler,wUvR+wOff).r;
            wTrans.g += cameraImage.sample(liquidSampler,wUvG+wOff).g;
            wTrans.b += cameraImage.sample(liquidSampler,wUvB+wOff).b;
        }
        wTrans /= 6.0;
    }
    float wThick = mix(0.36,1.10,1.0-wFacing);
    wTrans *= exp(-float3(0.75,0.46,0.26)*wThick);
    float wTLuma = dot(wTrans,float3(0.299,0.587,0.114));
    wTrans = max(float3(0.0),mix(float3(wTLuma),wTrans,1.22));
    // Ripple waves drive bright water lines and deeper dark troughs.
    float wW1 = sin(wq.x*9.0 + sin(wq.y*15.0 - wt*1.1)*1.6 - wt*2.1);
    float wW2 = sin(wq.y*26.0 - wq.x*6.0 + wt*1.7 + sin(wq.x*4.5)*0.9);
    // Spectral neon hue (Ripples Neon mode): cos palette, luma-preserving x1.28 saturation, normalised.
    float wPhase = wq.x*0.85 + wW1*0.35 + wW2*0.25 - wt*0.55;
    float3 wSp1 = 0.5 + 0.5*cos(6.28318*(wPhase + float3(0.0,0.33,0.67)));
    float3 wSpec = max(float3(0.0),mix(float3(dot(wSp1,float3(0.2126,0.7152,0.0722))),wSp1,1.28));
    wSpec /= max(max(wSpec.r,wSpec.g),max(wSpec.b,0.08));
    float3 wSp2 = 0.5 + 0.5*cos(6.28318*(wPhase + 0.19 + float3(0.0,0.33,0.67)));
    float3 wLow = max(float3(0.0),mix(float3(dot(wSp2,float3(0.2126,0.7152,0.0722))),wSp2,1.20));
    wLow /= max(max(wLow.r,wLow.g),max(wLow.b,0.08));
    float wCrest = pow(max(0.0,0.5+0.5*wW1),3.0);
    float wBand = pow(max(0.0,0.5+0.5*sin(wq.y*9.0 + wq.x*2.2 - wt*1.8 + wW1*1.0)),5.0);
    float wLine = pow(max(0.0,0.5+0.5*sin(wq.x*6.5 - wq.y*3.5 + wt*1.5)),3.0);
    float wRidge = min(1.6, 0.55*wCrest + 0.85*wBand + 0.45*wLine);
    float wTrough = smoothstep(-0.05,-0.95,wW1);
    float wTrough2 = smoothstep(0.10,0.90,0.5-0.5*wW2);
    float wDark = clamp(wTrough*0.75 + wTrough2*0.45, 0.0, 1.0);
    float wThrough = mix(0.46,0.88,pow(wFacing,1.1));
    float3 wBody = mix(wSpec*0.38, mix(wSpec,float3(1.0),0.30), 0.5+0.5*wW1);
    float3 wColor = wTrans*wThrough*(1.0-0.5*wFresnel) + wBody*(1.0-wThrough)*(1.0-0.6*wFresnel);
    // Wave structure: bright water lines on crests, deeper shadow in the troughs.
    wColor *= mix(1.0, 0.30, wDark*(0.55+0.45*wSharp));
    wColor = mix(wColor, wColor*(0.70+wLow*0.60)+wLow*0.05, wDark*0.40*(0.5+0.5*wSharp));
    wColor += mix(wSpec,float3(1.0),0.22)*wRidge*(0.42+0.34*wSharp)*(1.0-0.45*wFresnel);
    // Darker silhouette than Water.
    float wEdge = 1.0 - wFacing;
    wColor *= mix(1.0, 0.22, smoothstep(0.62,1.0,wEdge));
    // Strong reflections.
    float3 wRefl = reflect(-wv,wn);
    float wH1 = pow(max(0.0,dot(wRefl,normalize(float3(-0.38,0.62,0.68)))),150.0);
    float wH2 = pow(max(0.0,dot(wRefl,normalize(float3(0.55,0.30,0.78)))),80.0);
    float wH3 = pow(max(0.0,dot(wRefl,normalize(float3(0.15,-0.72,0.68)))),60.0);
    float3 wStreak = (mix(float3(1.0,0.99,0.97),wSpec,0.62)*wH1*5.4 + wSpec*wH2*3.0 + wLow*wH3*2.0)*(0.22+0.78*wSharp);
    float3 wEnv = max(float3(0.0),_output.color.rgb);
    wColor += wEnv*(1.45+2.0*wFresnel)*(0.6+0.4*wSharp) + wStreak*(0.72+1.0*wFresnel);
    wColor += mix(wSpec,float3(1.0),0.15)*pow(wEdge,5.0)*(0.55+0.40*(0.5+0.5*sin(wq.x*22.0+wt*2.2+wq.y*4.0)))*wSharp;
    // Grade: vivid, contrasty, ready for both light and dark rooms.
    float wLuma = dot(wColor,float3(0.2126,0.7152,0.0722));
    wColor = max(float3(0.0),mix(float3(wLuma),wColor,1.42));
    wColor = max(float3(0.0),(wColor-0.10)*1.20+0.10);
    float wAlpha = mix(0.50,1.0,max(wFresnel,smoothstep(0.10,0.90,wEdge)));
    wAlpha *= mix(1.0,smoothstep(0.0,0.60,wFacing),wCoc);
    _output.color = float4(wColor,wAlpha);
    """
}
