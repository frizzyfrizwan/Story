#!/bin/zsh
# Cuts a simulator recording to Apple's app preview size. Needs ffmpeg.
#
#   fastlane/candidates/movie.sh <in.mov> <out.mp4> <start> <end> iPhone|iPad
#
# Start and end are seconds into the recording. Moments where nothing moves
# are shortened to 1.4 seconds, and the last picture is held a little longer.
# Nothing is sped up or drawn over.
set -e
in=$1 out=$2 start=$3 end=$4
[[ $5 == iPad ]] && size=1200:1600 || size=886:1920
work=$(mktemp -d)
ffmpeg -v error -y -i $in -an -vf "fps=30,trim=$start:$end,setpts=PTS-STARTPTS,scale=$size:force_original_aspect_ratio=decrease,pad=$size:-1:-1" \
  -c:v libx264 -crf 12 -pix_fmt yuv420p $work/whole.mp4
ffmpeg -hide_banner -i $work/whole.mp4 -vf "freezedetect=n=0.0003:d=1.4" -f null - 2> $work/still.txt
keep=$(python3 -I - $work/still.txt <<'PY'
import re, sys
text = open(sys.argv[1]).read()
starts = [float(x) for x in re.findall(r"freeze_start: ([\d.]+)", text)]
ends = [float(x) for x in re.findall(r"freeze_end: ([\d.]+)", text)]
ends += [1e6] * (len(starts) - len(ends))
drops = [(s + 1.4, e) for s, e in zip(starts, ends)]
print("*".join(f"not(between(t,{a:.3f},{b - 0.02:.3f}))" for a, b in drops if b - 0.02 > a) or "1")
PY
)
ffmpeg -v error -y -i $work/whole.mp4 -an -vf "select='$keep',setpts=N/30/TB,tpad=stop_mode=clone:stop_duration=2.5" -r 30 \
  -c:v libx264 -profile:v high -level 4.0 -preset slow -crf 17 -pix_fmt yuv420p -movflags +faststart $out
rm -r $work
ffprobe -v error -select_streams v -show_entries stream=width,height,duration -of csv=p=0 $out
