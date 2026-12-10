"use strict";

const regionColors = ["#fa83ce", "#6ee46a", "#ffb232", "#ac9aff", "#51d5ee", "#ff807f", "#e6df54", "#46ddba"];
const residueKey = (chain, residue) => JSON.stringify([chain, residue]);

function chainTracks(model) {
    const { chains, residues, atoms, chainAtomSegments, residueAtomSegments, residueSourceIndex } = model.atomicHierarchy;
    const tracks = [];
    for (let chain = 0; chain < chains._rowCount; chain++) {
        const id = chains.auth_asym_id.value(chain);
        const labelID = chains.label_asym_id.value(chain);
        const entity = model.entities.getEntityIndex(chains.label_entity_id.value(chain));
        const sequence = model.sequence.byEntityKey[entity]?.sequence;
        const subtype = model.entities.subtype.value(entity);
        const kind = subtype?.includes("polypeptide") || sequence?.kind === "protein" ? "Protein"
            : sequence?.kind === "DNA" || subtype?.includes("polydeoxyribonucleotide") ? "DNA"
            : sequence?.kind === "RNA" || subtype?.includes("polyribonucleotide") ? "RNA"
            : subtype === "ion" ? "Ion" : "Molecule";
        const positions = [];
        for (let atom = chainAtomSegments.offsets[chain]; atom < chainAtomSegments.offsets[chain + 1];) {
            const residue = residueAtomSegments.index[atom];
            const component = atoms.label_comp_id.value(atom);
            const seq = residues.auth_seq_id.value(residue);
            const labelSeq = residues.label_seq_id.value(residue);
            const insertion = residues.pdbx_PDB_ins_code.value(residue) || "";
            const polymerCode = sequence?.code.value(sequence.index(labelSeq));
            positions.push({
                key: residueKey(labelID, residue),
                authKey: residueKey(id, seq),
                labelKey: residueKey(labelID, labelSeq),
                target: { label_asym_id: labelID, residue_index: residueSourceIndex.value(residue) },
                title: id + ":" + seq + insertion,
                component,
                text: !polymerCode || polymerCode === "X" ? component : polymerCode,
                tokens: []
            });
            atom = residueAtomSegments.offsets[residue + 1];
        }
        tracks.push({ id, kind, positions });
    }
    return tracks;
}

class ChainSelection {
    constructor(viewer, model, confidence) {
        this.viewer = viewer;
        this.tracks = chainTracks(model);
        this.regions = [];
        this.currentPaint = Promise.resolve();
        this.paintRefs = new Map();
        this.trackPanel = document.getElementById("chain-tracks");
        this.legend = document.getElementById("region-legend");
        this.overlay = document.getElementById("pae-regions");
        this.clear = document.getElementById("clear-selection");
        const positions = this.tracks.flatMap(track => track.positions);
        const byAuth = new Map(positions.map(position => [position.authKey, position]));
        const byLabel = new Map(positions.map(position => [position.labelKey, position]));
        this.tokens = (confidence.token_chain_ids ?? []).map((chain, index) => {
            const residue = confidence.token_res_ids[index];
            const key = residueKey(chain, residue);
            const position = byAuth.get(key) ?? byLabel.get(key);
            if (position) {
                position.tokens.push(index);
                return position;
            }
            return { key, target: { auth_asym_id: chain, auth_seq_id: residue }, tokens: [index] };
        });
        this.renderTracks();
    }

    renderTracks() {
        this.trackPanel.replaceChildren();
        for (const [trackIndex, track] of this.tracks.entries()) {
            const line = document.createElement("div");
            line.className = "chain-track";
            const label = document.createElement("div");
            label.className = "chain-label";
            const id = document.createElement("b");
            id.textContent = track.id;
            label.append(id, track.kind);
            const row = document.createElement("div");
            row.className = "chain-positions";
            row.tabIndex = 0;
            row.setAttribute("role", "listbox");
            row.setAttribute("aria-multiselectable", "true");
            row.setAttribute("aria-label", "Chain " + track.id + ", " + track.kind);
            for (const [index, position] of track.positions.entries()) {
                const cell = document.createElement("span");
                cell.className = "chain-position";
                cell.id = "chain-position-" + trackIndex + "-" + index;
                cell.dataset.position = index;
                if (position.text.length > 1) cell.dataset.molecule = "";
                cell.textContent = position.text;
                cell.title = position.title + " · " + position.component;
                cell.setAttribute("role", "option");
                cell.setAttribute("aria-label", cell.title);
                cell.setAttribute("aria-selected", "false");
                position.cell = cell;
                row.append(cell);
            }
            this.installTrackEvents(row, track);
            line.append(label, row);
            this.trackPanel.append(line);
        }
        document.getElementById("sequence-panel").hidden = !this.tracks.length;
    }

