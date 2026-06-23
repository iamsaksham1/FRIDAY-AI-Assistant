#!/bin/bash
set -e
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  F.R.I.D.A.Y. — Build Script for Mac"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Step 1: Xcode Command Line Tools
if ! xcode-select -p &>/dev/null; then
    echo ""
    echo "📦  Xcode Command Line Tools not found."
    echo "    A popup will appear — click Install and wait (~5 mins)."
    xcode-select --install
    echo "    Once done, re-run this script: ./build.sh"
    exit 0
fi
echo "✅  Xcode tools found."

# Step 2: Homebrew
if ! command -v brew &>/dev/null; then
    echo ""
    echo "📦  Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    # Add brew to PATH for Apple Silicon
    eval "$(/opt/homebrew/bin/brew shellenv)" 2>/dev/null || true
fi
echo "✅  Homebrew found."

# Step 3: libcurl
if ! brew list curl &>/dev/null; then
    echo ""
    echo "📦  Installing curl..."
    brew install curl
fi
echo "✅  curl found."

CURL_PREFIX=$(brew --prefix curl)

echo ""
echo "🔨  Compiling friday.mm..."

clang++ friday.mm -o friday \
  -std=c++17 \
  -ObjC++ \
  -framework Foundation \
  -framework AppKit \
  -framework Speech \
  -framework AVFoundation \
  -framework Accelerate \
  -framework CoreGraphics \
  -I"$CURL_PREFIX/include" \
  -L"$CURL_PREFIX/lib" \
  -lcurl \
  -Wno-deprecated-declarations \
  -O2

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "✅  F.R.I.D.A.Y. compiled successfully!"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "  Run her with:"
echo "  ./friday"
echo ""
echo "  Then 👏👏 clap twice to wake her!"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
