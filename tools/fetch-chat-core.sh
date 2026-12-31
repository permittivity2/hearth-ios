#!/bin/sh
# Puts hearth-chat-core's Swift package (the chat core: OpenMLS, the encrypted store; `import HearthChat`) where the
# project expects it, Packages/HearthChat, checked against tools/chat-core.pin. The package is NOT in this public
# repository (.gitignore): the core repository is private and its hosting is still to be decided, so every build
# machine fetches it first.
#
#   tools/fetch-chat-core.sh [DIR]
#     DIR   a directory holding the release files HearthChat-swiftpm-<v>.zip (and HearthChatFFI.xcframework.zip);
#           default ~/hearth-core-art/<version> (where they are on macmini001). With HEARTH_CHAT_CORE_URL (or url= in the
#           pin) set and no DIR, the files are downloaded from there instead.
#
# Every sha256 is compared with the pin: the zip, the XCFramework zip when it is there, both static libraries and the
# bindings after unzipping. A mismatch removes what was unpacked and fails.
set -eu
cd "$(dirname "$0")/.."
pin=tools/chat-core.pin
val() { sed -n "s/^$1=//p" "$pin" | head -1; }
version=$(val version)
want_zip=$(val swiftpm_sha256)
want_xcf=$(val xcframework_checksum)
want_dev=$(val lib_ios_arm64_sha256)
want_sim=$(val lib_ios_simulator_sha256)
want_bind=$(val bindings_sha256)
url=${HEARTH_CHAT_CORE_URL:-$(val url)}
zip=HearthChat-swiftpm-$version.zip

sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }

src=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -z "$src" ] && [ -n "$url" ]; then
    case $url in https://*) ;; *) echo "the core's URL must be https://"; exit 1 ;; esac
    echo "downloading $zip from $url"
    curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$tmp/$zip" "$url/$zip"
    curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$tmp/HearthChatFFI.xcframework.zip" "$url/HearthChatFFI.xcframework.zip" || true
    src=$tmp
fi
src=${src:-$HOME/hearth-core-art/$version}
[ -f "$src/$zip" ] || { echo "no $zip in $src (give the directory, or set HEARTH_CHAT_CORE_URL)"; exit 1; }

got=$(sha "$src/$zip")
[ "$got" = "$want_zip" ] || { echo "$zip: sha256 $got, the pin says $want_zip"; exit 1; }
if [ -f "$src/HearthChatFFI.xcframework.zip" ]; then
    got=$(sha "$src/HearthChatFFI.xcframework.zip")
    [ "$got" = "$want_xcf" ] || { echo "HearthChatFFI.xcframework.zip: sha256 $got, the pin says $want_xcf"; exit 1; }
fi

rm -rf Packages/HearthChat.new
mkdir -p Packages/HearthChat.new
unzip -q "$src/$zip" -d Packages/HearthChat.new
x=Packages/HearthChat.new/HearthChatFFI.xcframework
check() {
    got=$(sha "$1")
    [ "$got" = "$2" ] || { echo "$1: sha256 $got, the pin says $2"; rm -rf Packages/HearthChat.new; exit 1; }
}
check "$x/ios-arm64/libhearth_chat_ffi.a" "$want_dev"
check "$x/ios-arm64_x86_64-simulator/libhearth_chat_ffi.a" "$want_sim"
check Packages/HearthChat.new/Sources/HearthChat/HearthChat.swift "$want_bind"
# the package's own test target needs a relay stub the app never has: the app builds the library only
rm -rf Packages/HearthChat.new/Tests
sed -i.bak '/testTarget/d' Packages/HearthChat.new/Package.swift && rm -f Packages/HearthChat.new/Package.swift.bak
rm -rf Packages/HearthChat
mv Packages/HearthChat.new Packages/HearthChat
echo "$version" > Packages/HearthChat/VERSION
echo "hearth-chat-core $version in Packages/HearthChat (every sha256 as pinned)"
