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

Clone the app with `git clone https://github.com/aaqm377/Main-Hub-app.git main-hub`.
Place it beside your Experiments checkout.

Use Apple Silicon macOS 14 or later with the Xcode command-line tools. Install
the hub environment from the experiments checkout, then build the app here.

```sh
cd ../experiments
pixi install -e hub --locked
cd ../main-hub
bash build.sh
open "$HOME/Applications/Main Hub.app"
```

The default build installs a signed app in your local Applications folder.
`.build/Main Hub.app` points to that copy.

Both Main Hub builds use a saved signing identity when configured:

```sh
defaults write org.dunloplab.mainhub.build SigningIdentity -string '<certificate SHA-1>'
```

Set `MAIN_HUB_SIGNING_IDENTITY` to override that choice for one build.
Without a saved identity, the scripts look for a single Apple Development
identity with `security find-identity -v -p codesigning`. That command lists
file-based keychains. Set a saved identity explicitly if your certificate
lives in the data protection keychain. With no configured or discovered
identity, the builds use ad hoc signing.

To keep folder permissions across rebuilds, sign with the same identity and
approve folder access for each app after switching to certificate signing.

Choose the experiments checkout with **Open Workspace** when opening the app
for the first time. Select the folder containing `experiment_data/` and the
Pixi environment. The app remembers the selected workspace.

Use the chevrons in the left sidebar to expand each hub's pages. Clicking a
hub's name returns to its last page. The toolbar's **Back** and **Forward**
buttons retrace your visits through hubs, pages, and linked records. The
keyboard shortcuts are **⌘[** and **⌘]**. Library Hub has **Records**, **Protocols**,
and **Tools**. Tools includes both PCR master mixes, DpnI Mix, DpnI Digest,
PCR, TD-PCR, Gibson Assembly, Golden Gate Assembly, the Tₘ Calculator, and
AlphaFold Viewer.

In **Library Hub → Tools → AlphaFold Viewer**, choose your results folder or
open an AlphaFold Server ZIP directly. The Results menu lists ZIPs in the
selected folder. Switch model ranks, color the 3D structure by confidence or
chain, and click or drag on the predicted aligned error plot to highlight both
sets of positions in the model. Drag across a chain track beneath the plot to
select residues or molecules. Hold Control while selecting to add a region.
Each region uses the same color in the chain tracks, PAE plot, and 3D model.
**Job Inputs** shows the submitted molecules
and seeds. Use **Files** to reveal the original archive or export the selected
mmCIF. Viewing works offline.

The reaction tools use tables from `reaction_tables.xlsx`. Yellow inputs
recalculate the table as you edit them. Assembly tools start with one insert
and support up to eight. Select a fragment number to load its expected length
and final concentration. Workbook presets use the Library to fill missing
measurements. Edit the insert-to-backbone ratio to calculate its DNA amount,
or enter the amount directly. The **Reaction volumes** panel above the
fragment table shows each reagent's per-reaction and batch volumes side by
side. Volumes display two decimal places and totals use the full calculation
precision. Workbook notes appear below the table.

PCR and TD-PCR can load an existing fragment and search Library oligos for
both primers. **Calculate Tₘ** applies the calculator's standard-run
temperature. Enter an expected length to calculate extension time at the
workbook's rate. Calculated and manually entered extension times round up to
whole seconds. TD-PCR adjusts its
starting temperature and cycle count to reach the terminal temperature in
1 °C steps, with a 70 °C maximum and up to 15 cycles including the start and
terminal cycles. **Update Fragment Settings** saves temperature and extension
time to the selected record. For TD-PCR, the stored temperature is the
terminal temperature plus 5 °C and the stored duration is the final-phase
extension.

