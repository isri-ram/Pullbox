#!/bin/zsh
# ./build.sh        builds build/Pullbox.app
# ./build.sh test   builds and runs the engine tests
set -euo pipefail
cd "${0:A:h}"
LT=$(brew --prefix libtorrent-rasterbar); BOOST=$(brew --prefix boost); SSL=$(brew --prefix openssl@4)
mkdir -p build
# Must match how Homebrew built the library, so take its own flags.
CFLAGS=(${=$(sed -n 's/^Cflags: //p' $LT/lib/pkgconfig/libtorrent-rasterbar.pc)} -I$BOOST/include -I$SSL/include -mmacosx-version-min=27.0 -std=c++17 -fobjc-arc -O2 -Wall -Wno-deprecated-declarations -fstack-protector-strong -D_FORTIFY_SOURCE=2)
if [[ ${1:-} == test ]]; then
  clang++ $CFLAGS -DPB_TEST -c Sources/Engine.mm -o build/EngineT.o & a=$!
  clang++ $CFLAGS -DPB_TEST -c Tests/EngineTest.mm -o build/EngineTest.o & b=$!
  wait $a; wait $b
  clang++ -mmacosx-version-min=27.0 -framework Foundation build/EngineT.o build/EngineTest.o -L$LT/lib -ltorrent-rasterbar -o build/enginetest
  if [[ -n ${2:-} ]]; then exec build/enginetest live "$2" ${3:-}; fi  # ./build.sh test <magnet> [interface to lock to]
  # Each scenario has its own folder and ports, so they run side by side.
  pids=()
  for t in refuse plain lock tracker transfer magnet; do build/enginetest $t & pids+=($!); done
  bad=0; for p in $pids; do wait $p || bad=1; done
  (( bad )) && echo "ENGINE TESTS FAILED"; exit $bad
fi

APP=build/stage/Pullbox.app # swapped in only when everything worked
rm -rf $APP && mkdir -p $APP/Contents/{MacOS,Frameworks,Resources/Licenses} build/Pullbox.iconset
clang++ $CFLAGS -c Sources/Engine.mm -o build/Engine.o & a=$!
swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macosx27.0 -import-objc-header Sources/Engine.h -module-name Pullbox -wmo -c Sources/*.swift -o build/App.o & b=$!
if [[ ! -f build/Pullbox.icns || Icon.swift -nt build/Pullbox.icns ]]; then
  swiftc -parse-as-library Icon.swift Sources/Theme.swift -o build/icon
  for n in 16 32 128 256 512; do
    build/icon $n build/Pullbox.iconset/icon_${n}x$n.png; build/icon $((n*2)) build/Pullbox.iconset/icon_${n}x$n@2x.png
  done
  iconutil -c icns build/Pullbox.iconset -o build/Pullbox.icns
fi
wait $a; wait $b
swiftc -target arm64-apple-macosx27.0 build/App.o build/Engine.o -L$LT/lib -ltorrent-rasterbar -lc++ -framework SwiftUI -framework AppKit -framework UserNotifications -framework UniformTypeIdentifiers -Xlinker -dead_strip -o $APP/Contents/MacOS/Pullbox

# Carry the libraries inside the app so it does not depend on Homebrew.
for lib in $LT/lib/libtorrent-rasterbar.2.1.dylib $SSL/lib/libssl.4.dylib $SSL/lib/libcrypto.4.dylib; do
  install -m 644 $lib $APP/Contents/Frameworks/
done
for f in $APP/Contents/MacOS/Pullbox $APP/Contents/Frameworks/*.dylib; do
  [[ $f == *.dylib ]] && install_name_tool -id @rpath/${f:t} $f 2>/dev/null
  otool -L $f | awk 'NR>1 && /homebrew/ {print $1}' | while read dep; do install_name_tool -change $dep @executable_path/../Frameworks/${dep:t} $f 2>/dev/null; done
done
if otool -L $APP/Contents/MacOS/Pullbox $APP/Contents/Frameworks/*.dylib | grep '^\t' | grep homebrew; then echo "Still links to Homebrew"; exit 1; fi

cp Info.plist $APP/Contents/; cp build/Pullbox.icns $APP/Contents/Resources/
for p in $LT $SSL $BOOST; do for l in $p/(LICENSE|COPYING)*(N); do cp $l $APP/Contents/Resources/Licenses/${${p:t}}-${l:t}; done; done
codesign --force --sign - --options runtime $APP/Contents/Frameworks/*.dylib
codesign --force --sign - --options runtime --entitlements Pullbox.entitlements $APP
codesign --verify --deep --strict $APP
rm -rf build/Pullbox.app && mv $APP build/Pullbox.app
echo "Built build/Pullbox.app"
