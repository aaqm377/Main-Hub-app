#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="${1:-$source_dir/.build}"
app="$build_dir/Main Hub.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -parse-as-library -module-cache-path "$build_dir/swift-cache" \
    -target arm64-apple-macosx14.0 "$source_dir/MainHub.swift" "$source_dir/HubChrome.swift" "$source_dir/WorkspaceNavigation.swift" "$source_dir/Catalogs.swift" "$source_dir/Setup.swift" "$source_dir/PlateGrid.swift" "$source_dir/Processing.swift" "$source_dir/Results.swift" "$source_dir/ExperimentRecord.swift" "$source_dir/VisualPreviews.swift" "$source_dir/LibraryWorkspace.swift" "$source_dir/LibraryRoadmap.swift" "$source_dir/LibrarySheets.swift" -o "$app/Contents/MacOS/MainHub"
cp "$source_dir/plot_engine.py" "$source_dir/setup_engine.py" "$source_dir/processing_engine.py" "$source_dir/results_engine.py" "$source_dir/record_engine.py" "$source_dir/markdown_preview.py" "$source_dir/library_catalog.py" "$source_dir/library_engine.py" "$app/Contents/Resources/"
python3 "$source_dir/build_version.py" "$source_dir/Info.plist" "$app/Contents/Info.plist"
printf '%s\n' "$app"
