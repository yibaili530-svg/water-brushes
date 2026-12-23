export const vertexShader=`
attribute vec3 radial;
uniform float clock,relief;
varying vec2 vUv;varying vec3 vNormal,vPos;
void main(){
 vUv=uv;float d=uv.x*.055;
 float wave=.20*sin(d*31.-clock*3.3)+.06*sin(d*57.+clock*2.);
 vec3 p=position+radial*wave*relief;
 vNormal=normalize(normalMatrix*normal);vPos=(modelViewMatrix*vec4(p,1.)).xyz;
 gl_Position=projectionMatrix*vec4(vPos,1.);
}`;
export const fragmentShader=`
uniform sampler2D backdrop;uniform float clock,relief,waveMode,mirror,liveCamera;
uniform vec2 resolution,cover;
varying vec2 vUv;varying vec3 vNormal,vPos;
vec3 spectral(float t){return .5+.5*cos(6.28318*(t+vec3(0.,.33,.67)));}
vec2 cameraUV(vec2 p){p=(p-.5)*cover+.5;p.x=mix(p.x,1.-p.x,mirror);return clamp(p,.002,.998);}
void main(){
 vec2 q=vUv;float t=clock;
 float f=sin(q.x*9.+sin(q.y*15.-t*1.1)*1.6-t*2.1);
 float w=sin(q.y*26.-q.x*6.+t*1.7+sin(q.x*4.5)*.9);
 vec3 dp1=dFdx(vPos),dp2=dFdy(vPos);vec2 du1=dFdx(q),du2=dFdy(q);
 vec3 basis=dp1*du2.y-dp2*du1.y;basis*=du1.x*du2.y-du1.y*du2.x<0.?-1.:1.;
 vec3 u=basis/max(.00001,length(basis)),v=normalize(cross(vNormal,u));
 vec3 n=normalize(vNormal+(u*f*.32+v*w*.25)*relief),eye=normalize(-vPos);
 if(dot(n,eye)<0.)n=-n;
 float face=clamp(dot(n,eye),0.,1.),edge=1.-face,fresnel=.03+.97*pow(edge,5.);
 vec2 screen=gl_FragCoord.xy/resolution;
 vec3 ray=refract(-eye,n,1./1.333);
 vec2 offset=clamp((ray.xy/max(.25,abs(ray.z))+eye.xy/max(.25,abs(eye.z)))*.042,vec2(-.1),vec2(.1));
 float split=.006+.014*edge;
 vec3 transmitted=vec3(texture2D(backdrop,cameraUV(screen+offset+offset*split)).r,texture2D(backdrop,cameraUV(screen+offset)).g,texture2D(backdrop,cameraUV(screen+offset-offset*split)).b);
 float phase=q.x*.12+f*.15+w*.1-t*.07;
 vec3 hue=spectral(phase),low=spectral(phase+.19);hue/=max(.08,max(hue.r,max(hue.g,hue.b)));
 float crest=pow(.5+.5*f,3.),band=pow(.5+.5*sin(q.y*9.+q.x*2.2-t*1.8+f),5.);
 float trough=1.-smoothstep(-.95,-.05,f);
 vec3 absorption=exp(-vec3(.9,.35,.18)*(.3+edge*.8));
 float through=mix(.56,.72,face);
 vec3 col=transmitted*absorption*through+mix(hue*.25,hue*.7+.1,.5+.5*f)*(1.-through);
 col*=1.-trough*mix(.5,.74,waveMode);
 col+=mix(hue,vec3(1.),.2)*(crest*.36+band*.48);
 vec3 r=reflect(-eye,n);
 float shine=pow(max(0.,dot(r,normalize(vec3(-.38,.62,.68)))),100.);
 float rim=pow(max(0.,dot(r,normalize(vec3(.55,.3,.78)))),65.);
 vec3 environment=texture2D(backdrop,cameraUV(vec2(.5)+r.xy*.45)).rgb;
 col+=environment*(.12+.5*fresnel)+mix(vec3(1.),hue,.4)*shine*3.5+low*rim*1.7;
 col+=hue*pow(edge,4.)*mix(.3,.8,waveMode);
 col*=1.-smoothstep(.65,1.,edge)*mix(.28,.65,waveMode);
 float luma=dot(col,vec3(.2126,.7152,.0722));col=max(vec3(0.),mix(vec3(luma),col,1.35));
 col=col/(vec3(1.)+col*.38);gl_FragColor=vec4(pow(max(col,vec3(0.)),vec3(.85)),.98);
}`;
