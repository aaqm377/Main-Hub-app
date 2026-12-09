# Main Hub release ledger

Reconciled on **2026-12-01** against the GitHub branches, [project history](https://github.com/aaqm377/experiments/blob/main/docs/history.md), and saved macOS bundles. The release numbers before the versioning rollout are retrospective assignments. The **Build evidence** section gives the labels that the historical bundles actually carried.

## Current installation

| App | Installed version | Build | Verification |
| --- | --- | --- | --- |
| Main Hub | **0.37.0** | **78** | Installed bundle signature verified. |
| Main Hub Check | **0.37.0** | **77** | Installed bundle signature and native AlphaFold Viewer verified. |

The production and test bundles use the same release version and have distinct build numbers. The GitHub audit found no existing release tags. The local verification notes below describe each update at the time it was recorded. The first public Main-Hub-app snapshot includes the native application through 0.20.3.

## Release history

| Date | Version | Change type | App update | Evidence |
| --- | --- | --- | --- | --- |
| 2026-12-09 | **0.37.0** | Minor | Added an offline AlphaFold Viewer under Library Hub Tools. It opens Server results ZIPs, switches model ranks, links the PAE heatmap to the structure, and exports the selected mmCIF. | Signed builds 77–78 and 62 automated tests passed. Main Hub Check opened the example from a results folder, switched ranks, selected and cleared positions, showed job inputs, and offered the selected model for export. A WebKit test confirmed a PAE selection spanning chains A and B for both the first and fifth models. |
| 2026-12-09 | **0.36.0** | Minor | Removed the standalone Plasmid Hub from the native app. Plasmid records in Library Hub keep their indexed maps and sequences and can link a local GenBank file. | Signed builds 74–75 and 59 automated tests passed. Native Check verified the home and sidebar navigation, created a plasmid record, opened an attached `.gbk` with annotations, and viewed pAQM004’s indexed sequence and SVG. |
| 2026-12-09 | **0.35.0** | Minor | Sequence Viewer shows amino acids aligned to codons on translation tracks. Annotation context menus copy DNA or translation and support workspace-local renames and deletion. | Signed builds 72–73 and 58 automated tests passed. Native Check verified the translation track, both clipboard actions, renaming, deletion, and creating a translation annotation. Swift checks covered reverse, legacy, joined, and origin-spanning translations. |
| 2026-12-09 | **0.34.0** | Minor | Added toolbar Back and Forward for page and linked-record visits. Added row filtering in the Strains catalog’s Experiments tab. | Signed builds 70–71 and 57 automated tests passed. Native Check verified a `660nm` filter, replay of the linked condition, restoration of the filter on Back, and clearing Forward after a new visit. |
| 2026-12-09 | **0.33.0** | Minor | Added a Library-backed Host dropdown to Plate Layout and showed saved hosts in Experiment Record while strain matches are pending. Expanded the Match Strain sheet to the Run Hub workspace. | Signed builds 68–69 and 57 automated tests passed. Native Check build 67 verified that DH10B persisted from a new setup into Conditions and appeared in the expanded matching form with the footer visible. |
| 2026-12-09 | **0.32.0** | Minor | Plate Layout and Experiment Record can select an existing Library strain without entering plasmids. | Signed builds 65–66 and 56 automated tests passed. Native Check verified searching by strain ID and saving the selected strain on a condition with empty host and plasmid fields. |
| 2026-12-09 | **0.31.0** | Minor | Edit and Clone can verify strains in Plate Layout. Experiment Record can verify and save a match for an unresolved condition group. | Signed builds 63–64 and 55 automated tests passed. Native Check verified saving one condition's match with another still pending and opening the same matcher in Edit and Clone. |
| 2026-12-08 | **0.30.0** | Minor | Experiment Record shows treatment groups and their strains, plasmids, and wells in a Conditions tab. The Strains catalog lists confirmed uses in an Experiments tab with links to each physical run and condition. | Signed builds 60–61 and 54 automated tests passed. Swift decoded the packaged bridge responses and verified 1,013 reciprocal condition links in the live workspace. Native UI automation could not connect. |
| 2026-12-08 | **0.29.4** | Patch | The Plasmids catalog and linked plasmids in the Strains catalog display the plasmid ID in parentheses before its name. | Signed builds 57–58 and 54 automated tests passed. The packaged bridge verified 64 plasmid labels and 92 strain memberships without changing saved values. Native UI automation could not connect. |
| 2026-12-08 | **0.29.3** | Patch | Record Completion lists only experimental conditions with unconfirmed strain associations. | Signed builds 55–56 and 53 automated tests passed. The packaged bridge kept all 1,013 historical links available in the saved records and returned zero pending reviews for them. Native UI automation could not connect. |
| 2026-12-08 | **0.29.2** | Patch | Record Completion opens with all records, shows strain associations above missing information, and lets users select a companion run’s plate layout. | Signed builds 53–54 and 53 automated tests passed. Swift decoded the packaged bridge responses for all 72 reviewed layouts. Native UI automation could not connect. |
| 2026-12-08 | **0.29.1** | Patch | The MG1655 WT preset clears both parameter names, values, and units while keeping well replicate numbers. | Signed builds 51–52 and 52 automated tests passed, including five setup tests against the packaged Check app. |
| 2026-12-08 | **0.29.0** | Minor | Plate Layout can verify strain associations from the Library and save them with the run. Added the MG1655 WT well preset. | Signed builds 49–50 and 52 automated tests passed, including five setup tests against the packaged Check app. Native UI automation could not connect. |
| 2026-12-08 | **0.28.0** | Minor | Record Completion shows condition-to-strain links, wells, and review notes. Confirmed strain links open the corresponding Library record. | Signed builds 46–47 and 50 automated tests passed. Verified the packaged reader and the layout and workbook change checks. |
| 2026-12-08 | **0.27.2** | Patch | Strain Catalog recognizes an explicit `none` in Plasmid(s) as a host-only strain. | Signed builds 44–45 and 49 automated tests passed. Verified host-only records and saved strain links against the local catalog. |
| 2026-12-07 | **0.27.1** | Patch | New Record date fields accept typed or pasted ISO dates and retain an optional calendar button. | Signed builds 42–43 and 48 automated tests passed. AppKit verified the editable field and calendar button. New Record saves valid and blank dates and rejects impossible dates. |
| 2026-12-07 | **0.27.0** | Minor | Library Hub supports `pAQMXXXE` external plasmids and `sAQMXXXU` unsaved strains. Unsaved strains use blank freezer locations and stay outside freezer-sheet sync. | Signed builds 40–41 and 48 automated tests passed. The packaged Main Hub Check Library passed 25 tests. [Association workflow](https://github.com/aaqm377/experiments/commit/3c8e8fa) |
| 2026-12-07 | **0.26.0** | Minor | Catalog search accepts semicolon-separated terms and requires every term to match somewhere in the row. | Signed builds and 46 automated tests passed. The native matcher verified same-column, separate-column, and partial-match cases. |
| 2026-12-07 | **0.25.4** | Patch | Library search covers every column in all seven catalogs, including custom columns and values calculated for the table. | Signed builds and 46 automated tests passed. The app's search matcher found every populated cell in 489 catalog rows. |
| 2026-12-07 | **0.25.3** | Patch | Strain Catalog search includes the Plasmid(s) column in List and Table views. | Signed builds and 45 automated tests passed. The native search matcher found all 52 matching records for `(pAQM` in the local catalog. |
| 2026-12-04 | **0.25.2** | Patch | The Plot Editor has a draggable divider above its scrollable message pane. | Signed builds and 44 automated tests passed. The native UI test connection failed to start. |
| 2026-12-03 | **0.25.1** | Patch | Data import treats a single saved plate layout as the Readout even when it was labeled Exposure. | Import tests and an isolated full rerun passed. [Shared importer fix](https://github.com/aaqm377/experiments/commit/7d5792c) |
| 2026-12-03 | **0.25.0** | Minor | The mouse wheel rotates the circular map. Holding ⌘ while scrolling zooms around the topmost base. | Verified rotation in Main Hub Check and modifier handling with AppKit wheel events. |
| 2026-12-03 | **0.24.0** | Minor | Circular Annotated Maps rotate by dragging. Zoom enlarges the arc around the base at twelve o’clock. | Verified in Main Hub Check and with Swift geometry checks. |
| 2026-12-03 | **0.23.3** | Patch | Selecting a GenBank annotation updates the shared sequence range. Circular records select the shortest arc covering every annotated segment. | Verified in Main Hub Check with contiguous and origin-spanning annotations. |
| 2026-12-03 | **0.23.2** | Patch | ⌘I selects from the base after End through the base before Start. Inverting a whole-plasmid selection clears it. | Verified in Main Hub Check and with Swift coordinate checks across all origins and range lengths in the test fixtures. |
| 2026-12-03 | **0.23.1** | Patch | ⌘I reads the current plasmid selection at the time it runs and swaps its displayed endpoints. | Verified after consecutive drags, view changes, and a switch between sequence records of different lengths in Main Hub Check. |
| 2026-12-03 | **0.23.0** | Minor | Circular selection handles can pass each other while preserving their start or end roles. ⌘I swaps the inclusive endpoints to select the other arc. | Verified in Main Hub Check and with Swift coordinate checks. |
| 2026-12-03 | **0.22.1** | Patch | Master Visual Override checks the main chart type. Raw and normalized signal bars can transfer formatting to fold-change bars with different error artists. | Verified using existing RFP plots through Main Hub Check. [Shared override fix](https://github.com/aaqm377/experiments/commit/f557a75) |
| 2026-12-03 | **0.22.0** | Minor | Setup templates list the layout for each worksheet. Data import maps reader plate numbers only to Readout layouts and keeps wells on separate plates distinct. New setups default to Readout. | Verified in Main Hub Check and with a two-plate reader export. [Shared pipeline and setup](https://github.com/aaqm377/experiments/commit/1f084fe) |
| 2026-12-01 | **0.21.1** | Patch | Forward Delete and Shift-Backspace clear the Conditions grid selection. Plain Backspace uses standard text editing in the active cell. | Signed builds and automated tests passed. |
| 2026-12-01 | **0.21.0** | Minor | Enter moves down in Conditions. Paste repeats blocks across selected rows and columns. Backspace clears the range, and Undo and Redo support toolbar buttons and shortcuts. | Verified in Main Hub Check. |
| 2026-12-01 | **0.20.3** | Patch | Published the standalone Main-Hub-app source and made the optional Google Sheets target workspace-configurable. | Main-Hub-app source. |
| 2026-12-01 | **0.20.2** | Build | Automatic build numbering for Main Hub and Main Hub Check, with one counter shared by both. | [Native packaging workflow](https://github.com/aaqm377/experiments/commit/5c0c1b1) |
| 2026-12-01 | **0.20.2** | Patch | Aligned Conditions cell text with its column headers using a six-point inset. | Local native update, verified in Main Hub Check. [Project log](https://github.com/aaqm377/experiments/commit/2a31d86) |
| 2026-12-01 | **0.20.1** | Patch | Fixed the Conditions typing delay with single-click entry, Tab navigation, and spreadsheet block paste. | Local native update, verified in Main Hub Check. [Project log](https://github.com/aaqm377/experiments/commit/41ca404) |
| 2026-11-30 | **0.20.0** | Minor | Added Run Hub Record Completion, targeted Markdown editing, and a separate queue for records awaiting curated figures. | Native UI verified locally. [Shared scanner and record writer](https://github.com/aaqm377/experiments/commit/2795bbc) |
| 2026-11-30 | **0.19.0** | Minor | Added draggable GenBank selection edges, reverse-complement copy, aligned primer overhangs, and directional annotation controls. | Local native update, verified with linear and circular records. [Project log](https://github.com/aaqm377/experiments/commit/0f7a188) |
| 2026-11-30 | **0.18.4** | Patch | Highlighted the batch reagents that belong in the Phusion and Taq master mixes. | Local native update, verified in Main Hub. [Project log](https://github.com/aaqm377/experiments/commit/e3519fb) |
| 2026-11-30 | **0.18.3** | Patch | Aligned the Phusion and Taq table formats with larger per-sample and batch volumes. | Local native update, verified in Main Hub. [Project log](https://github.com/aaqm377/experiments/commit/cf19107) |
| 2026-11-30 | **0.18.2** | Documentation | Recorded the app history and published the portable setup and user-data mapping guide. | [Version audit](https://github.com/aaqm377/experiments/commit/9a98228), [portable setup guide](https://github.com/aaqm377/experiments/commit/5084e5b) |
| 2026-11-30 | **0.18.2** | Patch | Enlarged Gibson and Golden Gate assembly volume readouts. | Saved local build at 11:56:42 EST, verified in a preview. |
| 2026-11-30 | **0.18.1** | Patch | Rounded up PCR extension times, displayed assembly volumes to two decimals, and repaired Golden Gate fragment lookup. | Saved local build at 11:48:27 EST, verified in Main Hub. |
| 2026-11-30 | **0.18.0** | Minor | Added eight Library Hub reaction tools with workbook notes, editable assembly ratios and inserts, fragment lookup, and PCR metadata updates. | Saved local build at 11:35:54 EST, verified in Main Hub. |
| 2026-11-30 | **0.17.3** | Patch | Showed the saved plot title alongside its version in dropdowns. | [Native change](https://github.com/aaqm377/experiments/commit/8781d09), [shared change](https://github.com/aaqm377/experiments/commit/4384d86) |
| 2026-11-30 | **0.17.2** | Patch | Prefixed analysis plot captions with A to distinguish them from data plots. | Native gallery change is local. [Shared caption change](https://github.com/aaqm377/experiments/commit/e3340c6) |
| 2026-11-30 | **0.17.1** | Patch | Matched plotting-template typography and legend placement to the reference. | [Shared plot defaults](https://github.com/aaqm377/experiments/commit/6ee01fb) |
| By 2026-11-24 | **0.17.0** | Minor | Native plot gallery, Conditions planner, GenBank viewer and restriction sites, Google Sheets sync, and the primer Tₘ Calculator. | Verified together in the saved local bundle at 14:50:52 EST. Their individual rollout order is unknown. |
| 2026-11-23 | **0.16.1** | Patch | Rounded fold-change bar labels to one decimal at most. | [Shared bar rendering change](https://github.com/aaqm377/experiments/commit/2574d2d) |
| 2026-11-23 | **0.16.0** | Minor | Added editable plot legend titles. | [Shared legend-title editor](https://github.com/aaqm377/experiments/commit/d8e46e5) |
| 2026-11-23 | **0.15.2** | Patch | Deduplicated legend entries and corrected manual axis tick refresh. | [Shared legend and axis fixes](https://github.com/aaqm377/experiments/commit/350a6a7) |
| 2026-11-22 | **0.15.1** | Patch | Restored missing legends from recorded plot artists. | [Shared legend reconstruction](https://github.com/aaqm377/experiments/commit/ca04a87) |
| 2026-11-20 | **0.15.0** | Minor | Added in-table editing and saving for Library catalog records. | Saved local Library Edit Check at 21:43:48 EST contains the Edit Table and save controls. |
| 2026-11-20 | **0.14.0** | Minor | Added native Library catalog table browsing. | Saved local Library Table Check at 21:34:42 EST contains the LibraryTable view. |
| 2026-11-20 | **0.13.0** | Minor | Added clickable Library lineage roadmap layouts. | [Native roadmap](https://github.com/aaqm377/experiments/commit/d4b56d2) |
| 2026-11-20 | **0.12.0** | Minor | Added Library Hub for freezer records, import review, and linked lineage. | [Native Library Hub](https://github.com/aaqm377/experiments/commit/90059d3), [shared workspace notes](https://github.com/aaqm377/experiments/commit/49b2c41) |
| 2026-11-20 | **0.11.0** | Build | Moved the native app and bridge into the standalone checkout. | [Native checkout](https://github.com/aaqm377/experiments/commit/5872610), [shared checkout](https://github.com/aaqm377/experiments/commit/8fe153f) |
| 2026-11-20 | **0.11.0** | Minor | Added live Markdown and plot previews and zoomable plasmid previews. | [Native previews](https://github.com/aaqm377/experiments/commit/a102a53) |
| 2026-11-20 | **0.10.0** | Minor | Added native Experiment Record editing and figure curation. | [Native Experiment Record](https://github.com/aaqm377/experiments/commit/7d68800) |
| 2026-11-20 | **0.9.0** | Minor | Added Home and persistent hub navigation. | [Native navigation](https://github.com/aaqm377/experiments/commit/853fd9a) |
| 2026-11-20 | **0.8.0** | Minor | Integrated experiment setup tools and lifecycle navigation. | [Native Experiment Hub](https://github.com/aaqm377/experiments/commit/c0405a6) |
| 2026-11-20 | **0.7.0** | Minor | Added the native workspace sidebar, toolbar, and collapsible plot inspector. | [Native workspace](https://github.com/aaqm377/experiments/commit/b53266b) |
| 2026-11-20 | **0.6.0** | Minor | Added native Run Hub results browsing and portable reports. | [Native results](https://github.com/aaqm377/experiments/commit/0004a2a) |
| 2026-11-20 | **0.5.0** | Minor | Added pipeline queueing, cancellation, and attempt history. | [Native processing](https://github.com/aaqm377/experiments/commit/327ba47) |
| 2026-11-20 | **0.4.0** | Minor | Added native new and cloned experiment setup. | [Native setup](https://github.com/aaqm377/experiments/commit/bf0dd46) |
| 2026-11-20 | **0.3.0** | Minor | Added Study and Plasmid Hub browsers. | [Native browsers](https://github.com/aaqm377/experiments/commit/adf8ab8) |
| 2026-11-20 | **0.2.0** | Minor | Added advanced plot appearance, presets, undo and redo, and override transfer. | [Native plot editing](https://github.com/aaqm377/experiments/commit/cb66810) |
| 2026-11-20 | **0.1.0** | Baseline | Apple Silicon prototype with a native plot editor, SVG preview, and iteration saves. | [Published prototype](https://github.com/aaqm377/experiments/commit/247936c) |

## Build evidence

All times here are EST. Historical preview and production bundles reused the same stamped numbers. Their executable timestamps identify individual artifacts where available. A linked change confirms source history. A dash in the build column means no distinct bundle number was verified for that step.

| Date | Artifact or evidence | Original version | Original build | Executable time or source |
| --- | --- | --- | --- | --- |
| 2026-12-01 | Previous installed Main Hub and Main Hub Check | 0.1.0 | 2 | 09:56:01 and 09:55:44 |
| 2026-12-01 | Conditions immediate editing | 0.1.0 | 2 | 09:52:52, recorded at install |
| 2026-11-30 | Record Completion | 0.1.0 | 2 | 14:58:35, recorded at install; 14:56:43 saved preview |
| 2026-11-30 | GenBank selection and annotation | 0.1.0 | 2 | 14:45:50, recorded at install; 14:44:33 saved preview |
| 2026-11-30 | Master mix highlights and table formatting | 0.1.0 | 2 | 14:28:42 and 13:46:04, recorded at install; 13:45:49 saved table preview |
| 2026-11-30 | Assembly readouts, reaction corrections, and initial Tools | 0.1.0 | 2 | Saved installations at 11:56:42, 11:48:27, and 11:35:54 |
| 2026-11-30 | Plot-title dropdowns and analysis captions | 0.1.0 | 2 | Saved previews at 10:23:20 and 09:41:04 |
| 2026-11-24 | Pre-Tools native bundle | 0.1.0 | 2 | Saved installation at 14:50:52 |
| 2026-11-22 to 11-30 | Shared legend, tick, and template changes | — | — | Shared Git commits linked in the release table |
| 2026-11-20 | Native Git history and saved checks | 0.1.0 | 1 | Published plist and saved checks from 12:58:56 through 21:43:48 |

## Update this ledger

1. Classify each app change before building. Increment the patch version for fixes and polish, the minor version for compatible new functionality, or the major version for a breaking release. Reset the lower components when incrementing minor or major. For a release that ships several related changes, use the highest applicable bump and list each change in that release's entry.
2. Update `CFBundleShortVersionString` in the native checkout's `Info.plist`. For packaging, signing, repeat test builds, and documentation-only changes, keep the current release version. Documentation changes that do not package an app have no new build number.
3. Build with `bash build-check.sh` for the existing Main Hub Check app or `bash build.sh` for Main Hub. The packaging script stamps the built plist with the next number from the shared local counter. On first use, it starts beyond the installed numbers and honors the minimum in the source plist. Reserved numbers can have gaps when packaging fails.
4. Add a row to **Release history**, update **Current installation** for installed bundles, and record the actual build number from each installed plist. Link native changes in Main-Hub-app and shared changes in Experiments. Mark worktree-only functionality as local. Publish the ledger on Main-Hub-app’s `main` branch.
