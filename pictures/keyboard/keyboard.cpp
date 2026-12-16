// Draws a dark Mac keyboard with a lit ctrl key, the way a camera would: light is followed as it bounces.
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include <thread>
#include <atomic>
#include <algorithm>
using namespace std; typedef float F;
struct V{F x,y,z;}; V operator+(V a,V b){return{a.x+b.x,a.y+b.y,a.z+b.z};} V operator-(V a,V b){return{a.x-b.x,a.y-b.y,a.z-b.z};} V operator*(V a,F s){return{a.x*s,a.y*s,a.z*s};}
F dot(V a,V b){return a.x*b.x+a.y*b.y+a.z*b.z;} V norm(V a){return a*(1/sqrtf(dot(a,a)));} V cross(V a,V b){return{a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
struct K{F x,z,w;int tw,lit;size_t off;}; vector<K> keys; vector<unsigned char> tex; const int N=512;
const F H=.085,R=.1,E=.018,G=.062,LIFT=.03; // height, corner, edge softness, half gap, air under a key
struct Rng{unsigned s; F operator()(){s^=s<<13;s^=s>>17;s^=s<<5;return (s>>8)*(1.f/16777216);}};
F sdKey(const K&k,V p){F hx=k.w/2-G,hz=.5f-G; F qx=fabsf(p.x-k.x-k.w/2)-hx+R,qz=fabsf(p.z-k.z)-hz+R; F d2=hypotf(max(qx,0.f),max(qz,0.f))+min(max(qx,qz),0.f)-R;
 F hy=(H-LIFT)/2,dy=fabsf(p.y-(H+LIFT)/2)-hy+E,dx=d2+E; return hypotf(max(dx,0.f),max(dy,0.f))+min(max(dx,dy),0.f)-E;}
vector<int> rowOf[8];
F map(V p,int&id){F d=1e9;id=-1;int r=(int)lroundf(-p.z);for(int q=max(0,r-1);q<=min(6,r+1);q++)for(int i:rowOf[q]){const K&k=keys[i];if(p.x<k.x-.5f||p.x>k.x+k.w+.5f)continue;F e=sdKey(k,p);if(e<d){d=e;id=i;}}return min(d,.45f);}
F foot(const K&k,V p){F qx=fabsf(p.x-k.x-k.w/2)-(k.w/2-G)+R,qz=fabsf(p.z-k.z)-(.5f-G)+R;return hypotf(max(qx,0.f),max(qz,0.f))+min(max(qx,qz),0.f)-R;}
F env(V d){ // one wide soft light behind the keyboard, a faint one from the left
 F e=.012f; F a=(d.y-.34f)/.16f,b=(d.x*.9f+d.z*.25f+.05f)/.75f; if(d.z<0)e+=1.9f*expf(-a*a*a*a-b*b*b*b); F c=(d.x+.8f)/.3f,f=(d.y-.5f)/.3f; e+=.22f*expf(-c*c-f*f); return e;}
int ctrl; bool lit=true;
F pool(V p){F x=p.x-2.6f,z=p.z+.9f;return .015f+.62f*expf(-(x*x/9.f+z*z/4.2f));} // the light only reaches the keys near ctrl
F trace(V o,V d,Rng&r){F L=0,T=1;for(int b=0;b<5;b++){
 F t=0;int id=-1;bool hit=false,deck=false; if(o.y>H+.001f){if(d.y>=0)return b?L+T*env(d)*pool(o):L;t=(H+.001f-o.y)/d.y;}
 for(int i=0;i<90;i++){V p=o+d*t;if(p.y>H+.002f&&d.y>0)break;if(p.y<=.0004f){deck=true;hit=true;break;}F e=map(p,id);if(e<.0006f){hit=true;break;}F s=e; if(d.y<0)s=min(s,max(p.y/-d.y,.0004f)+.0001f); t+=s;if(t>40)break;}
 if(!hit){if(d.y<=0)return L;return b?L+T*env(d)*pool(o):L;}
 V p=o+d*t,n;F alb,f0,rough;
 if(deck){n={0,1,0};p.y=.0005f;F g=foot(keys[ctrl],p);F gl=(lit?1.25f:.05f)*(g<0?1:expf(-g/(lit?.035f:.02f)));F m=1e9;int j;for(int q=0;q<7;q++)if(fabsf(p.z+q)<.8f)for(int i:rowOf[q])if(i!=ctrl)m=min(m,foot(keys[i],p));F o2=m<0?.05f:.05f*expf(-m/.02f);L+=T*(gl+o2);
  bool on=p.x>-.35f&&p.z<.95f;alb=.03f;f0=.11f;rough=.4f;if(!on&&p.z>=.95f){alb=.05f;}if(p.x<-.35f){alb=.04f;}}
 else{const F h=.0008f;int q;n=norm({map(p+V{h,0,0},q)-map(p-V{h,0,0},q),map(p+V{0,h,0},q)-map(p-V{0,h,0},q),map(p+V{0,0,h},q)-map(p-V{0,0,h},q)});
  const K&k=keys[id];alb=.022f;f0=.045f;rough=.34f;
  if(n.y>.95f){F u=(p.x-k.x-G)/(k.w-2*G)*k.tw,v=(p.z-k.z+.5f-G)/(1-2*G)*N; if(k.tw!=N){u=(p.x-k.x-G)/(1-2*G)*N; if(k.w==5)u=-1;} int a=(int)u,c=(int)v;if(a>=0&&c>=0&&a<k.tw-1&&c<N-1){F fu=u-a,fv=v-c;auto at=[&](int X,int Y){return tex[k.off+(size_t)Y*k.tw+X]/255.f;};F l=(at(a,c)*(1-fu)+at(a+1,c)*fu)*(1-fv)+(at(a,c+1)*(1-fu)+at(a+1,c+1)*fu)*fv;L+=T*l*(k.lit&&lit?3.f:.16f);}}}
 if(dot(n,d)>0)n=n*-1; F fr=f0+(1-f0)*powf(1-min(1.f,-dot(n,d)),5)*(1-rough*.6f);
 F z1=r(),z2=r();V dir; V a=fabsf(n.y)<.9f?V{0,1,0}:V{1,0,0};V tx=norm(cross(a,n)),ty=cross(n,tx);F ph=6.2831853f*z1;
 if(r()<.5f){T*=fr*2;F al=rough*rough;F c=sqrtf((1-z2)/(1+(al*al-1)*z2)),s=sqrtf(1-c*c);V h=tx*(cosf(ph)*s)+ty*(sinf(ph)*s)+n*c;dir=d-h*(2*dot(d,h));if(dot(dir,n)<=0)return L;}
 else{T*=alb*2;F c=sqrtf(1-z2),s=sqrtf(z2);dir=tx*(cosf(ph)*s)+ty*(sinf(ph)*s)+n*c;}
 if(T<.0008f)return L; o=p+n*.0015f;d=norm(dir);} return L;}
int main(int c,char**v){lit=c<11;int W=atoi(v[1]),Hh=atoi(v[2]),S=atoi(v[3]);FILE*f=fopen("keys.txt","r");int n;fscanf(f,"%d",&n);size_t off=0;for(int i=0;i<n;i++){K k;fscanf(f,"%f %f %f %d %d",&k.x,&k.z,&k.w,&k.tw,&k.lit);k.off=off;off+=(size_t)k.tw*N;if(k.lit)ctrl=i;rowOf[(int)-k.z].push_back(i);keys.push_back(k);}fclose(f);tex.resize(off);f=fopen("keys.raw","rb");fread(tex.data(),1,off,f);fclose(f);
 V key={1.5f,H,0};V eye=key+V{(F)atof(v[4]),(F)atof(v[5]),(F)atof(v[6])};F fov=atof(v[7]),shiftY=atof(v[8]),ap=atof(v[9]);
 V w=norm(key-eye),u=norm(cross(w,{0,1,0})),q=cross(u,w);F fd=sqrtf(dot(key-eye,key-eye)),th=tanf(fov*.0087266f);
 vector<F> im(W*Hh);atomic<int> y0{0};vector<thread> ts;for(int t=0;t<12;t++)ts.emplace_back([&]{int y;while((y=y0++)<Hh)for(int x=0;x<W;x++){Rng r{(unsigned)(y*W+x)*2654435761u+977u};for(int i=0;i<5;i++)r();F s=0;for(int i=0;i<S;i++){F px=((x+r())/W*2-1)*th*W/Hh,py=(1-(y+r())/Hh*2)*th+shiftY*th;V fp=eye+(w+u*px+q*py)*fd;F a=6.2831853f*r(),rr=ap*sqrtf(r());V o=eye+u*(cosf(a)*rr)+q*(sinf(a)*rr);s+=min(trace(o,norm(fp-o),r),6.f);}im[y*W+x]=s/S;}});for(auto&t:ts)t.join();
 f=fopen("out.raw","wb");fwrite(im.data(),4,im.size(),f);fclose(f);}
