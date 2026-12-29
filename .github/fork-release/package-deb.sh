#!/usr/bin/env bash
# Run from the repository root after pnpm run package:desktop:linux:x64:local.
set -euo pipefail
version=$(node -p 'require("./package.json").version')
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9]+([.-][A-Za-z0-9]+)*)?$ ]]
artifacts=$PWD/apps/desktop/.desktop-build/targets/linux-x64/unsigned-artifacts
image=$artifacts/deepseek-harness-$version-linux-x86_64-unsigned.AppImage
[[ -x $image ]] || { echo "Missing official build: $image" >&2; exit 1; }
name=deepseek-harness-$version-linux-amd64-unsigned.deb
stage=$(mktemp -d "$artifacts/.deb.XXXXXXXX")
trap '[[ $stage == "$artifacts"/.deb.???????? ]] && rm -rf -- "$stage"' EXIT
root=$stage/root
entry=deepseek-harness.desktop
launcher=/opt/deepseek-harness/Harness.AppImage
(cd "$stage" && "$image" --appimage-extract "$entry" >/dev/null)
desktop=$stage/squashfs-root/$entry
grep -Fxq "X-AppImage-Version=$version" "$desktop"
grep -Fxq 'Exec=AppRun %U' "$desktop"
install -Dm755 "$image" "$root$launcher"
install -Dm644 apps/desktop/resources/icon.png "$root/usr/share/pixmaps/deepseek-harness.png"
install -d "$root/usr/share/applications" "$root/DEBIAN"
sed "s|^Exec=AppRun %U$|Exec=$launcher %U|" "$desktop" > "$root/usr/share/applications/$entry"
chmod 644 "$root/usr/share/applications/$entry"
cat > "$root/DEBIAN/control" <<EOF
Package: deepseek-harness
Version: ${version/-/\~}-1
Architecture: amd64
Maintainer: gaboolic <3831173+gaboolic@users.noreply.github.com>
Installed-Size: $(du -sk "$root" | cut -f1)
Depends: libfuse2t64 | libfuse2, libgtk-3-0t64 | libgtk-3-0, libnss3, libgbm1, libasound2t64 | libasound2, util-linux, xdg-utils
Description: DeepSeek Harness desktop (unofficial AppImage wrapper)
EOF
# The AppImage payload is already compressed.
dpkg-deb --root-owner-group -Znone --build "$root" "$stage/$name"
dpkg-deb --fsys-tarfile "$stage/$name" | tar -xOf - ".$launcher" | cmp - "$image"
mv -- "$stage/$name" "$artifacts/$name"
(cd "$artifacts" && sha256sum "$name" > "$name.sha256")
printf 'Built %s/%s\n' "$artifacts" "$name"
