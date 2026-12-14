#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/mac"
swiftc -O -swift-version 5 \
  -framework AppKit -framework AVFoundation -framework CoreImage -framework Foundation -framework Combine \
  -o Beam.app/Contents/MacOS/Beam \
  Sources/Theme.swift Sources/Store.swift Sources/ColorBurst.swift Sources/Render.swift Sources/Decode.swift Sources/QR.swift Sources/CBView.swift Sources/Views.swift
cp Info.plist Beam.app/Contents/Info.plist
printf 'APPL????' > Beam.app/Contents/PkgInfo
codesign --force --deep --sign - Beam.app
echo "Built Beam/mac/Beam.app"
