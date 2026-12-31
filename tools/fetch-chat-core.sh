#!/bin/sh
# Puts hearth-chat-core's Swift package (the chat core: OpenMLS, the encrypted store; `import HearthChat`) where the
# project expects it, Packages/HearthChat, checked against tools/chat-core.pin. The package is not committed here
# (.gitignore): it is downloaded from the core's public GitHub release, or taken from a local directory.
#
#   tools/fetch-chat-core.sh [DIR]
#     (no DIR)  download HearthChat-swiftpm-<v>.zip and HearthChatFFI.xcframework.zip over https from url= in the pin
#               (https://github.com/permittivity2/hearth-chat-core/releases/download/hearth-chat-v<v>), or from
#               HEARTH_CHAT_CORE_URL when set.
#     DIR       a local directory holding those release files instead (a build machine without the network);
#               HEARTH_CHAT_CORE_DIR does the same.
#
# Every sha256 is compared with the pin: both zips, both static libraries and the bindings after unzipping. A mismatch
# removes what was unpacked and fails.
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

src=${1:-${HEARTH_CHAT_CORE_DIR:-}}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -z "$src" ]; then
    [ -n "$url" ] || { echo "no url= in $pin and no DIR given"; exit 1; }
    case $url in https://*) ;; *) echo "the core's URL must be https://"; exit 1 ;; esac
    url=${url%/}
    for f in "$zip" HearthChatFFI.xcframework.zip; do
        echo "downloading $f from $url"
        curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 -o "$tmp/$f" "$url/$f"
    done
    src=$tmp
fi
[ -f "$src/$zip" ] || { echo "no $zip in $src"; exit 1; }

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
