#!/bin/bash
set -euo pipefail
name=DepthAnythingV2SmallF16.mlpackage
root="$HOME/Library/Application Support/DeArtifactStudio"
revision=cfef6f6f2a70783dedc0bfae40cecbc2052285d3
mkdir -p "$root"
verify() {
  (cd "$1" && shasum -a 256 -c <<'HASHES'
2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7  Manifest.json
44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042  Data/com.apple.CoreML/model.mlmodel
fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed  Data/com.apple.CoreML/weights/weight.bin
HASHES
  )
}
if [[ -e "$root/$name" ]]; then verify "$root/$name"; echo "Already installed: $root/$name"; exit 0; fi
tmp=$(mktemp -d "$root/download.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
for part in Manifest.json Data/com.apple.CoreML/model.mlmodel Data/com.apple.CoreML/weights/weight.bin; do
  mkdir -p "$tmp/$name/$(dirname "$part")"
  curl -fsSL --retry 3 "https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/$revision/$name/$part" -o "$tmp/$name/$part"
done
verify "$tmp/$name"
mv "$tmp/$name" "$root/$name"
echo "Installed $root/$name"
