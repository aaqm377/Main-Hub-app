# Recreate and adapt Main Hub

Main Hub is a macOS workspace for setting up experimental runs, processing
measurements, reviewing figures, writing research records, and managing a
personal inventory. Use this guide to start with the existing app or to brief
an implementation agent. Begin with one representative run and one inventory
sample from the new user.

## App capabilities

| Hub | Capabilities to carry forward |
| --- | --- |
| **Experiment Hub** | Create, clone, or edit a run. Plan conditions, lay out plates, build and validate the pipeline configuration, preview the setup, and run or resume processing. |
| **Run Hub** | Browse plate layouts, workbooks, plots, logs, and reports. Edit and save plot iterations, export SVGs, and curate figures into a run's research record. Support configured analysis and curve-fit results where available. |
| **Study Hub** | Browse family dossiers, curated study notes, and versioned syntheses. Follow their links back to the contributing runs and evidence. |
| **Plasmid Hub** | Browse indexed maps and related records. Open supplied GenBank files in the sequence and annotation viewer where available. |
| **Library Hub** | Browse, import, edit, link, and export catalog records. Provide lineage views, optional reviewed spreadsheet sync, and the existing PCR, TD-PCR, DpnI, Gibson, Golden Gate, master-mix, and Tₘ tools. |

Use the same navigation, plot and evidence workflows, tool inputs, and
calculation checks as the reference app. Configure the new user's paths,
instrument exports, inventory identifiers, defaults, and source documents
through a workspace mapping. Start with the standard controls and refine
labels or defaults in response to concrete feedback from the user.

## Get a buildable starting point

