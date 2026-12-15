import re
from pathlib import Path
vtt=Path("captions.vtt").read_text()
cues=re.findall(r"(\d\d):(\d\d)\.(\d{3}) --> (\d\d):(\d\d)\.(\d{3})\n(.+?)(?=\n\n|\Z)",vtt,re.S)
assert len(cues)==12
with open("titles.ass","w") as out:
    print("""[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Main,DejaVu Sans,38,&H00F0F7FF,&H00FFFFFF,&H00100D0C,&H80000000,0,0,0,0,100,100,0,0,1,2,1,2,50,50,52,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text""",file=out)
    def stamp(t):
        n=round(t*100)
        return f"0:{n//6000:02}:{n//100%60:02}.{n%100:02}"
    def line(a,b,style,text):
        print(f"Dialogue: 0,{stamp(a)},{stamp(b)},Main,,0,0,0,,{{{style}}}{text}",file=out)
    line(1,89,r"\an7\pos(52,37)\fs21\bord0\c&H9DC8EE&\fad(800,500)","ЯЗЫК ПЛАМЕНИ    /    1.7")
    line(2,13,r"\fs47\fnDejaVu Serif\fad(1300,1300)","Наблюдение за пламенем")
    line(13,18,r"\fad(600,600)","Смотрите на экран. Зажигать свечу не нужно.")
    for x,label in [(320,"Ровное горение"),(960,"Движение воздуха")]:
        line(65,80,rf"\an8\pos({x},90)\fs31\fad(350,350)",label)
    line(81,89,r"\an4\pos(655,322)\fs43\fnDejaVu Serif\fad(700,500)",r"01   Наблюдение\N\N02   Предположение")
    prev=0
    for m,s,f,M,S,F,text in cues:
        a=int(m)*60+int(s)+int(f)/1000
        b=int(M)*60+int(S)+int(F)/1000
        assert prev<=a<b<=90
        prev=b
        line(a,b,r"\fad(120,140)",text.strip().replace("\n",r"\N"))