In **Library Hub → Tools → Tₘ Calculator**, choose a PCR Fragment to load its
linked primers' annealing sequences and recorded polymerase. You can also
search by oligo ID above each primer field and select a match to load its
annealing portion, or enter the sequence directly. The calculator reports each
primer's melting temperature and GC percentage alongside the model's pair
annealing temperature. The saved Fragment temperature is the setting used for
the run. The lab rules use displayed temperatures to exclude pairs with a
primer Tₘ gap above 5 °C and suggest 72 °C for 2-step PCR when an eligible
pair's model temperature is above 69 °C. A primer with more than 60% GC
triggers a high-GC buffer recommendation. The editable primer concentration starts at
0.5 µM per primer. The Phusion/Phire profile uses the website's 50 mM salt
setting and the Taq profile uses fixed concentration terms. The three profiles
follow the public [Thermo Fisher calculator](https://www.thermofisher.com/us/en/home/brands/thermo-scientific/molecular-biology/molecular-biology-learning-center/molecular-biology-resource-library/thermo-scientific-web-tools/tm-calculator.html)
and its [v4 calculation code](https://www.thermofisher.com/content/dam/LifeTech/global/life-sciences/Tools-JS/tm_calc/v4/seqanalyzer.js).

For an eligible pair linked to two saved oligos, **Create Fragment…** opens an
inline draft. Review the PCR buffer and enter the template and expected length
in base pairs. The extension time updates as you type. Saving assigns the next
`fAQM` ID and fills the linked primer IDs, their cut sites, the suggested run
temperature, and the PCR type note.

## Experiment Hub

In **Set up → Conditions**, click a cell and start typing. **Tab** and
**Shift-Tab** move across cells, and **Enter** moves down in the same column.
**Shift-click** selects a range. Paste repeats the copied cells to fill a
larger selection. **Del** (forward Delete, or **Fn-Delete**) and
**Shift-Backspace** clear selected cells. **Backspace** edits text inside a
cell. Use the
**Undo** and **Redo** buttons or **⌘Z** and **⌘Y**. **Save Condition Plan** makes
the table available for reference in **Plate layout**, where **Selection**,
**Control**, and **Reference** use the original setup dropdown choices.

Under **Plate layout → Well Values → Preset**, choose **MG1655 WT** and apply
it to the selected wells. This sets the negative control and fold reference,
clears both parameter names, values, and units, and keeps each well's replicate.

In **Strain associations**, choose a **Host** for each condition and reporter
pair. The dropdown includes the Library host choices and hosts recorded on
strain entries. A saved host appears in **Experiment Record → Conditions**
even while the strain match is pending. Choose the condition and reporter
plasmids to verify the strain. **Verify** finds Library strains with
that host and the complete set of selected plasmids. Select the correct strain
by ID and freezer location. **Choose Strain…** searches the Library and links
the selected strain directly. Use **Add Plasmid…** for a reviewed external
plasmid or **Create Strain…** to register an unsaved strain when there is no
match. Save the setup to record the strain links.
The same matcher is available when editing or cloning a saved setup. Reviewed
links carry over for unchanged wells unless you choose a new match for the
condition and reporter pair.

## Run Hub

Open **Experiment Record → Conditions** to inspect the selected run's
condition groups, hosts, strains, plasmids, treatments, and replicate wells.
Strain and plasmid IDs open their Library records. In **Library Hub →
Records → Strains**, the **Experiments** tab lists confirmed uses of the
selected strain. Use **Search experimental conditions** to filter the rows by
run name, condition, reporter, parameters such as `660nm`, or plate and wells.
Click a condition to open and highlight it on its physical run, including
companion runs that share a Markdown record.
For a condition that needs review, choose **Match Strain…**, verify the match,
and use **Save Match** to update that condition group. If Plate Setup changed
outside Main Hub, review and save the current layout before matching.

Open **Run Hub → Record Completion** to find gaps in canonical run Markdown.
**Needs information** shows runs that have curated figures and still have
fields or sections to fill. Choose **Fill In…** to jump to the relevant
section or entry, then review the Markdown diff before saving. **No figures
yet** is a separate queue with a shortcut to the curated-evidence editor.
Companion runs share one canonical record.

Choose **Strain associations to review** in **Show** to find unconfirmed
condition-to-strain links. Use **Plate layout run** when more than one run
sharing the record has associations to review.

In **Run Hub → Plots**, select a run, a plot, and a version to view the
generated figure or a saved iteration. **Edit Plot** opens the selected
version when it can be edited. In the plot editor, select a palette under
**Appearance → Use Gradient**. **Invert Gradient** swaps the low- and
high-value colors. Use **Apply Gradient** to replace custom colors for the
displayed conditions.

Use **Appearance → Individual Condition Appearance** to edit the main color,
line style, marker, and standard-error color where supported. The menu lists
only included conditions. The **Edit Appearance** button beside an included
condition under **Conditions** opens the same inspector.

## Plasmid records and Sequence Viewer

Open **Library Hub → Records → Plasmids** and choose a record. **SVG** shows
its indexed diagram and **GenBank** opens its sequence. For a new local file,
save a plasmid record, open its **GenBank** tab, and choose **Attach GenBank
File…**. Main Hub links to the selected `.gb`, `.gbk`, or `.genbank` file at its
current location.

Circular maps use a numbered base-pair ring, strand-aware feature
arrows, and clickable labels. Use **Primer labels** to show or hide primer
names, or open **Annotation list** to search by name. Drag the circular map
or scroll the mouse wheel over it to rotate it. Hold **⌘** while scrolling
to zoom in or out around the base at twelve o’clock. **Fit** shows the whole circle at the current rotation. Click the
ruler to select a base. **Sequence** and **Split** show the
template and reverse-complement strands. Forward primers appear above the
template, reverse primers below the reverse complement, and sequence features
under both. A primer's recorded 5′ overhang aligns with the adjacent sequence.
Matching bases are solid orange and mismatches are hatched orange.
The **Primers** tab also lists primers related through PCR Fragment records.

Select an annotation in the map, sequence, or feature list to select its base
range. For an annotation with multiple segments, the selection spans all
segments and any intervening bases. Circular records use the shortest arc
that contains all segments.

Drag over the sequence or enter a start and end to select a region and see its
GC content. Drag either selection handle in either direction. On a circular
record the handle keeps its role as start or end when it passes the other
handle. Press **⌘I** to select the bases outside the current range, from
the base after End through the base before Start. Inverting the entire
plasmid clears the selection. Right-click the selection to copy its DNA
sequence or reverse complement. **Annotate**
saves the selected region with a name and a direction. Directional annotations
have an arrowhead at the 3′ end. **Translate** shows the selected strand and
reading frame using the standard genetic code. Its annotation button saves the
complete translated codons. **Sequence** shows the amino acid letters aligned
to their codons, and **Features** shows the protein sequence. Right-click an
annotation to copy its DNA or available translation, rename it, or delete it.
Annotations and edits are stored in the workspace Library database. The
original GenBank file is preserved. On circular records,
**Region → Set Origin to Selection Start** rotates the map and sequence within
the viewer. **Reset Origin** restores the original coordinates.

**Restriction Sites** uses Biopython's enzyme catalog to find recognition
motifs, including sites that cross the origin of circular records. Search by
enzyme or motif and filter by site count. Expand an enzyme to see its matches
and predicted cut coordinates, or jump to a match in Sequence or Map.
Turn on **Annotate Sequence** for an enzyme to draw all its known cut
positions on both strands in **Sequence** and **Split**. The steps between
the two cuts show sticky ends. A straight line marks blunt cuts. The
circular map places these enzymes along its coordinate ring. Use
**Sequence display options → Restriction cuts** to hide or restore the
selected enzymes together.

## Library Hub

Open **Library Hub** from Home or the sidebar. **Export Workbook…** saves the
current Library records in a new `.xlsx` using the freezer workbook's tabs,
columns, and formatting. The export contains values for copying into the
matching columns in Drive. **Import Workbook** reads the
freezer workbook's catalog tabs and previews the merge. The library retains
local edits across imports and stores them in
`experiments/.main_hub_library/library.sqlite3`.

- **Sync…** reviews changes in both directions against the Freezer Strain List
  in Google Sheets. Records match by ID. Blank fields are filled from the other
  copy, and **Apply Sync** uses your choices for any conflicting fields. Rows
  deleted using **Edit Table** stay excluded from this Main Hub workspace during sync. Google
  formulas stay in the sheet and their results appear in Main Hub. A
  **Plasmids** tab is created if there are standalone plasmid records to sync.
  Set up a Google Cloud project with the Sheets API enabled, create a Desktop
  OAuth client, and download its JSON. Select it in **Connect Google…**, then
  sign in with an account that can edit the freezer sheet. If your OAuth app
  uses Testing status, include that account under **Test users**. Main Hub
  stores the connection in macOS Keychain.
  [Google OAuth setup](https://developers.google.com/workspace/guides/create-credentials)
- **New Record** opens a draft row at the top of the category table. From
  **All**, choose a category in the **New Record** menu. Fill in the row and
  choose **Save… → Add Record** to add it. **Details** shows the workbook
  fields and source row. **Actions → Edit Record** updates an existing entry.
- Use the category tabs and the **List / Table** switch to browse records.
  **All** groups records into expandable tables, each with its own columns.
  Tables keep the workbook's column and row order and include any additional
  Library Hub fields. Rows grow to fit wrapped text and line breaks.
  Plasmid records open in a full-width page. Use **Back to Table** or
  **Back to List** to return to the inventory. Other table records open below
  the table. In **Edit Table**, click a cell and press **⌘V** to paste from
  Excel. Drag or Shift-click to select a range, and use **⌘C** to copy it.
  Double-click to edit a single cell. Select cells in the rows you want to
  remove and choose **Delete Row**, then confirm with **Save…**. The workbook's dropdowns, date pickers,
  and numeric fields each use their matching editor. Use **Save…** to confirm
  the update. See [Library Hub formula columns](docs/library-formula-columns.md)
  for fields with spreadsheet formulas. In **Oligo-Primers**, enter
  **Overhang Sequence** and **Annealing Sequence** manually. After saving, the
  overhang appears in uppercase and the annealing portion appears in bold
  lowercase. **Sequence** joins them in that order. The imported full sequence
  stays visible until enough information is available to join the parts.
- **Roadmap** offers three clickable flowcharts for each record. **Stage
  columns** groups the lineage by experimental stage. **Focus view** shows
  direct upstream and downstream links. **Branch lanes** shows the paths
  that converge on or diverge from the current record. Click a node to open
  its record and use **Back** to retrace your path. The app remembers your
  layout choice. **Related records** shows links such as projects and colony
  PCRs. **Actions → Link Record** adds a relationship.
- **SVG** opens the original indexed diagram for linked plasmids or
  assemblies. **GenBank** opens the Sequence Viewer with an indexed or
  attached file. **Unresolved links only** filters for references that
  need review.
- **Actions → Copy Excel Row** copies one tab-delimited row in the target
  sheet's column order. **Export Record as CSV** and **Export Catalog Sheet
  as CSV** include headers. Use the displayed worksheet name to paste or
  import the values manually. Library Hub skips the **-20C Plasmid Catalog**
  sheet. Plasmid export uses the linked assembly where available and a separate
  Plasmids CSV for standalone entries.

## Test

```sh
bash test.sh
```

Set `MAIN_HUB_EXPERIMENTS` to the experiments checkout path if the projects are
in different folders. The tests use temporary workspaces and the shared
experiment services.

Use the same installed test app for every desktop UI check. Quit it and run
`bash build-check.sh` to refresh `~/Applications/Main Hub Check.app` in place.
It retains its bundle ID and its workspace under
`~/Library/Application Support/Main Hub Check` across builds.
`MAIN_HUB_CHECK_SIGNING_IDENTITY` can override the shared identity for Check.

## Versioning

Set `CFBundleShortVersionString` in `Info.plist` for each released app update.
Bump the patch for fixes or polish, the minor version for new compatible
functionality, and the major version for breaking changes. Add the change to
the [Main Hub release ledger](docs/release-history.md).

`build.sh` stamps each packaged bundle with the next build number. Main Hub
and Main Hub Check share the counter under
`~/Library/Application Support/Main Hub Build`. `CFBundleVersion` in the
source plist sets the minimum for the counter. Build-only revisions use the
same release version.

[Main-Hub-app](https://github.com/aaqm377/Main-Hub-app) publishes the native
app and its bridge. The separate [Experiments repository](https://github.com/aaqm377/experiments)
provides the shared pipeline, workspace model, and notebook.

### Google Sheets workspace configuration

For Google Sheets sync, put your spreadsheet ID in
`.main_hub_library/google-spreadsheet-id` inside the selected Experiments
workspace, then reopen it. The ID is the segment after `/spreadsheets/d/`
in the sheet URL. Supply your own Google Desktop OAuth client JSON through
**Connect Google…**.
