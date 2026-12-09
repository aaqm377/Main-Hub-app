"""Read GenBank documents and connect annotated primers to existing Library records."""

from hashlib import sha256
import json
from pathlib import Path
import warnings

from library_catalog import CODE, OLIGO_SEQUENCE_PARTS, catalog_id


GENBANK_SUFFIXES = {".gb", ".gbk", ".genbank"}
PRIMER_FEATURE_TYPES = {"primer_bind", "primer", "primer_bind_..."}


def _oligo_summary(key, records):
    oligo = records[key]
    fields = oligo["fields"]
    return {"id": key, "code": oligo["id"], "name": oligo["title"],
            "overhang": fields.get(OLIGO_SEQUENCE_PARTS[0], ""),
            "annealing": fields.get(OLIGO_SEQUENCE_PARTS[1], "")}


def _annotation_oligo(qualifiers, records):
    identifiers = {
        catalog_id(match.group()).casefold()
        for field in ("label", "gene", "standard_name", "name", "note")
        for text in qualifiers.get(field, [])
        for match in CODE.finditer(text)
        if match["prefix"].lower() == "o"
    }
    if len(identifiers) != 1:
        return None
    key = next(iter(identifiers))
    return _oligo_summary(key, records) if records.get(key, {}).get("kind") == "oligo" else None


def _related_primers(template, records, links):
    if not template or records.get(template, {}).get("kind") not in {"assembly", "plasmid"}:
        return []
    templates = {template}
    for edge in links:
        if edge["label"] == "Registered plasmid" and template in (edge["source"], edge["target"]):
            templates.update((edge["source"], edge["target"]))
    fragment_keys = {
        edge["target"] for edge in links if edge["label"] == "PCR template" and edge["source"] in templates
    }
    primers = {}
    for edge in links:
        key, fragment = edge["source"], edge["target"]
        if fragment not in fragment_keys or edge["label"] not in {"Forward primer", "Reverse primer"}:
            continue
        primers.setdefault(key, []).append(
            {"id": fragment, "code": records[fragment]["id"], "role": edge["label"]}
        )
    return [
        {**_oligo_summary(key, records), "uses": sorted(primers[key], key=lambda use: (use["code"], use["role"]))}
        for key in sorted(primers)
    ]


def _location_segment(part, length):
    if part.ref:
        return None
    try:
        start, end = int(part.start), int(part.end)
    except (TypeError, ValueError):
        return None
    if not 0 <= start <= end <= length:
        return None
    return {"start": start, "end": end, "strand": part.strand}


def _feature_payload(feature, index, length, records):
    qualifiers = feature.qualifiers
    label = next((qualifiers[key][0] for key in ("label", "gene", "standard_name", "name", "product")
                  if qualifiers.get(key) and qualifiers[key][0]), feature.type)
    location = feature.location
    parts = location.parts if location is not None else ()
    spans = [_location_segment(part, length) for part in parts]
    is_primer = feature.type.casefold() in PRIMER_FEATURE_TYPES
    return annotation_payload(index, {
        "type": feature.type, "label": label, "qualifiers": qualifiers,
        "location": str(location) if location is not None else None,
        # Draw only placements whose full location can be resolved on this record.
        "segments": spans if all(span is not None for span in spans) else [],
        "isPrimer": is_primer,
        "oligo": _annotation_oligo(qualifiers, records) if is_primer else None,
    })


def annotation_payload(identifier, feature):
    identity = {key: value for key, value in feature.items() if key != "oligo"}
    key = sha256(json.dumps([identifier, identity], sort_keys=True, ensure_ascii=False).encode("utf-8")).hexdigest()
    return {"id": identifier, **feature, "annotationKey": key}


def _sequence_key(source, index, sequence, bases):
    identity = [str(source), index, sequence.id, sequence.annotations.get("topology"), bases]
    return sha256(json.dumps(identity, ensure_ascii=False).encode("utf-8")).hexdigest()


def read_genbank_document(path, template=None, records=None, links=()):
    """Return one or more local sequence records and their evidence-backed primer links."""
    source = Path(path).expanduser().resolve()
    if source.suffix.lower() not in GENBANK_SUFFIXES or not source.is_file():
        raise ValueError("Choose a local GenBank file (.gb, .gbk, or .genbank).")
    try:
        from Bio import BiopythonParserWarning
        from Bio import SeqIO
    except ImportError:
        raise ValueError("Update the Hub Pixi environment to install Biopython for the GenBank viewer.") from None

    records = records or {}
    molecules = []
    try:
        with warnings.catch_warnings(record=True) as notices:
            warnings.simplefilter("always", BiopythonParserWarning)
            with source.open(encoding="utf-8-sig", errors="replace") as handle:
                for index, sequence in enumerate(SeqIO.parse(handle, "genbank")):
                    length = len(sequence)
                    bases = str(sequence.seq).upper() if sequence.seq.defined else None
                    molecules.append({
                        "id": index, "name": sequence.name, "accession": sequence.id,
                        "description": sequence.description, "topology": sequence.annotations.get("topology"),
                        "length": length, "sequence": bases, "sequenceKey": _sequence_key(source, index, sequence, bases),
                        "features": [_feature_payload(feature, ordinal, length, records)
                                     for ordinal, feature in enumerate(sequence.features)],
                    })
    except (OSError, ValueError) as error:
        raise ValueError(f"Couldn’t read {source.name}. {error}") from None
    if not molecules:
        raise ValueError(f"{source.name} contains no readable GenBank records.")
    return {
        "filename": source.name, "records": molecules,
        "warnings": list(dict.fromkeys(str(notice.message) for notice in notices
                                      if issubclass(notice.category, BiopythonParserWarning))),
        "relatedPrimers": _related_primers(template, records, links),
    }


