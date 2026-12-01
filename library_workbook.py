"""Export a paste-ready snapshot in the freezer workbook's existing layout."""

from base64 import b64encode
from copy import copy
from datetime import date, datetime
from io import BytesIO
from math import isfinite

from openpyxl import load_workbook
from openpyxl.cell.rich_text import CellRichText, TextBlock
from openpyxl.cell.text import InlineFont
from openpyxl.worksheet.cell_range import CellRange

from library_catalog import (
    CATALOGS, LEGACY_OLIGO_BINDING, OLIGO_SEQUENCE, OLIGO_SEQUENCE_PARTS, catalog_id, cell_text, display_fields,
)
from library_field_types import FIELD_TYPES, HIGH_GC_BUFFER, INTEGER, NUMBER


def _set_value(cell, value, editor):
    if not value:
        cell.value = None
        return
    kind = editor.get("kind")
    converted = value
    if kind == "integer" and INTEGER.fullmatch(value):
        converted = int(value)
    elif kind == "number" and NUMBER.fullmatch(value) and isfinite(float(value)):
        converted = float(value)
    elif kind == "date":
        try:
            converted = datetime.fromisoformat(value) if "T" in value else date.fromisoformat(value)
            if isinstance(converted, datetime) and converted.tzinfo is not None:
                converted = value
        except ValueError:
            pass  # Preserve workbook markers and free-text dates.
    cell.value = converted
    if isinstance(converted, str):
        cell.data_type = "s"


def _columns(sheet, kind):
    catalog = CATALOGS[kind]
    canonical = {name.casefold(): name for name in catalog.fields}
    if kind == "oligo":
        canonical[LEGACY_OLIGO_BINDING.casefold()] = OLIGO_SEQUENCE_PARTS[1]
    result = {}
    for cell in sheet[1]:
        name = cell_text(cell.value)
        if name:
            result.setdefault(canonical.get(name.casefold(), name), cell.column)
    return result


def _extend_table(sheet, id_column, last_row, buffer_column):
    for table in sheet.tables.values():
        ref = CellRange(table.ref)
        if ref.min_row != 1 or not (ref.min_col <= id_column <= ref.max_col) or last_row <= ref.max_row:
            continue
        previous_end = ref.max_row
        ref.max_row = last_row
        table.ref = ref.coord
        if table.autoFilter is not None:
            table.autoFilter.ref = table.ref
        for validation in sheet.data_validations.dataValidation:
            for area in tuple(validation.ranges.ranges):
                if area.max_row == previous_end and ref.min_col <= area.min_col <= area.max_col <= ref.max_col:
                    validation.add(CellRange(min_col=area.min_col, max_col=area.max_col,
                                             min_row=previous_end + 1, max_row=last_row).coord)
    if buffer_column is None:
        return
    for validation in sheet.data_validations.dataValidation:
        options = validation.formula1 or ""
        if validation.type != "list" or not (options.startswith('"') and options.endswith('"')):
            continue
        if not any(area.min_col == area.max_col == buffer_column for area in validation.ranges.ranges):
            continue
        values = options[1:-1].split(",")
        if "Buffer" in values and HIGH_GC_BUFFER not in values:
            updated = options[:-1] + "," + HIGH_GC_BUFFER + '"'
            if len(updated) <= 255:
                validation.formula1 = updated


def _fill_catalog(sheet, kind, records):
    catalog = CATALOGS[kind]
    columns = _columns(sheet, kind)
    id_column = columns.get(catalog.id_field)
    if id_column is None:
        raise ValueError(f"{sheet.title} is missing its {catalog.id_field} column.")

    rows, last_row = {}, 1
    catalog_width = max(columns.values())
    for cells in sheet.iter_rows(min_row=2, max_col=catalog_width):
        if not any(cell.value is not None for cell in cells):
            continue
        last_row = cells[0].row
        key = catalog_id(cells[id_column - 1].value).casefold()
        if key:
            rows.setdefault(key, last_row)

    editors = FIELD_TYPES.get(kind, {})
    for record in records:
        row = rows.get(record["id"].casefold())
        if row is None:
            last_row += 1
            row = last_row
            for col in columns.values():
                cell = sheet.cell(row, col)
                if not cell.has_style and row > 2:
                    cell._style = copy(sheet.cell(row - 1, col)._style)
        fields, suffix = display_fields(record)
        fields = {**fields, catalog.id_field: record["id"]}
        for name, col in columns.items():
            if name not in fields:
                continue
            cell = sheet.cell(row, col)
            value = fields[name]
            if name == OLIGO_SEQUENCE and suffix and value.endswith(suffix):
                prefix = value[:-len(suffix)]
                parts = [prefix] if prefix else []
                parts.append(TextBlock(InlineFont(b=True), suffix))
                cell.value = CellRichText(parts)
            elif cell_text(cell.value) != value:
                _set_value(cell, value, editors.get(name, {}))

    _extend_table(sheet, id_column, last_row, columns.get("Buffer") if kind == "pcr" else None)


def export_workbook(template, records):
    """Populate supported catalog sheets without changing tab or header positions."""
    # Cached values make a portable snapshot for copying into the Drive workbook.
    workbook = load_workbook(template, data_only=True, rich_text=True)
    try:
        sheets = {sheet.title.casefold(): sheet for sheet in workbook}
        included, counted = 0, 0
        for kind, catalog in CATALOGS.items():
            if catalog.sheet is None:
                continue
            entries = [record for record in records.values() if record["kind"] == kind]
            sheet = sheets.get(catalog.sheet.casefold())
            if sheet is None:
                if entries:
                    raise ValueError(f"The template is missing {catalog.sheet}. Choose the full freezer workbook.")
                continue
            _fill_catalog(sheet, kind, entries)
            included += 1
            counted += len(entries)
        if not included:
            raise ValueError("Choose a workbook with freezer catalog tabs.")
        output = BytesIO()
        workbook.save(output)
        return {
            "filename": template.stem + "_export.xlsx",
            "data": b64encode(output.getvalue()).decode("ascii"),
            "templatePath": str(template),
            "rowCount": counted,
            "sheetCount": included,
        }
    finally:
        workbook.close()
