"""Small silent synthetic streams for the simulator test target only."""
from pathlib import Path
import subprocess
import sys

destination = Path(__file__).resolve().parents[1] / "NovaPlayerTests" / "Codecs"
destination.mkdir(exist_ok=True)
ffmpeg = sys.argv[1] if len(sys.argv) == 2 else "ffmpeg"
source = "testsrc2=size=320x180:rate=12:duration=3"
for filename, options in [
    ("HEVC10.mkv", ["-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-x265-params",
                    "log-level=error:pools=2:frame-threads=1:colorprim=9:transfer=16:colormatrix=9", "-color_primaries", "bt2020",
                    "-color_trc", "smpte2084", "-colorspace", "bt2020nc"]),
    ("AV1.mkv", ["-c:v", "libaom-av1", "-cpu-used", "8", "-b:v", "0"]),
    ("VP9.webm", ["-c:v", "libvpx-vp9", "-cpu-used", "5", "-b:v", "0"]),
]:
    subprocess.run([ffmpeg, "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", source,
                    *(["-vf", "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc"]
                      if filename == "HEVC10.mkv" else []), "-an", "-threads", "2", "-crf", "39", *options, destination / filename], check=True)
