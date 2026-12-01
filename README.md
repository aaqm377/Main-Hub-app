# Main Hub for macOS

This checkout contains the native Main Hub app and its Python bridge. It uses
the sibling experiments checkout for run records, pipeline code, and the locked
Pixi hub environment.

See the [portable setup README](docs/portable-setup/README.md) to reproduce
the app, organize a new workspace, and adapt it to an existing data system.

```text
dunlop_lab_personal/
├── experiments/
└── main-hub/
```

## Build and open

Use Apple Silicon macOS 14 or later with the Xcode command-line tools. Install
the hub environment from the experiments checkout, then build the app here.

```sh
cd ../experiments
pixi install -e hub --locked
cd ../main-hub
bash build.sh
open ".build/Main Hub.app"
```

Choose the experiments checkout with **Open Workspace** when opening the app
for the first time. Select the folder containing `experiment_data/` and the
Pixi environment. The app remembers the selected workspace.

## Library Hub

Open **Library Hub** from Home or the sidebar. **Import Workbook** reads the
freezer workbook's catalog tabs and previews the merge. The library retains
local edits across imports and stores them in
`experiments/.main_hub_library/library.sqlite3`.

- **Details** shows the workbook fields and source row. **New Record** and
  **Actions → Edit Record** add or update entries.
- **Roadmap** offers three clickable flowcharts for each record. **Stage
  columns** groups the lineage by experimental stage. **Focus view** shows
  direct upstream and downstream links. **Branch lanes** shows the paths
  that converge on or diverge from the current record. Click a node to open
  its record and use **Back** to retrace your path. The app remembers your
  layout choice. **Related records** links to projects, colony PCRs, and
  freezer stocks. **Actions → Link Record** adds a relationship.
- **SVG** opens the original indexed diagram for linked plasmids or
  assemblies. **Unresolved links only** filters for references that need
  review.
- **Actions → Copy Excel Row** copies one tab-delimited row in the target
  sheet's column order. **Export Record as CSV** and **Export Catalog Sheet
  as CSV** include headers. Use the displayed worksheet name to paste or
  import the values manually.

## Test

```sh
bash test.sh
```

Set `MAIN_HUB_EXPERIMENTS` to the experiments checkout path if the projects are
in different folders. The tests use temporary workspaces and the shared
experiment services.

## Versioning

Set `CFBundleShortVersionString` in `Info.plist` for each released app update.
Bump the patch for fixes or polish, the minor version for new compatible
functionality, and the major version for breaking changes. Add the change to
the [Main Hub release ledger](https://github.com/aaqm377/experiments/blob/main/docs/engineering/main-hub-versions.md).

`build.sh` stamps each packaged bundle with the next build number. Main Hub
and Main Hub Check share the counter under
`~/Library/Application Support/Main Hub Build`. `CFBundleVersion` in the
source plist sets the minimum for the counter. Build-only revisions use the
same release version.

The `main-hub` branch of the experiments remote publishes this checkout. The
`main` branch publishes the experiment pipelines and the Marimo notebook.