    installTrackEvents(row, track) {
        const { positions } = track;
        let cursor = 0;
        let start;
        let endpoint;
        let additive;
        let pointerX;
        let scrolling = 0;
        const interval = (from, to) => positions.slice(Math.min(from, to), Math.max(from, to) + 1);
        const rangeLabel = selected => selected.length === 1 ? selected[0].title
            : selected[0].title + "–" + selected.at(-1).title;

        const focus = (index, scroll) => {
            positions[cursor].cell.classList.remove("current");
            cursor = index;
            const active = positions[cursor].cell;
            active.classList.add("current");
            row.setAttribute("aria-activedescendant", active.id);
            if (scroll) active.scrollIntoView({ block: "nearest", inline: "nearest" });
        };
        const positionAt = x => {
            const rect = row.getBoundingClientRect();
            const clientX = Math.max(rect.left + 2, Math.min(rect.right - 2, x));
            const cell = document.elementFromPoint(clientX, rect.top + 9)?.closest(".chain-position");
            if (cell?.parentNode === row) return Number(cell.dataset.position);
            return x < rect.left ? 0 : endpoint ?? cursor;
        };
        const preview = index => {
            if (index === endpoint) return;
            endpoint = index;
            this.preview(interval(start, endpoint), additive);
        };
        const autoScroll = () => {
            if (start === undefined) return;
            const rect = row.getBoundingClientRect();
            const edge = 15;
            const movement = pointerX < rect.left + edge ? -12 : pointerX > rect.right - edge ? 12 : 0;
            if (movement) {
                row.scrollLeft += movement;
                preview(positionAt(pointerX));
            }
            scrolling = requestAnimationFrame(autoScroll);
        };
        const finish = () => {
            cancelAnimationFrame(scrolling);
            start = endpoint = undefined;
            this.clearPreview();
        };

        row.addEventListener("pointerdown", event => {
            if (event.button !== 0 && !(event.ctrlKey && event.button === 2)) return;
            const cell = event.target.closest(".chain-position");
            if (!cell) return;
            event.preventDefault();
            row.focus({ preventScroll: true });
            row.setPointerCapture(event.pointerId);
            start = Number(cell.dataset.position);
            additive = event.ctrlKey;
            pointerX = event.clientX;
            focus(start, false);
            preview(start);
            scrolling = requestAnimationFrame(autoScroll);
        });
        row.addEventListener("pointermove", event => {
            if (start === undefined) return;
            pointerX = event.clientX;
            preview(positionAt(pointerX));
        });
        row.addEventListener("pointerup", event => {
            if (start === undefined) return;
            const index = positionAt(event.clientX);
            const selected = interval(start, index);
            focus(index, false);
            finish();
            this.select(selected, rangeLabel(selected), additive);
        });
        row.addEventListener("pointercancel", finish);
        row.addEventListener("lostpointercapture", () => {
            if (start !== undefined) finish();
        });
        row.addEventListener("contextmenu", event => {
            if (event.ctrlKey) event.preventDefault();
        });
        row.addEventListener("focus", () => focus(cursor, false));
        row.addEventListener("keydown", event => {
            if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
                const change = event.key === "ArrowLeft" ? -1 : 1;
                focus(Math.max(0, Math.min(positions.length - 1, cursor + change)), true);
            } else if (event.key === "Enter" || event.key === " ") {
                const selected = positions[cursor];
                this.select([selected], selected.title, event.ctrlKey);
            } else if (event.key === "Escape") {
                this.reset();
            } else {
                return;
            }
            event.preventDefault();
        });
    }

    color(additive) {
        const used = new Set(additive ? this.regions.map(region => region.color) : []);
        return regionColors.find(color => !used.has(color))
            ?? "hsl(" + (used.size * 137.508 % 360) + " 83% 67%)";
    }

    preview(positions, additive) {
        this.draft = { positions, color: this.color(additive) };
        this.updateViews();
        this.viewer.structureInteractivity({ action: "highlight" });
        this.viewer.structureInteractivity({
            action: "highlight", elements: { items: positions.map(position => position.target) }
        });
    }

    clearPreview() {
        if (!this.draft) return;
        this.draft = undefined;
        this.viewer.structureInteractivity({ action: "highlight" });
        this.updateViews();
    }

    select(positions, label, additive) {
        this.clearPreview();
        const unique = new Map(positions.map(position => [position.key, position]));
        const color = this.color(additive);
        this.regions = additive ? this.regions.map(region => ({
            ...region, positions: region.positions.filter(position => !unique.has(position.key))
        })).filter(region => region.positions.length) : [];
        if (unique.size) this.regions.push({ positions: [...unique.values()], label, color });
        this.updateViews();
        this.schedulePaint();
    }

    selectPAE(left, right, top, bottom, label, additive) {
        this.select([...this.tokens.slice(left, right + 1), ...this.tokens.slice(top, bottom + 1)], label, additive);
    }

    reset() {
        this.draft = undefined;
        this.regions = [];
        this.viewer.structureInteractivity({ action: "highlight" });
        this.updateViews();
        this.schedulePaint();
    }

    updateViews() {
        for (const track of this.tracks) {
            for (const { cell } of track.positions) {
                cell.classList.remove("selected", "preview");
                cell.setAttribute("aria-selected", "false");
            }
        }

        this.overlay.replaceChildren();
        for (const region of this.regions) this.drawRegion(region, false);
        if (this.draft) this.drawRegion(this.draft, true);
        this.clear.disabled = !this.regions.length;
        this.legend.replaceChildren(...this.regions.map(region => {
            const label = document.createElement("span");
            label.className = "region-label";
            label.style.setProperty("--region", region.color);
            label.append(document.createElement("i"), region.label);
            return label;
        }));
    }

    drawRegion(region, preview) {
        const tokens = new Set();
        for (const position of region.positions) {
            for (const token of position.tokens) tokens.add(token);
            if (position.cell) {
                position.cell.classList.add(preview ? "preview" : "selected");
                position.cell.style.setProperty(preview ? "--preview" : "--region", region.color);
                if (!preview) position.cell.setAttribute("aria-selected", "true");
            }
        }
        const ordered = [...tokens].sort((a, b) => a - b);
        for (let start = 0; start < ordered.length;) {
            let end = start + 1;
            while (end < ordered.length && ordered[end] === ordered[end - 1] + 1) end++;
            const offset = ordered[start] / this.tokens.length * 100 + "%";
            const extent = (end - start) / this.tokens.length * 100 + "%";
            for (const rows of [false, true]) {
                const band = document.createElement("div");
                band.className = "pae-band" + (rows ? " rows" : "") + (preview ? " preview" : "");
                band.style.setProperty("--region", region.color);
                Object.assign(band.style, rows ? { top: offset, height: extent, left: 0, width: "100%" }
                    : { left: offset, width: extent, top: 0, height: "100%" });
                this.overlay.append(band);
            }
            start = end;
        }
    }

    schedulePaint() {
        const revision = this.regions;
        this.currentPaint = this.currentPaint.then(() => {
            if (revision === this.regions) return this.paint(revision);
        }).catch(error => {
            document.getElementById("model-status").textContent = "Couldn’t color the selection. " + error.message;
        });
    }

    async paint(regions) {
        const { StructureElement } = molstar.lib.structure;
        const transform = molstar.lib.plugin.StateTransforms.Representation.OverpaintStructureRepresentation3DFromBundle;
        const plugin = this.viewer.plugin;
        const update = plugin.build();
        for (const ref of this.paintRefs.values()) update.delete(ref);
        const refs = new Map();
        const structures = plugin.managers.structure.hierarchy.current.structures;
        for (const component of structures.flatMap(structure => structure.components)) {
            for (const { cell } of component.representations) {
                const source = cell.obj.data.sourceData;
                const layers = [];
                for (const region of regions) {
                    const items = region.positions.map(position => position.target);
                    const loci = StructureElement.Schema.toLoci(source, { items });
                    if (!loci.elements.length) continue;
                    const color = cssRGB(region.color);
                    layers.push({ bundle: StructureElement.Bundle.fromLoci(loci), color, clear: false });
                }
                if (!layers.length) continue;
                const ref = update.to(cell).apply(transform, { layers }).ref;
                refs.set(cell.transform.ref, ref);
            }
        }
        await update.commit({ doNotUpdateCurrent: true });
        this.paintRefs = refs;
    }
}

function cssRGB(color) {
    if (color.startsWith("#")) return Number.parseInt(color.slice(1), 16);
    const context = document.createElement("canvas").getContext("2d");
    context.fillStyle = color;
    return Number.parseInt(context.fillStyle.slice(1), 16);
}
