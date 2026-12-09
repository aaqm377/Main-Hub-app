#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="${1:-$source_dir/.build}"
app="$build_dir/Main Hub.app"

# Install the default build on the local volume so iCloud cannot add
# Finder metadata to its signed resources.
if (( $# == 0 )); then
    source "$source_dir/build-signing.sh"
    signing_identity="$(main_hub_signing_identity)"
    scratch="$(mktemp -d /private/tmp/main-hub-build.XXXXXX)"
    trap 'rm -rf -- "$scratch"' EXIT
    app="$scratch/Main Hub.app"
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -parse-as-library -module-cache-path "$build_dir/swift-cache" \
    -target arm64-apple-macosx14.0 "$source_dir/MainHub.swift" "$source_dir/HubChrome.swift" "$source_dir/WorkspaceNavigation.swift" "$source_dir/Catalogs.swift" "$source_dir/Setup.swift" "$source_dir/SetupStrainTable.swift" "$source_dir/ConditionPlanTable.swift" "$source_dir/PlateGrid.swift" "$source_dir/Processing.swift" "$source_dir/Results.swift" "$source_dir/PlotGallery.swift" "$source_dir/PlotConditionAppearance.swift" "$source_dir/ExperimentRecord.swift" "$source_dir/ConditionUsage.swift" "$source_dir/ExperimentRecordCompletion.swift" "$source_dir/VisualPreviews.swift" "$source_dir/AlphaFoldViewer.swift" "$source_dir/LibraryWorkspace.swift" "$source_dir/LibraryRoadmap.swift" "$source_dir/LibrarySheets.swift" "$source_dir/LibrarySyncSheet.swift" "$source_dir/LibraryTable.swift" "$source_dir/PrimerTmCalculator.swift" "$source_dir/ReactionTools.swift" "$source_dir/GenBankCoordinates.swift" "$source_dir/GenBankSequencePane.swift" "$source_dir/GenBankViewer.swift" "$source_dir/GenBankMap.swift" "$source_dir/GenBankCircularMap.swift" "$source_dir/GenBankRestrictionList.swift" "$source_dir/GenBankRestrictionTrack.swift" -o "$app/Contents/MacOS/MainHub"
cp "$source_dir/plot_engine.py" "$source_dir/setup_engine.py" "$source_dir/setup_strains.py" "$source_dir/processing_engine.py" "$source_dir/results_engine.py" "$source_dir/record_engine.py" "$source_dir/condition_usage.py" "$source_dir/markdown_preview.py" "$source_dir/library_catalog.py" "$source_dir/library_field_types.py" "$source_dir/library_engine.py" "$source_dir/library_workbook.py" "$source_dir/library_google.py" "$source_dir/library_sync.py" "$source_dir/primer_tm.py" "$source_dir/reaction_tools.py" "$source_dir/reaction_tables.json" "$source_dir/genbank_viewer.py" "$source_dir/alphafold_results.py" "$app/Contents/Resources/"
cp -R "$source_dir/assets/alphafold" "$app/Contents/Resources/"
python3 "$source_dir/build_version.py" "$source_dir/Info.plist" "$app/Contents/Info.plist"
cp "$source_dir/assets/MainHub.icns" "$app/Contents/Resources/AppIcon.icns"

if (( $# == 0 )); then
    installed="$HOME/Applications/Main Hub.app"
    shortcut="$build_dir/Main Hub.app"
    codesign --force --sign "$signing_identity" "$app"
    codesign --verify --strict "$app"
    mkdir -p "$HOME/Applications"
    ditto --norsrc --noextattr "$app" "$installed"
    codesign --verify --strict "$installed"
    if [[ -e "$shortcut" && ! -L "$shortcut" ]]; then
        backup="$(mktemp -d /private/tmp/main-hub-previous-build.XXXXXX)"
        mv "$shortcut" "$backup/Main Hub.app"
        printf 'Previous build saved at %s\n' "$backup/Main Hub.app" >&2
    fi
    ln -sfn "$installed" "$shortcut"
    app="$installed"
fi

printf '%s\n' "$app"
