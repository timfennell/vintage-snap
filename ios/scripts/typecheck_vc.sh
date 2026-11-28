#!/bin/zsh
# Typecheck the vendored VC sources with the Command Line Tools alone (no Xcode),
# against macOS: they are platform-neutral (Foundation + simd).
set -e
cd "$(dirname "$0")/.."
TMP=${TMPDIR:-/tmp}/vs_typecheck; mkdir -p $TMP
INC=/Library/Developer/CommandLineTools/usr/include/swift
VFS=()
if [[ -f $INC/module.modulemap && -f $INC/bridging.modulemap ]]; then
    : > $TMP/empty.modulemap
    print -r -- "{ \"version\": 0, \"case-sensitive\": \"false\", \"roots\": [ { \"name\": \"$INC\", \"type\": \"directory\", \"contents\": [ { \"name\": \"module.modulemap\", \"type\": \"file\", \"external-contents\": \"$TMP/empty.modulemap\" } ] } ] }" > $TMP/vfs.yaml
    VFS=(-vfsoverlay $TMP/vfs.yaml -Xcc -ivfsoverlay -Xcc $TMP/vfs.yaml)
fi
swiftc "${VFS[@]}" -parse-as-library -typecheck VintageSnap/VC/*.swift VintageSnap/Optics/*.swift
echo "VC sources typecheck"
