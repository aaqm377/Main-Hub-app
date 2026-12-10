"use strict";

// Mol* 5.5.0 is bundled locally with its upstream MIT license.
const byId = id => document.getElementById(id);
const canvas = byId("pae");
const statusText = byId("model-status");
const theme = byId("theme");
const clearButton = byId("clear-selection");
const clearDetail = "Select positions to inspect predicted aligned error.";
let viewer;
let confidence;
let anchor;
let current;
let selection;
let additive;
let pointerFrame = 0;
let startupError;
window.addEventListener("error", event => {
    if (!window.molstar && event.message) startupError = event.message;
});

async function displayModel(cif, paeJSON, label) {
    statusText.textContent = "Loading model…";
    theme.disabled = true;
    byId("reset-camera").disabled = true;
    byId("pae-panel").hidden = true;
    byId("sequence-panel").hidden = true;
    byId("pae-empty").hidden = false;
    byId("pae-empty").textContent = "Loading structure and confidence data…";
    try {
        if (!viewer) {
            if (!window.molstar) throw new Error(startupError ?? "The bundled Mol* engine failed to load.");
            viewer = await molstar.Viewer.create("viewport", {
                layoutIsExpanded: false,
                layoutShowControls: false,
                layoutShowRemoteState: false,
                layoutShowLog: false,
                layoutShowLeftPanel: false,
                viewportShowExpand: false,
                viewportBackgroundColor: matchMedia("(prefers-color-scheme: dark)").matches ? "#222326" : "#f7f8fa",
                viewportShowSettings: false,
                viewportShowAnimation: false,
                viewportShowTrajectoryControls: false
            });
        }
        clearSelection();
        await selection?.currentPaint;
        selection = undefined;
        await viewer.plugin.clear();
        await viewer.loadStructureFromData(cif, "mmcif", { dataLabel: label });
        const structure = viewer.plugin.managers.structure.hierarchy.current.structures[0]?.cell.obj?.data;
        if (!structure?.models.length) {
            throw new Error("No molecular structure was found in the mmCIF file.");
        }
        await updateTheme();
        viewer.plugin.managers.camera.reset();
        confidence = JSON.parse(paeJSON);
        selection = new ChainSelection(viewer, structure.models[0], confidence);
        if (confidence.pae?.length) drawHeatmap();
        byId("pae-empty").hidden = Boolean(confidence.pae?.length);
        byId("pae-empty").textContent = "This model has no PAE data.";
        byId("pae-panel").hidden = !byId("pae-empty").hidden;
        theme.disabled = false;
        byId("reset-camera").disabled = false;
        statusText.textContent = "";
    } catch (error) {
        statusText.textContent = "Couldn’t display the model. " + error.message;
        byId("pae-empty").textContent = "Confidence data could not be displayed.";
    }
}

async function updateTheme() {
    const { hierarchy, component } = viewer.plugin.managers.structure;
    const components = hierarchy.current.structures.flatMap(structure => structure.components);
    await component.updateRepresentationsTheme(components, { color: theme.value });
    byId("confidence").hidden = theme.value !== "plddt-confidence";
}

function heatColor(value) {
    const colors = [[24, 61, 89], [88, 170, 161], [243, 231, 196]];
    if (!Number.isFinite(value)) return [210, 210, 210];
    const scaled = Math.max(0, Math.min(1, value / 30)) * 2;
    const start = Math.min(1, Math.floor(scaled));
    return colors[start].map((channel, index) =>
        channel + (colors[start + 1][index] - channel) * (scaled - start));
}

function drawHeatmap() {
    const { pae, token_chain_ids: chains } = confidence;
    const size = Math.min(pae.length, 1000);
    canvas.width = size;
    canvas.height = size;
    const context = canvas.getContext("2d");
    const image = context.createImageData(size, size);
    const palette = Array.from({ length: 301 }, (_, index) => heatColor(index / 10));
    for (let y = 0; y < size; y++) {
        const row = pae[Math.floor(y * pae.length / size)];
        for (let x = 0; x < size; x++) {
            const value = row[Math.floor(x * pae.length / size)];
            const color = Number.isFinite(value)
                ? palette[Math.round(Math.max(0, Math.min(30, value)) * 10)] : [210, 210, 210];
            const index = (y * size + x) * 4;
            image.data.set(color, index);
            image.data[index + 3] = 255;
        }
    }
    context.putImageData(image, 0, 0);

    const axisX = byId("chains-x");
    const axisY = byId("chains-y");
    axisX.replaceChildren();
    axisY.replaceChildren();
    context.strokeStyle = "#24364f90";
    let start = 0;
    for (let end = 1; end <= chains.length; end++) {
        if (chains[end] === chains[start]) continue;
        if (end - start >= chains.length * 0.035) {
            const midpoint = ((start + end) / 2 / chains.length * 100) + "%";
            for (const [axis, property] of [[axisX, "left"], [axisY, "top"]]) {
                const label = document.createElement("span");
                label.style[property] = midpoint;
                label.textContent = chains[start];
                axis.append(label);
            }
        }
        if (end < chains.length) {
            const position = Math.floor(end / chains.length * size) + 0.5;
            context.beginPath();
            context.moveTo(position, 0);
            context.lineTo(position, size);
            context.moveTo(0, position);
            context.lineTo(size, position);
            context.stroke();
        }
        start = end;
    }
}

