"""Regenerate the original, short A/V test patterns with FFmpeg (libx264)."""
from pathlib import Path
import subprocess
import tempfile

samples = Path(__file__).resolve().parents[1] / "Samples"


def run(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", *args], check=True)


with tempfile.TemporaryDirectory() as scratch:
    subs = []
    for code, label in [("zho", "内嵌中文字幕"), ("eng", "Embedded English")]:
        file = Path(scratch) / f"{code}.srt"
        file.write_text("".join(
            f"{i + 1}\n00:00:{i:02},000 --> 00:00:{i:02},950\n{label} · {i:02} s\n\n"
            for i in range(12)
        ), encoding="utf-8")
        subs.append(file)
    mp4 = samples / "Pattern.mp4"
    run("-f", "lavfi", "-i", "testsrc=size=640x360:rate=24:duration=12",
        "-f", "lavfi", "-i", "sine=frequency=330:duration=12",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "27", "-g", "24", "-bf", "0",
        "-c:a", "aac", "-b:a", "48k", "-movflags", "+faststart", mp4)
    run("-i", mp4, "-f", "lavfi", "-i", "sine=frequency=660:duration=12",
        "-i", subs[0], "-i", subs[1], "-f", "ffmetadata", "-i", samples / "Tracks.ffmeta",
        "-map_chapters", "4", "-map", "0:v", "-map", "0:a", "-map", "1:a",
        "-map", "2:s", "-map", "3:s", "-c", "copy", "-c:a:1", "aac", "-b:a:1", "48k",
        "-metadata:s:a:0", "title=Low (330 Hz)", "-metadata:s:a:1", "title=High (660 Hz)",
        "-metadata:s:s:0", "language=zho", "-metadata:s:s:1", "language=eng",
        "-disposition:a:0", "default", "-disposition:s:0", "default", samples / "Tracks.mkv")
