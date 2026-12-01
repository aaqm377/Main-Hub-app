"""Workbook-backed reaction tables and their editable inputs."""

import ast
from functools import lru_cache
import json
from math import ceil, floor, isclose, isfinite
from operator import add, mul, neg, pow, sub, truediv
from pathlib import Path
import re

from library_catalog import OLIGO_SEQUENCE_PARTS, catalog_id, normalize_oligo_parts
from primer_tm import fragment_profile


TABLES = json.loads(Path(__file__).with_name("reaction_tables.json").read_text(encoding="utf-8"))
INPUT_NUMBER = re.compile(r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[Ee][+-]?[0-9]+)?")
SUM_COLUMN = re.compile(r"SUM\(([A-Z]+)([0-9]+):\1([0-9]+)\)")
BINARY = {ast.Add: add, ast.Sub: sub, ast.Mult: mul, ast.Div: truediv, ast.Pow: pow}


def number(value):
    """Return a finite numeric input, or None for missing and invalid values."""
    if not isinstance(value, (str, int, float)) or isinstance(value, bool):
        return None
    text = str(value).strip()
    if not INPUT_NUMBER.fullmatch(text):
        return None
    result = float(text)
    return result if isfinite(result) else None


def display(value, *, volume=False):
    if value is None:
        return ""
    return format(value, ".2f" if volume else ".10g") if isinstance(value, (int, float)) else value


@lru_cache
def formula(expression):
    """Translate the bundled formulas' cell references and column sums."""
    expression = expression.removeprefix("=").replace("$", "").replace("^", "**")

    def sum_column(match):
        column, first, last = match.groups()
        return "(" + "+".join(f"{column}{row}" for row in range(int(first), int(last) + 1)) + ")"

    return ast.parse(SUM_COLUMN.sub(sum_column, expression), mode="eval").body


def evaluate(node, cell):
    if isinstance(node, ast.Name):
        return cell(node.id)
    if isinstance(node, ast.Constant) and type(node.value) in (int, float):
        return node.value
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.USub):
        value = evaluate(node.operand, cell)
        return None if value is None else neg(value)
    if isinstance(node, ast.BinOp) and type(node.op) in BINARY:
        left, right = evaluate(node.left, cell), evaluate(node.right, cell)
        if left is None or right is None:
            return None
        try:
            value = BINARY[type(node.op)](left, right)
            return value if isfinite(value) else None
        except (ArithmeticError, TypeError):
            return None
    raise ValueError("Unsupported formula in the bundled reaction tables.")


def touchdown_schedule(tm):
    """Use the sheet's one-degree steps, 70 °C cap and up to 15 cycles."""
    terminal = tm - 5
    if terminal > 70:
        return None, terminal
    # Both the start and terminal temperatures require a cycle.
    steps = min(14, floor(70 - terminal + 1e-9))
    return terminal + steps, terminal


def _cycling_inputs(tool, edits, cells, issues):
    tm = number(edits.get("tm"))
    bp = number(edits.get("length"))
    valid_length = bp is not None and bp > 0 and bp.is_integer()
    seconds = (3 * int(bp) + 99) // 100 if valid_length else None
    if not valid_length and edits.get("length", "").strip():
        issues.append("Enter a positive whole fragment length in base pairs.")
    if tm is None and edits.get("tm", "").strip():
        issues.append("Enter a numeric fragment temperature.")
    if tool == "pcr":
        cells.setdefault("H15", display(tm))
        cells.setdefault("I16", display(seconds))
        return

    start, terminal = touchdown_schedule(tm) if tm is not None else (None, None)
    cells.setdefault("C5", display(start))
    cells.setdefault("C8", display(terminal))
    cells.setdefault("D6", display(seconds))
    cells.setdefault("D9", display(seconds))
    start, terminal = number(cells["C5"]), number(cells["C8"])
    if terminal is not None and terminal > 70:
        issues.append("The TD-PCR terminal temperature exceeds the workbook’s 70 °C limit.")
        cells["A4"] = ""
    elif start is not None and terminal is not None:
        steps = round(start - terminal)
        if start > 70 or steps > 14 or start < terminal or not isclose(start - terminal, steps, abs_tol=1e-8):
            issues.append("Use 1 °C steps from a start at or below 70 °C and allow up to 15 cycles, including the terminal cycle.")
            cells["A4"] = ""
        else:
            cells["A4"] = f"{steps + 1}×"


def _assembly_inputs(template, edits, cells, insert_count, issues):
    rows = template["rows"][:insert_count + 1]
    for row in template["rows"][insert_count + 1:]:
        for address in row:
            cells[address] = 0
    defaults = template["cells"]
    backbone = number(cells.get("D3"))
    for row in rows[1:]:
        amount_cell = row[3]
        ratio_cell = "ratio" + amount_cell[1:]
        if amount_cell in edits:
            amount = number(cells.get(amount_cell))
            cells[ratio_cell] = amount / backbone if amount is not None and backbone else None
        else:
            ratio = number(edits.get(ratio_cell, defaults[amount_cell] / defaults["D3"]))
            if (ratio is None or ratio < 0) and edits.get(ratio_cell, "").strip():
                issues.append(f"Enter a non-negative ratio for insert {int(amount_cell[1:]) - 3}.")
                ratio = None
            cells[ratio_cell] = ratio
            cells[amount_cell] = backbone * ratio if backbone is not None and ratio is not None and ratio >= 0 else None
    for row in rows:
        bp, stock = number(cells.get(row[2])), number(cells.get(row[5]))
        if bp == 0 and not cells.get(row[0]):
            cells[row[4]] = cells[row[6]] = cells[row[7]] = 0
            continue
        missing = []
        if bp is None or bp <= 0:
            cells[row[4]] = None
            missing.append("length (bp)")
        if stock is None or stock <= 0:
            missing.append("stock concentration (ng/µL)")
        if missing:
            cells[row[6]] = cells[row[7]] = None
            label = cells.get(row[0]) or cells[row[1]].capitalize()
            issues.append(f"{label} needs a positive {' and '.join(missing)}.")
    return rows


