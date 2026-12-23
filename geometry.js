import * as THREE from './vendor/three.module.js';
export function makeStrokeGeometry(points, radius=.025) {
  if(points.length<2)return null;
  const path=points.filter((p,i)=>!i||p.distanceToSquared(points[i-1])>1e-8);
  if(path.length<2)return null;
  const curve=new THREE.CatmullRomCurve3(path,false,'centripetal');
  const length=curve.getLength(); if(!Number.isFinite(length)||length<.0005)return null;
  const rings=Math.min(1000,Math.max(16,Math.ceil(length/.004))),sides=32;
  const frames=curve.computeFrenetFrames(rings,false),centers=curve.getSpacedPoints(rings);
  const vertices=(rings+1)*(sides+1),pos=new Float32Array(vertices*3),norm=new Float32Array(vertices*3),radial=new Float32Array(vertices*3),uv=new Float32Array(vertices*2),indices=[];
  const cap=Math.min(radius*1.15,length*.30);
  for(let i=0;i<=rings;i++){
    const d=i/rings*length,edge=Math.min(d,length-d),u=Math.min(1,edge/cap);
    const r=radius*Math.sqrt(Math.max(0,1-(1-u)**2))*(1+.14*Math.exp(-(((edge-cap)/(cap*1.6))**2)));
    const n=frames.normals[i],b=frames.binormals[i],t=frames.tangents[i],c=centers[i];
    for(let j=0;j<=sides;j++){
      const a=j/sides*Math.PI*2,cs=Math.cos(a),sn=Math.sin(a),k=i*(sides+1)+j;
      const v=n.clone().multiplyScalar(cs*r).addScaledVector(b,sn*r*.88);
      pos.set([c.x+v.x,c.y+v.y,c.z+v.z],k*3);radial.set([v.x,v.y,v.z],k*3);
      let normal=n.clone().multiplyScalar(cs).addScaledVector(b,sn/.88);
      if(u<1)normal.multiplyScalar(Math.sqrt(Math.max(0,1-(1-u)**2))).addScaledVector(t,(i<rings/2?-1:1)*(1-u));
      normal.normalize();norm.set(normal.toArray(),k*3);uv.set([d/.055,j/sides],k*2);
      if(i<rings&&j<sides){const q=k+sides+1;indices.push(k,q,k+1,q,q+1,k+1);}
    }
  }
  const g=new THREE.BufferGeometry();g.setAttribute('position',new THREE.BufferAttribute(pos,3));g.setAttribute('normal',new THREE.BufferAttribute(norm,3));g.setAttribute('radial',new THREE.BufferAttribute(radial,3));g.setAttribute('uv',new THREE.BufferAttribute(uv,2));g.setIndex(indices);g.computeBoundingSphere();g.boundingSphere.radius+=radius*.35;return g;
}
export function geometryBytes(g){return Object.values(g.attributes).reduce((n,a)=>n+a.array.byteLength,0)+(g.index?.array.byteLength||0);}
export class MotionFilter {
  reset(){this.previous=null;this.output=null;this.velocity=new THREE.Vector3();this.time=0;}
  constructor(){this.reset();}
  update(p,time,latency=0){
    if(!this.previous){this.previous=p.clone();this.output=p.clone();this.time=time;return p.clone();}
    const dt=Math.max(.001,Math.min(.15,(time-this.time)/1000));
    const observed=p.clone().sub(this.previous).divideScalar(dt),a=1-Math.exp(-dt*20);
    this.velocity.lerp(observed,a);const speed=this.velocity.length(),hz=1.1+18*Math.max(0,speed-.05);
    this.output.lerp(p,1-Math.exp(-dt*2*Math.PI*hz));
    const coherent=speed>.001&&observed.length()>.001?Math.max(0,this.velocity.dot(observed)/(speed*observed.length())):0;
    const weight=p.distanceTo(this.output)<.004?0:THREE.MathUtils.clamp((observed.length()-.08)/.16,0,1)*coherent**2;
    const lead=this.velocity.clone().multiplyScalar(Math.min(.10,Math.min(.065,latency)+1/(2*Math.PI*hz))*weight).clampLength(0,.028);
    this.previous.copy(p);this.time=time;return this.output.clone().add(lead);
  }
}