function tokenLabel(index) {
    return confidence.token_chain_ids[index] + ":" + confidence.token_res_ids[index];
}

function bounds(a, b) {
    return {
        left: Math.min(a.x, b.x), right: Math.max(a.x, b.x),
        top: Math.min(a.y, b.y), bottom: Math.max(a.y, b.y)
    };
}

function displaySelection(a, b) {
    const { left, right, top, bottom } = bounds(a, b);
    const count = confidence.pae.length;
    const box = byId("selection-box");
    box.style.left = left / count * 100 + "%";
    box.style.top = top / count * 100 + "%";
    box.style.width = (right - left + 1) / count * 100 + "%";
    box.style.height = (bottom - top + 1) / count * 100 + "%";
    box.hidden = false;

    const indices = new Set();
    for (let index = left; index <= right; index++) indices.add(index);
    for (let index = top; index <= bottom; index++) indices.add(index);
    const items = Array.from(indices, index => ({
        auth_asym_id: confidence.token_chain_ids[index],
        auth_seq_id: confidence.token_res_ids[index]
    }));
    viewer.structureInteractivity({ action: "highlight" });
    viewer.structureInteractivity({ action: "highlight", elements: { items } });

    const detail = byId("pae-detail");
    if (left === right && top === bottom) {
        const error = confidence.pae[top][left];
        detail.textContent = "Aligned " + tokenLabel(top) + " · Scored " + tokenLabel(left)
            + (Number.isFinite(error) ? " · " + error.toFixed(2) + " Å" : "");
    } else {
        detail.textContent = "Aligned " + tokenLabel(top) + "–" + tokenLabel(bottom)
            + " · Scored " + tokenLabel(left) + "–" + tokenLabel(right);
    }
}

function point(event) {
    const rect = canvas.getBoundingClientRect();
    const count = confidence.pae.length;
    const position = fraction => Math.min(count - 1, Math.max(0, Math.floor(fraction * count)));
    return {
        x: position((event.clientX - rect.left) / rect.width),
        y: position((event.clientY - rect.top) / rect.height)
    };
}

function clearSelection() {
    cancelAnimationFrame(pointerFrame);
    anchor = current = undefined;
    byId("selection-box").hidden = true;
    byId("pae-detail").textContent = clearDetail;
    selection?.reset();
}

function pin(a, b, append) {
    displaySelection(a, b);
    const { left, right, top, bottom } = bounds(a, b);
    const columns = left === right ? tokenLabel(left) : tokenLabel(left) + "–" + tokenLabel(right);
    const rows = top === bottom ? tokenLabel(top) : tokenLabel(top) + "–" + tokenLabel(bottom);
    const label = rows === columns ? rows : rows + " × " + columns;
    selection.selectPAE(left, right, top, bottom, label, append);
    viewer.structureInteractivity({ action: "highlight" });
    byId("selection-box").hidden = true;
}

canvas.addEventListener("pointermove", event => {
    current = point(event);
    cancelAnimationFrame(pointerFrame);
    pointerFrame = requestAnimationFrame(() => displaySelection(anchor ?? current, current));
});

canvas.addEventListener("pointerdown", event => {
    if (event.button !== 0 && !(event.ctrlKey && event.button === 2)) return;
    event.preventDefault();
    canvas.focus({ preventScroll: true });
    canvas.setPointerCapture(event.pointerId);
    anchor = current = point(event);
    additive = event.ctrlKey;
});

canvas.addEventListener("pointerup", event => {
    if (!anchor) return;
    cancelAnimationFrame(pointerFrame);
    current = point(event);
    pin(anchor, current, additive);
    anchor = undefined;
});

function clearPlotPreview() {
    cancelAnimationFrame(pointerFrame);
    viewer.structureInteractivity({ action: "highlight" });
    byId("selection-box").hidden = true;
    byId("pae-detail").textContent = clearDetail;
}

canvas.addEventListener("pointercancel", () => {
    anchor = undefined;
    clearPlotPreview();
});
canvas.addEventListener("pointerleave", () => {
    if (!anchor) clearPlotPreview();
});
canvas.addEventListener("contextmenu", event => {
    if (event.ctrlKey) event.preventDefault();
});

canvas.addEventListener("keydown", event => {
    const deltas = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
    if (event.key === "Escape") {
        clearSelection();
    } else if (event.key === "Enter") {
        current ??= { x: 0, y: 0 };
        pin(current, current, event.ctrlKey);
    } else if (Object.hasOwn(deltas, event.key)) {
        const [dx, dy] = deltas[event.key];
        const limit = confidence.pae.length - 1;
        current ??= { x: 0, y: 0 };
        const clamp = value => Math.min(limit, Math.max(0, value));
        current = { x: clamp(current.x + dx), y: clamp(current.y + dy) };
        displaySelection(current, current);
    } else {
        return;
    }
    event.preventDefault();
});

theme.addEventListener("change", () => {
    updateTheme().catch(error => { statusText.textContent = error.message; });
});
clearButton.addEventListener("click", clearSelection);
byId("reset-camera").addEventListener("click", () => viewer.plugin.managers.camera.reset());
