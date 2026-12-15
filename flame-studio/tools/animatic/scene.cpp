#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <random>
#include <vector>
#include <numbers>
using namespace std;
constexpr int W=1280,H=720;
double sat(double x){return clamp(x,0.,1.);}
double ease(double x){x=sat(x);return x*x*(3-2*x);}
double sq(double x){return x*x;}
struct RGB{
 double r,g,b;
 RGB operator+(RGB a)const{return {r+a.r,g+a.g,b+a.b};}
 RGB operator*(double a)const{return {r*a,g*a,b*a};}
};
RGB mix(RGB a,RGB b,double f){return a*(1-f)+b*f;}
void sound(){
 ofstream out("room.pcm",ios::binary);
 out.exceptions(ios::badbit|ios::failbit);
 mt19937 rng(17);
 double air[2]{},low[2]{};
 for(int i=0;i<90*48000;i++){
  double t=i/48000., fade=ease(t/4)*ease((90-t)/5);
  for(int c=0;c<2;c++){
   double noise=double(rng())/rng.max()-.5;
   air[c]=.96*air[c]+.04*noise;
   low[c]=.998*low[c]+.002*noise;
   double v=air[c]*.055+low[c]*.16;
   // Soft bowed harmonics and a decaying bell at each scene change.
   for(double f:{146.832,220.,293.665,369.994})
    v+=.012*(1+.5*sin(.24*t+f))*sin(2*numbers::pi*(f+c*.045)*t+.35*sin(.55*t+f));
   for(double start:{1.,18.,35.,50.,65.,80.}){
    double u=t-start;
    if(u>0 && u<8) v+=.052*ease(u/.035)*exp(-u*.83)*sin(2*numbers::pi*(start==80?440:587.33)*u);
   }
   unsigned s=unsigned(int(v*fade*32767))&65535;
   out.put(char(s&255));out.put(char(s>>8));
  }
 }
}
int main(){
 sound();
 vector<RGB> bg(W*H);
 vector<unsigned char> frame(W*H*3);
 for(int y=0;y<H;y++)for(int x=0;x<W;x++){
  RGB v={10,10,15};
  v=v+RGB{31,20,12}*(1/(1+sq((x-940)/340.)+sq((y-240)/340.)));
  for(auto p:vector<RGB>{{1030,185,42},{1130,272,26},{160,375,62},{214,338,32},{932,126,16}}){
   double d=hypot(x-p.r,y-p.g)/p.b;
   v=v+RGB{47,28,10}*(.7*ease(1.6-d)+.3*exp(-d*d*.22));
  }
  bg[y*W+x]=v;
 }
 for(int n=0;n<2700;n++){
  double t=n/30., fade=ease(t/4)*ease((90-t)/1.5);
  bool split=t>=65 && t<80;
  double scale=split?.90:.82+.37*ease((t-5)/30)-.29*ease((t-60)/5);
  double flick=sin(4*t)+.45*sin(9*t)+.25*sin(17*t);
  double power=.97+.025*flick;
  double bend=(62+12*sin(t*2.5)+4*flick)*ease((t-50)/3);
  double cx=split?320:640-175*ease((t-79.99)/2);
  for(int y=0;y<H;y++){
   double h=(465-y)/scale, u=h/(264+3*flick);
   double radius=u>0&&u<1?66*sqrt(u)*pow(1-u,1.16):0;
   double curl=1.8*sin(h*.027+t*3)*sat(u);
   double wick=5*sin(h*.045)-.14*h;
   double hot=exp(-abs(h)/43);
   for(int x=0;x<W;x++){
    bool right=split && x>=640;
    double dx=(x-cx-(right?640:0))/scale;
    double shift=(split&&!right?0:bend)*sq(sat(u));
    double d=abs(dx-shift-curl);
    double halo=1/(1+sq((dx-shift*.18)/96)+sq((h-86)/126));
    RGB v=bg[y*W+x]+RGB{135,57,8}*(halo*power);
    double rim=h+5*sq(dx/32)+1.3*sin(dx*.18);
    if(abs(dx)<32 && rim<0){
     double shade=sqrt(1-sq(dx/32));
     double grain=((x*71+y*139+x*y*3)%31-15)*.23;
     v=RGB{179,109,33}*((.48+.52*shade)*(1+.003*max(h,-245.)))+RGB{111,104,72}*(hot*power)+RGB{1,.8,.5}*grain;
     if(rim>-4)v=v+RGB{46,46,30};
    }
    if(h>=0 && h<37 && abs(dx-wick)<2.4)v={33,19,15};
    if(h>0 && h<295 && d<140){
     double q=d/(radius+1);
     double shell=ease((radius-d+3)/6)*ease(h/12);
     double dark=ease((67-h)/39)*ease((.82-q)*4);
     RGB fire=mix({255,126,20},{255,252,193},ease((1-q)*1.65)*ease((1-u)*2.4));
     fire=mix(fire,{84,129,246},ease((41-h)/28));
     v=mix(v,fire,shell*(1-dark*.88));
     v=v+RGB{58,30,5}*(1/(1+sq(d/34))*ease(h/55)*ease((285-h)/75));
     v=v+RGB{215,52,9}*(1/(1+sq((dx-wick)/3)+sq((h-35)/4)));
    }
    if(split && x==640)v={120,94,63};
    int k=3*(y*W+x);
    for(double a:{v.r,v.g,v.b})frame[k++]=static_cast<unsigned char>(min(a*fade,255.));
   }
  }
  if(fwrite(frame.data(),1,frame.size(),stdout)!=frame.size())return 1;
 }
}
