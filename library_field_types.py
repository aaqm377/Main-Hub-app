"""Library table editors verified against the original Google Sheet export."""

from datetime import date
import re


def choice(*choices, allow_other=True):
    return {"kind": "choice", "choices": choices, "allowOther": allow_other}


def typed(kind, *markers):
    return {"kind": kind, "markers": markers}


PROJECT_CHOICES = choice("projAQM00R", "projAQM001", "projAQM002", "projAQM003")
HIGH_GC_BUFFER = "High GC Buffer"

# Fields without a rule are text, including workbook columns that store a value with its unit.
FIELD_TYPES = {
    "oligo": {
        "Box": typed("integer"),
        "Position": typed("integer"),
        "Type": choice("Primer", "Oligo Anneal", allow_other=False),
        "Project Code": PROJECT_CHOICES,
        "Description": choice(*(f"{direction}, {purpose}"
                                for purpose in ("backbone", "insert", "anneal", "sequencing")
                                for direction in ("Forward", "Reverse"))),
        "Assembly Type": choice("Gibson", "Golden Gate", "Sequencing"),
        "Cut Site": choice("BsaI", "Gibson", "Sequencing", "BsmBI", "SapI"),
        "Date Ordered": typed("date"),
    },
    "pcr": {
        "Fragment Code": typed("formula"),
        "Fragment Number": typed("number"),
        "Primers (F, R)": typed("formula"),
        "Fragment Type": choice("Backbone", "Insert", "Oligo Anneal"),
        "Polymerase": choice("Phusion", "KAPA", "TWIST"),
        "Buffer": choice("Buffer", HIGH_GC_BUFFER, "ReadyMix", "TWIST"),
        "Tm": typed("number", "--"),
        "Expected Length": typed("integer", "--"),
        "Extension Time (s)": typed("integer", "--"),
        "Reaction Volume (uL)": typed("number", "--"),
        "Final Concentration (ng/µL)": typed("number", "--"),
        "Date": typed("date", "--"),
    },
    "assembly": {
        "Number of Fragments": typed("integer"),
        "Type": choice("Golden Gate", "Gibson Assembly"),
        "Resistance": choice("AmpR", "CmR", "KanR"),
        "Project Code": PROJECT_CHOICES,
        "Date": typed("date", "SCRAPPED"),
    },
    "plasmid": {"Date": typed("date")},
    "strain": {
        "Box": typed("integer"),
        "Position": typed("integer"),
        "Host Strain": choice("MG1655", "NEB Stable", "Marionette_Wild", "DH10B", "BW25113", "DH5a"),
        "Resistance": choice("AmpR", "CmR", "KanR", "None", "AmpR/KanR"),
        "Date": typed("date"),
    },
    "colony": {
        "Number of Colonies": typed("integer"),
        "Polymerase": choice("Phusion", "KAPA", "Taq"),
        "Buffer": choice("Buffer", "ReadyMix", allow_other=False),
        "Tm": typed("number"),
        "Expected Length": typed("integer"),
        "Extension Time (s)": typed("formula"),
        "Reaction Volume (uL)": typed("number"),
        "Date": typed("date"),
    },
}

NUMBER = re.compile(r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?")
INTEGER = re.compile(r"[+-]?[0-9]+")


def validate_table_value(editor, value):
    if not value or editor is None or value in editor.get("markers", ()):
        return value
    kind = editor["kind"]
    if kind == "choice" and not editor["allowOther"] and value not in editor["choices"]:
        raise ValueError("Choose a value from the dropdown.")
    if kind == "date":
        try:
            if match := re.fullmatch(r"(\d{1,2})/(\d{1,2})/(\d{4})", value):
                month, day, year = map(int, match.groups())
                return date(year, month, day).isoformat()
            return date.fromisoformat(value).isoformat()
        except ValueError:
            raise ValueError("Enter a valid calendar date as YYYY-MM-DD or M/D/YYYY, or use the calendar.") from None
    if kind == "integer" and not INTEGER.fullmatch(value):
        raise ValueError("Enter a whole number.")
    if kind == "number" and not NUMBER.fullmatch(value):
        raise ValueError("Enter a number.")
    if kind in {"integer", "number"}:
        return value.removeprefix("+")
    return value
