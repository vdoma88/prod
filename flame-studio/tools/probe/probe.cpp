#include <flame/timeline.hpp>
#include <algorithm>
#include <cmath>
#include <fstream>
#include <numbers>
#include <vector>

int main() {
    constexpr flame::Timeline timeline{300};
    constexpr int width=1920, height=1080;
    std::ofstream rgb("video.rgb",std::ios::binary), pcm("audio.pcm",std::ios::binary);
    rgb.exceptions(std::ios::badbit | std::ios::failbit);
    pcm.exceptions(std::ios::badbit | std::ios::failbit);
    std::vector<unsigned char> frame(width*height*3);
    for(int n=0;n<300;++n) {
        const int sway=int(15*std::sin(n*0.19));
        const bool mark=n==30 || n==270;
        const auto range=timeline.range(n).value();
        for(int y=0;y<height;++y) for(int x=0;x<width;++x) {
            auto pixel=frame.data()+3*(y*width+x);
            if(mark) { std::fill_n(pixel,3,255); continue; }
            int dx=x-960, h=648-y;
            int bend=h>0 ? h*sway/220 : 0;
            int u=dx-bend;
            int glow=1000000/(10000+dx*dx+(h-85)*(h-85));
            int r=13+glow,g=10+glow/2,b=16+glow/8;
            if(h<0 && std::abs(dx)<42) {
                r=std::max(32,215+h/3-dx*dx/24);g=r*3/4;b=r/2;
            }
            int radius=44-(h-54)*(h-54)/640;
            if(h>0 && radius>0 && std::abs(u)<radius) {
                r=255; g=161+2*(radius-std::abs(u)); b=45+3*(radius-std::abs(u));
            }
            if(h>=0 && h<26 && std::abs(dx)<4) {r=65;g=29;b=16;}
            if(y>=1000 && y<1006 && x>=120 && x<1800) {
                bool past=(x-120)*300 < (n+1)*1680;
                r=past?238:57;g=past?178:50;b=past?85:47;
            }
            pixel[0]=r;pixel[1]=g;pixel[2]=b;
        }
        rgb.write(reinterpret_cast<const char*>(frame.data()),frame.size());
        for(auto i=range.begin;i<range.end;++i) {
            auto k=i-range.begin;
            int value=mark && k<480 ? int(12000*std::sin(2*std::numbers::pi*k/48)) : 0;
            auto bits=static_cast<std::uint16_t>(value);
            for(int channel=0;channel<2;++channel) {
                pcm.put(static_cast<char>(bits&255));
                pcm.put(static_cast<char>(bits>>8));
            }
        }
    }
    rgb.close();
    pcm.close();
}
