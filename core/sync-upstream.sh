#!/bin/sh
# Copies the modules this app shares with Aeri (github.com/grapedjuice/ytm-rs) out of a
# checkout of it, with the few edits they need here.
#   sh core/sync-upstream.sh ../ytm-rs
set -eu
from="$1/src"
to="$(dirname "$0")/src/upstream"
patches="$(dirname "$0")/patches"
for f in ytm ytmapi webmusic model innertube locale m4a jsc lyrics lyrics_cache; do
  # Their tests lean on the rest of the desktop app: they run upstream.
  sed '/^#\[cfg(test)\]$/,$d' "$from/$f.rs" > "$to/$f.rs"
done
# The tests in the middle of model.rs cut it short: take the whole file.
awk '/^#\[cfg\(test\)\]$/ {skip=1; next} skip && /^}$/ {skip=0; next} !skip' "$from/model.rs" \
  | sed 's/\([ (<]\)egui::/\1crate::egui::/g' > "$to/model.rs"
sed '/^#\[cfg(test)\]$/,$d' "$from/hls/transport.rs" > "$to/transport.rs"
mkdir -p "$to/../assets/ejs" "$to/../../../App/Themes"
cp "$1"/assets/ejs/* "$to/../assets/ejs/"
cp "$1"/assets/themes/presets/*.json "$to/../../../App/Themes/"
cat "$patches/innertube.rs" >> "$to/innertube.rs"
sed -i.bak "s/localzone::/crate::localzone::/" "$to/ytmapi.rs" && rm "$to/ytmapi.rs.bak"
git -C "$1" rev-parse HEAD > "$to/COMMIT"
