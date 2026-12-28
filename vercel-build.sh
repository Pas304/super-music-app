#!/usr/bin/env bash
# Builds the web version on Vercel, whose machines come without Flutter.
set -euo pipefail

FLUTTER_VERSION=3.50.4 # Keep the same as .github/workflows/ios-build.yml.
FLUTTER_DIR="$HOME/flutter"
export PATH="$FLUTTER_DIR/bin:$PATH"

case "${1:-}" in
  install)
    [ -d "$FLUTTER_DIR" ] || git clone --quiet --depth 1 \
      --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$FLUTTER_DIR"
    flutter pub get --enforce-lockfile
    npm ci --ignore-scripts --no-fund # For api/.
    ;;
  build)
    # Serves the drawing engine from this site instead of from Google.
    flutter build web --release --no-web-resources-cdn
    ;;
  *)
    echo "usage: $0 install|build" >&2
    exit 1
    ;;
esac