def current_sequence(path, sequence_key):
    records = read_genbank_document(path)["records"]
    record = next((record for record in records if record["sequenceKey"] == sequence_key), None)
    if not record or not record["sequence"]:
        raise ValueError("The sequence is unavailable or has changed. Reopen its GenBank file.")
    return record


def annotation_name(value):
    name = value.strip() if isinstance(value, str) else ""
    if not name or len(name) > 120 or any(character in name for character in "\r\n"):
        raise ValueError("Enter an annotation name of 1 to 120 characters on one line.")
    return name


def _annotation_region(record, selection):
    length = len(record["sequence"])
    circular = (record["topology"] or "").lower() == "circular"
    name = annotation_name(selection.get("name"))
    start, count = selection.get("start"), selection.get("count")
    if (type(start) is not int or type(count) is not int or not 0 <= start < length
            or not 1 <= count <= length or (not circular and start + count > length)):
        raise ValueError("Choose a valid sequence region.")
    return name, start, count, length


def _annotation_direction(selection, default=0):
    direction = selection.get("direction", default)
    if type(direction) is not int or direction not in (-1, 0, 1):
        raise ValueError("Choose an annotation direction.")
    return direction


def _annotation_segments(start, count, length, strand):
    end = start + count
    segments = [{"start": start, "end": min(end, length), "strand": strand}]
    if end > length:
        segments.append({"start": 0, "end": end - length, "strand": strand})
    return segments[::-1] if strand == -1 else segments


def sequence_annotation(record, selection):
    """Save the selected region as a named feature, with an optional strand."""
    name, start, count, length = _annotation_region(record, selection)
    direction = _annotation_direction(selection)
    return {
        "type": "misc_feature", "label": name, "location": None, "isPrimer": False, "oligo": None,
        "segments": _annotation_segments(start, count, length, direction), "qualifiers": {},
    }


def translation_annotation(record, selection):
    """Build a translation feature over just the complete codons in the selected frame."""
    from Bio.Seq import Seq

    name, start, count, length = _annotation_region(record, selection)
    strand, frame = selection.get("strand"), selection.get("frame")
    if type(strand) is not int or strand not in (-1, 1) or type(frame) is not int or not 0 <= frame <= 2:
        raise ValueError("Choose a valid strand and reading frame.")
    direction = _annotation_direction(selection, default=strand)
    coding_count = (count - frame) // 3 * 3
    if coding_count <= 0:
        raise ValueError("The selected frame has no complete codon.")
    offset = frame if strand == 1 else count - frame - coding_count
    coding_start = (start + offset) % length
    sequence = record["sequence"]
    end = coding_start + coding_count
    coding = (sequence[coding_start:end] + sequence[:max(0, end - length)]).replace("U", "T")
    # Match the viewer's ambiguity convention: any unresolved base gives an X.
    coding = "".join(base if base in "ACGT" else "N" for base in coding)
    if strand == -1:
        coding = str(Seq(coding).reverse_complement())
    codons = (coding[index:index + 3] for index in range(0, len(coding), 3))
    resolved = "".join(codon if "N" not in codon else "NNN" for codon in codons)
    return {
        "type": "translation", "label": name, "location": None, "isPrimer": False, "oligo": None,
        "segments": _annotation_segments(coding_start, coding_count, length, direction),
        "qualifiers": {"translation": [str(Seq(resolved).translate(table=1))], "reading_frame": [str(frame + 1)],
                       "transl_table": ["1"], "translation_strand": [str(strand)]},
    }


def restriction_sites(record):
    """Locate known recognition motifs and report catalogued cleavage boundaries."""
    from Bio.Restriction import AllEnzymes

    bases = record["sequence"]
    length = len(bases)
    circular = (record["topology"] or "").lower() == "circular"
    if circular:
        max_size = max(enzyme.size for enzyme in AllEnzymes)
        searchable = bases + bases[:max_size - 1]
    else:
        searchable = bases
    enzymes = []
    for enzyme in sorted(AllEnzymes, key=lambda item: str(item).casefold()):
        fwd1, rev1, fwd2, rev2, motif = enzyme.characteristic()
        sites = []
        for match in enzyme.compsite.finditer(searchable):
            start = match.start()
            if start >= length:
                break
            recognized = match.group(1) or match.group(2)
            size = len(recognized)
            if size > length or any(base not in "ACGT" for base in recognized):
                continue
            reverse = match.group(1) is None
            cuts = []
            for fwd, rev in ((fwd1, rev1), (fwd2, rev2)):
                if fwd is None or rev is None:
                    continue
                top, bottom = ((start - rev, start + size - fwd) if reverse
                               else (start + fwd, start + size + rev))
                if circular:
                    cuts.append({"forward": top % length, "reverse": bottom % length, "stagger": bottom - top})
                elif 0 < top < length and 0 < bottom < length:
                    cuts.append({"forward": top, "reverse": bottom, "stagger": bottom - top})
            sites.append({"start": start, "count": size, "strand": -1 if reverse else 1, "cuts": cuts})
        if sites:
            enzymes.append({"name": str(enzyme), "motif": motif, "sites": sites})
    return enzymes