The native reference uses SwiftUI on Apple Silicon macOS 14 or later, Xcode
command-line tools, and Pixi. The app and shared Python services live in sibling
checkouts of the same repository. The installed app can include newer local
work than the published native branch. Check the version log and get a
buildable source snapshot that covers the capabilities you plan to reproduce.
[Main Hub version log](https://github.com/aaqm377/experiments/blob/main/docs/engineering/main-hub-versions.md)

Run these commands from a project directory with access to the reference
repository.

```sh
git clone --single-branch --branch main https://github.com/aaqm377/experiments.git experiments
git clone --single-branch --branch main-hub https://github.com/aaqm377/experiments.git main-hub

cd experiments
pixi install -e hub --locked

cd ../main-hub
bash test.sh
bash build.sh
```

Open the app path printed by the build. Use **Open Workspace** to select the
`experiments` directory, or a prepared user workspace with the same runtime
layout. The native bridge resolves the interpreter at
`.pixi/envs/hub/bin/python` inside the selected workspace and loads its shared
Python services from `functions/`. Record the two source revisions and the
app build number before adapting the workspace.

For an implementation agent with a source archive, identify the equivalents of
`MainHub.swift`, `WorkspaceNavigation.swift`, `plot_engine.py`, and
`functions/main_hub/` first. The SwiftUI views use typed JSON requests and
replies to call the Python services. Extend the import and discovery services
for new data layouts, then exercise the existing views against those services.
If a complete source snapshot is unavailable, first get one workflow working
end to end. Open a workspace, display one normalized run, render one result,
and read one catalog record. Use the capabilities table to plan the next work.

## Get the user's current system

Ask for a directory listing and small representative samples. A redacted or
synthetic sample should retain filename patterns, column names, types, units, and
relationships. Ask the user to identify the copy they currently edit and to
show how they find an earlier run, start a repeat, and read a result.

| Area | What to collect |
| --- | --- |
| Runs | One new and one historical folder, the run naming convention, date format, family and replicate identifiers, and how multiple reads of the same run are named. |
| Measurements | A representative instrument export, the plate or sample format, file and sheet roles, and how wells, readouts, units, and time are identified. Include one multi-source run if the user relies on it. |
| Setup and output | A condition plan or plate map, the processing steps in order, an expected finalized table, a figure, and any preferred plot defaults. |
| Research notes | A run note, where figures are stored, one family summary, and which note is authoritative when multiple copies describe the same experiment. |
| Inventory and protocols | The workbook tabs or database export, column headers, stable IDs, link fields, and the user's approved protocol tables with formula and input-cell conventions. |
| Storage and sharing | The local source root, which folders Main Hub can write to, where outputs should land, and any optional sync destination the user wants to enable. |

Save the agreed mapping in the user's private workspace. This YAML is an
onboarding worksheet for the agent or adapter to implement. In the current
app, **Open Workspace** selects the resulting folder in the layout below.

```yaml
profile_version: 1
source_root: ./existing-data
workspace_root: ./experiments
runs:
  - source_directory: runs/2026-01-18-screen-repeat-2
    run_id: "260118_plate-screen_r2"
    family_id: plate-screen
    replicate: 2
    raw_sources:
      - path: readings/export.xlsx
        role: time_series
    plate_source: layout.xlsx
    note_source: notes.md
library:
  workbook: inventory/catalog.xlsx
  sheets:
    - source: Fragment inventory
      target: PCR Catalog
      columns:
        Sample ID: Fragment Code
        Fragment no.: Fragment Number
        Size bp: Expected Length
        Stock ng/uL: Final Concentration (ng/µL)
documentation:
  family_notes: notes/families
protocol_tables: protocols/reaction-tables.xlsx
plasmid_index: maps/index.html
```

Resolve run source files relative to `source_directory`, and resolve source
directories and the other source paths relative to `source_root`. Resolve
the two roots relative to the profile file. The documentation, protocol,
and map sources are optional. Start with explicit run mappings. Introduce
a naming rule after examples show that it preserves dates, families,
replicates, and suffixes.

## Prepare the user's workspace

Keep original measurements and notes in their existing source location. Use a
working copy or a repeatable importer to populate Main Hub's canonical layout.
Record the original file or sheet and row for imported records, retain source
identifiers as aliases when mapping them, and make ambiguous matches visible
in the import review.

```text
experiments/                         # select this with Open Workspace
├── .pixi/envs/hub/
├── functions/
├── master_main.py
├── experiment_data/
│   └── 260118_plate-screen_r2/
│       ├── raw_data/
│       ├── template.xlsx
│       ├── plate_setup.xlsx
│       ├── gen_template_info.yaml
│       ├── master_config.yaml
│       ├── plate_layout.csv
│       ├── 260118_plate-screen_r2.md
│       ├── evidence/
│       │   └── manifest.yaml
│       └── results/
├── docs/experiments/
│   ├── families/
│   ├── studies/
│   └── syntheses/
└── .main_hub_library/
    └── library.sqlite3              # created and managed by Library Hub
```

Keep raw data, generated results, local notes, inventory files, and the profile
in the user's local storage and backups. Use synthetic fixtures and reusable
templates for version-controlled examples. Review portable HTML reports and
workbook exports before sharing them because they can include tabular source
data. Configure an optional cloud connection through the user's chosen
account and existing secure credential storage.

### Set up and process a run

1. In **Experiment Hub → Set up**, start a new run, clone a run with the same
   layout, or edit an existing setup. Use `YYMMDD_<family>_r<replicate>`,
   with an optional suffix such as `_snapshot` when multiple files describe
   related physical runs. The run folder and its Markdown filename use the
   same ID.
2. In **Conditions**, record the planned comparisons, controls, and conditions.
   In **Plate layout**, assign wells, confirm plate dimensions and well order,
   and check labels against the source file. The plate workbook supplies the
   editable layout. The generated CSV and plate summary are derived from it.
3. In **Configuration**, select the import module, transform module, optional
   ordered analysis scripts, and plotting module. Let the app build
   `master_config.yaml` from its module templates. Verify the raw filenames
   or source declarations, readout units, and any normalization before saving.
4. In **Review & save**, preview the workbook and confirm the run path.
   Place the original export or a faithful copy under `raw_data/`. Keep the
   configured source name and role explicit for multisource imports.
5. Use **Process** to run import, transformation, optional analysis, plotting,
   and reporting. In **Run Hub**, review `results/final_data.xlsx`, the plot
   indexes under `results/svg/`, and `results/experiment_hub.html` when
   reporting is enabled. Look for `results/analysis.xlsx` when the configured
   analysis stage exports tables. Compare one known well or sample against
   the source. Clone the validated setup for repeat runs and check the new
   raw files.

The run configuration uses `data_file`, `data_import`, `df_transform`,
`data_analysis`, `plotting`, and `reporting`. Import, transform, and plotting
blocks name a module in `file` and put its options under `params`, including
`module_type` where required. Analysis uses `enabled` and an ordered
`scripts` list. Generate each module's parameters from the matching YAML in
`functions/` and validate the complete configuration in the setup view.

Use these commands from the experiments workspace to process and validate
the example run.

```sh
pixi run -e core --locked pipeline -- --folder 260118_plate-screen_r2
pixi run -e core --locked records -- experiment_data/260118_plate-screen_r2
```

For the layout generator, workflow checks, and artifact contracts, consult the
[template guide](https://github.com/aaqm377/experiments/blob/main/docs/engineering/gen-template.md),
[data-processing SOP](https://github.com/aaqm377/experiments/blob/main/docs/sops/data-processing.md),
and [reporting guide](https://github.com/aaqm377/experiments/blob/main/docs/engineering/reporting.md).

### Write records and organize studies

Let setup generate the run-local Markdown note and evidence manifest. Keep its
YAML identity, including experiment ID, family, date, replicate, local run, and
canonical run. Related run notes can share an experiment ID. The canonical
note is the editable record and mirrors link back to it.

The top heading matches the title in the frontmatter. Keep the required H2
sections in this order, and write `_Not recorded._` where the user has no
source information.

```markdown
## Study intent
## Hypothesis
## Alternative hypotheses
## Goal
## Rationale
## Sources
## Success criteria
## Protocols
## Protocol deviations
## Plate setup
## Results
## Conclusions
## Limitations
## Knowledge gaps
## Decisions
## Next experiments
## Ideas
## Notes
## Provenance
```

Use headings like `### H01 — Short hypothesis title` with the template's exact
bold field labels and a status. Use `O01` for an observation, `C01` for a
conclusion, and `F01` for a registered figure. For example, keep a measured
difference in an observation and the interpretation in a conclusion linked
to its reviewed figure. Give new entries unused IDs and retain IDs that other
entries already cite.

This example belongs under `## Hypothesis` in the generated note.

```markdown
### H01 — The second setting increases detector response

- **Statement:** The second instrument setting raises the recorded signal.
- **Prediction:** The same reference sample gives a larger reading at the second setting.
- **Weakening result:** The difference falls within the instrument's repeatability range.
- **Status:** proposed
```

Use **Experiment record** to curate an eligible SVG or saved plot iteration.
The app saves a run-local SVG snapshot and records its source and fingerprint
in the evidence manifest. Add the caption and link the resulting figure ID to
the conclusion through the evidence picker.

Place family source dossiers under `docs/experiments/families/`, editable study
notes under `docs/experiments/studies/`, and versioned synthesis snapshots under
`docs/experiments/syntheses/<scope-id>/`. Each versioned snapshot identifies its
scope, version, contributing families and runs, and generation date. Keep
source links from family-level claims back to the run notes and supporting
figures. [Run record specification](https://github.com/aaqm377/experiments/blob/main/docs/engineering/experiment-records.md)
· [Entry examples](https://github.com/aaqm377/experiments/blob/main/docs/references/experiment-record-entry-guide.md)
· [Study Hub guide](https://github.com/aaqm377/experiments/blob/main/docs/engineering/main-hub.md#study-hub)

### Import the personal inventory

Use **Library Hub → Import Workbook** with a mapped workbook or adapter.
The stock importer recognizes catalog tabs such as **Oligo-Primers Catalog**,
**PCR Catalog**, **Assembly Catalog**, **-80C Strain Catalog**,
**Colony PCR catalog**, and **Project Catalog**. Map each user's equivalents
to the same record type and typed fields. Include the ID column in the first
row of each tab and preserve the user's source coordinates in import review.

The reference catalog validates lab-specific ID patterns. For a different
naming system, adapt ID validation and relationship resolution together.
Preserve unique IDs across imports and explicitly resolve duplicate or
ambiguous references. Check that an assembly can open its linked fragments
and that a fragment can open its linked primers. If the user has maps, point
the plasmid discovery service at their index and match entries by record ID.
Open the workbook review before applying changes and export a sample to
verify column order, dates, and units. [Reference catalog schema](../../library_catalog.py)
· [Plasmid discovery service](https://github.com/aaqm377/experiments/blob/main/functions/main_hub/plasmid_browser.py)

Keep reaction worksheet formulas, workbook notes, field units, and editable
input markers together when configuring the tools. Compare a few calculated
outputs with the user's reference workbook. Verify that a fragment dropdown
loads the intended record and that a PCR settings save targets the selected
fragment during a test in the working copy.

## Work with the user in small steps

1. **Review the mapping.** Show the proposed destination for one run, one
   note, and one inventory row. Ask about any unclear file roles, IDs, units,
   or source-of-truth choices. Record the user's decisions in the profile.
2. **Show a working sample.** Open the normalized workspace, walk through
   one run from setup to result review, and have the user find the matching
   note and figure. Include one inventory import preview and a linked-record
   lookup.
3. **Apply feedback to the mapping or defaults.** If a run is missed, adjust
   discovery and test another source example. If a field is hard to find,
   adjust the label or form layout and ask the user to repeat the task.
   Describe each change and verify the original reference workflow as well.
4. **Check repeat use.** Clone the sample run, run the selected stages,
   reopen a saved plot iteration, validate the record, and repeat the
   inventory import. Confirm stable IDs and links, predictable output paths,
   and that existing user edits carry forward.
5. **Expand the import after review.** Show the expected additions,
   updates, skipped rows, and unresolved references. Apply a larger import
   after the user has reviewed the mapping. Record the working source
   revisions and the resulting app build in the version log.

### Starter instruction for an agent

> Use this README and the available Main Hub source to set up a workspace for
> me. Start by asking for one representative run, its note, and a few inventory
> rows. Show me how you would map them into the standard format. Build and
> test one complete workflow in a working copy, then revise it from my
> feedback. Keep the same hub workflows and general tools as you adapt my
> paths, identifiers, units, and defaults.
