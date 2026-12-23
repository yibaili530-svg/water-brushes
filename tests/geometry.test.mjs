import assert from 'node:assert/strict';
import * as THREE from '../vendor/three.module.js';
import {makeStrokeGeometry,MotionFilter,geometryBytes} from '../geometry.js';
for(const pts of [[new THREE.Vector3(),new THREE.Vector3(.3,0,0)],[new THREE.Vector3(),new THREE.Vector3(.1,.1,0),new THREE.Vector3(.2,0,.1)],Array.from({length:80},(_,i)=>new THREE.Vector3(Math.sin(i*.1)*.2,Math.cos(i*.1)*.2,i*.005))]){
 const g=makeStrokeGeometry(pts);assert.ok(g);assert.ok(geometryBytes(g)<4e6);
 for(const a of Object.values(g.attributes))assert.ok([...a.array].every(Number.isFinite));
 assert.ok([...g.index.array].every(i=>i<g.attributes.position.count));
 const a=new THREE.Vector3().fromBufferAttribute(g.attributes.position,0),b=new THREE.Vector3().fromBufferAttribute(g.attributes.position,g.attributes.position.count-1);
 assert.ok(a.distanceTo(pts[0])<1e-6);assert.ok(b.distanceTo(pts.at(-1))<1e-6);
 g.dispose();
}
assert.equal(makeStrokeGeometry([new THREE.Vector3(),new THREE.Vector3()]),null);
const f=new MotionFilter();let energy=0,filtered=0;
for(let i=0;i<120;i++){const x=Math.sin(i*2.4)*.002,p=f.update(new THREE.Vector3(x,0,0),i*33,.045);energy+=x*x;filtered+=p.x*p.x;}assert.ok(filtered<energy*.35);f.reset();assert.equal(f.update(new THREE.Vector3(1,0,0),0).x,1);
console.log('Web mesh, cap, allocation, jitter and reset checks passed.');