def reaction_table(tool, edits=None, insert_count=1):
    """Calculate a view of one table without altering its bundled defaults."""
    if not isinstance(tool, str) or tool not in TABLES:
        raise ValueError("Choose a Library Hub reaction tool.")
    template = TABLES[tool]
    edits = edits or {}
    if not isinstance(edits, dict) or any(not isinstance(value, str) for value in edits.values()):
        raise ValueError("Reaction inputs must be text values.")
    cells = dict(template["cells"])
    inputs = template["inputs"]
    issues = []
    for key, raw in edits.items():
        kind = inputs.get(key)
        if kind is None:
            continue
        if kind == "fragment":
            cells[key] = raw
            continue
        value = number(raw)
        if value is not None and kind not in {"temperature"} and value < 0:
            value = None
        if value is not None and kind == "integer" and not value.is_integer():
            value = None
        cells[key] = (ceil(value) if kind == "seconds" else raw) if value is not None else None
        if value is None and raw.strip():
            issues.append(f"Enter a valid {kind.replace('integer', 'whole number').replace('decimal', 'number')} in {key}.")

    rows = template["rows"]
    if template["mode"] == "assembly":
        if type(insert_count) is not int or not 1 <= insert_count < len(rows):
            raise ValueError(f"Choose between 1 and {len(rows) - 1} inserts.")
        rows = _assembly_inputs(template, edits, cells, insert_count, issues)
    if template["mode"] == "pcr":
        _cycling_inputs(tool, edits, cells, issues)

    @lru_cache
    def cell(address):
        value = cells.get(address)
        if isinstance(value, str) and value.startswith("="):
            return evaluate(formula(value), cell)
        return number(value)

    volume_columns, volume_settings = {
        "assembly": (("G", "H"), ("I6", "I9")),
        "mix": (("B", "C"), ("D6", "D8")),
    }.get(template["mode"], ((), ()))
    values = {}
    for address, value in cells.items():
        if isinstance(value, str) and value.startswith("="):
            value = cell(address)
        volume = address.startswith(volume_columns) or address in volume_settings
        values[address] = display(value, volume=volume)
    if template["mode"] == "assembly" and (water := cell("G13")) is not None and water < 0:
        issues.append("The DNA and reagents exceed the worksheet’s total reaction volume.")
    return {
        **{key: value for key, value in template.items() if key not in {"cells", "rows"}},
        "rows": rows, "values": values, "issues": list(dict.fromkeys(issues)),
        "maxInserts": len(template["rows"]) - 1 if template["mode"] == "assembly" else 0,
    }


def reaction_catalog(records):
    fragments, oligos = [], []
    for key, record in sorted(records.items()):
        fields = record["fields"]
        if record["kind"] == "pcr":
            fragments.append({
                "id": key, "code": record["id"], "number": fields.get("Fragment Number", ""),
                "length": display(number(fields.get("Expected Length"))),
                "concentration": display(number(fields.get("Final Concentration (ng/µL)"))),
                "temperature": display(number(fields.get("Tm"))),
                "extensionTime": display(number(fields.get("Extension Time (s)"))),
                "profile": fragment_profile(fields.get("Polymerase", "")),
                "forwardCode": catalog_id(fields.get("F-Primer")),
                "reverseCode": catalog_id(fields.get("R-Primer")),
            })
        elif record["kind"] == "oligo":
            annealing = normalize_oligo_parts(fields).get(OLIGO_SEQUENCE_PARTS[1])
            oligos.append({"code": record["id"], "sequence": annealing or None})
    return {"fragments": fragments, "oligos": oligos}


def pcr_metadata(tool, edits):
    if tool not in ("pcr", "td_pcr"):
        raise ValueError("Choose PCR or TD-PCR to update fragment settings.")
    table = reaction_table(tool, edits)
    if table["issues"]:
        raise ValueError(table["issues"][0])
    values = table["values"]
    if tool == "td_pcr" and number(values.get("C5")) is None:
        raise ValueError("Enter a TD-PCR start temperature to calculate its cycles.")
    temperature = number(values.get("H15" if tool == "pcr" else "C8"))
    seconds = number(values.get("I16" if tool == "pcr" else "D9"))
    if temperature is None or seconds is None or seconds <= 0 or not seconds.is_integer():
        raise ValueError("Enter the annealing temperature and positive whole-second extension time.")
    temperature += 5 if tool == "td_pcr" else 0
    return {"Tm": display(temperature), "Extension Time (s)": str(int(seconds))}
