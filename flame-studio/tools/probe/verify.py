"""Run in the directory containing probe.mp4 and raw streams."""
import array
import pathlib
import subprocess
import sys

def check(condition, message):
    if not condition:
        raise ValueError(message)

def decode(*args):
    return subprocess.check_output(["ffmpeg", "-v", "error", "-i", "probe.mp4", *args, "-"])

check(pathlib.Path("video.rgb").stat().st_size == 300*1920*1080*3, "RGB length")
check(pathlib.Path("audio.pcm").stat().st_size == 480000*4, "PCM length")
light = decode("-an", "-vf", "scale=1:1", "-pix_fmt", "gray", "-f", "rawvideo")
marks = [i for i, value in enumerate(light) if value > 225]
check(len(light) == 300 and marks == [30, 270], f"video: {marks}")
audio = array.array("h", decode("-vn", "-ac", "2", "-ar", "48000", "-f", "s16le"))
if sys.byteorder != "little":
    audio.byteswap()
check(480000 <= len(audio)//2 < 481024, "AAC length including padding")
for channel in range(2):
    hits = [i for i, v in enumerate(audio[channel::2]) if abs(v) > 3000]
    starts = [v for i, v in enumerate(hits) if not i or v-hits[i-1] > 96]
    check(len(starts) == 2, f"events: {starts}")
    for frame, onset in zip(marks, starts):
        delta = onset - frame*1600
        print(f"channel={channel} frame={frame} sample={onset} delta_ms={delta/48:.3f}")
        check(abs(delta) <= 1600, "sync exceeds one frame")
