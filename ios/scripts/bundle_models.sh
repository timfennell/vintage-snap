#!/bin/zsh
# Xcode build phase: compiles the Core ML depth models into the app's Models folder, so a phone
# build (Xcode run or the .ipa) has them. They live on Mike 1, not in the repo (50-75 MB each);
# when the folder isn't there the build goes on without them (the Mac reads them from Mike 1).
SRC="${VS_MODELS_SRC:-/Volumes/Mike 1/relens_models/coreml}"
[[ "$PLATFORM_NAME" == "iphoneos" ]] || exit 0
[[ -d "$SRC" ]] || { echo "warning: no depth models at $SRC: the app will have none"; exit 0; }
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Models"
mkdir -p "$DEST"
CACHE="${DERIVED_FILE_DIR}/models"
mkdir -p "$CACHE"
for name in DepthAnythingV2Small_770x1036 DepthAnythingV2Small_168x224 Metric3Dv2Small_portrait Metric3Dv2Small_landscape RealESRGANGeneralX4v3_216; do
    pkg="$SRC/$name.mlpackage"
    [[ -d "$pkg" ]] || { echo "warning: missing $pkg"; continue; }
    if [[ ! -d "$CACHE/$name.mlmodelc" || "$pkg" -nt "$CACHE/$name.mlmodelc" ]]; then
        rm -rf "$CACHE/$name.mlmodelc"
        xcrun coremlcompiler compile "$pkg" "$CACHE" >/dev/null || { echo "error: compiling $name"; exit 1; }
    fi
    rm -rf "$DEST/$name.mlmodelc"
    cp -R "$CACHE/$name.mlmodelc" "$DEST/"
done
echo "bundled depth and upres models into $DEST"
