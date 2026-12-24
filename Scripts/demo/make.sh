#!/bin/zsh
# Makes docs/demo: the trailer and the README's GIF. Needs Wolfram and ffmpeg, and takes a few minutes.
# It asks no model, because the answers it gave about TestPapers/resonance-and-ripples.pdf are in recordings/, and records no screen:
# the desktop is drawn, and the panels are Quod's own, drawn in windows that are never shown.
set -euo pipefail
cd "${0:A:h}/../.."
export DEMO="$(mktemp -d)" FFMPEG="$(command -v ffmpeg)"
trap 'rm -rf "$DEMO"' EXIT
cp -R Sources Package.swift "$DEMO"
cp Scripts/demo/*.swift "$DEMO/Sources/Quod"
cp Scripts/demo/recordings/*.json TestPapers/resonance-and-ripples.pdf Assets/AppIcon.icns "$DEMO"
out="$PWD/docs/demo"
mkdir -p "$out" "$DEMO/st"
cd "$DEMO"
# The demo starts instead of the app, and the copy has no tests.
sed -i '' 's/^@main$//' Sources/Quod/QuodApp.swift
sed -i '' '/\.testTarget/d' Package.swift
swift build -c release --product Quod
quod=.build/release/Quod
# Runs a line for each argument at the same time, and stops if one fails.
each() { local pids=() line; for line in "$@"; do ${=line} & pids+=($!); done; for line in $pids; do wait $line; done }
each "$quod prep wrong" "$quod prep verified" "$quod prep line" "$quod prep surface"
each "$quod states wrong" "$quod states verified" "$quod states line" "$quod states surface"
parts=()
for i in {0..7}; do parts+=("$quod frames $((i * 492)) $(((i + 1) * 492)) $i.mp4"); echo "file '$i.mp4'" >> parts.txt; done
each $parts
ffmpeg -v error -y -f concat -safe 0 -i parts.txt -c copy raw.mp4
each "ffmpeg -v error -y -i raw.mp4 -c:v libx264 -preset slow -crf 28.5 -pix_fmt yuv420p -movflags +faststart -an $out/quod-trailer.mp4" \
     "ffmpeg -v error -y -ss 6.1 -t 13.4 -i raw.mp4 -filter_complex fps=15,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle $out/quod-check.gif"
ls -l "$out"
