"""Read AlphaFold Server results directly from a ZIP without extracting it."""

import json
from math import isfinite
from pathlib import Path
import re
from zipfile import BadZipFile, ZipFile


MODEL_NAME = re.compile(r"(.+)_model_(\d+)\.cif$")
DISPLAY_CONFIDENCE = ("ptm", "iptm", "ranking_score")
RESULT_FIELDS = ("pae", "token_chain_ids", "token_res_ids")


def result_members(archive):
    models = {}
    prefix = None
    for member in archive.infolist():
        if not (match := MODEL_NAME.fullmatch(member.filename)):
            continue
        model_prefix, rank = match.groups()
        rank = int(rank)
        if (prefix is not None and model_prefix != prefix) or rank in models:
            raise ValueError("Choose a ZIP containing one AlphaFold Server result.")
        prefix = model_prefix
        models[rank] = member
    if not models:
        raise ValueError("The ZIP does not contain AlphaFold Server mmCIF models.")
    return prefix, models


def read_text(archive, member, limit):
    if isinstance(member, str):
        try:
            member = archive.getinfo(member)
        except KeyError:
            return None
    if member.file_size > limit:
        raise ValueError(f"{Path(member.filename).name} is too large to open in the viewer.")
    return archive.read(member).decode("utf-8")


def read_object(archive, name, limit):
    content = read_text(archive, name, limit)
    value = json.loads(content) if content is not None else {}
    if not isinstance(value, dict):
        raise ValueError(f"{Path(name).name} must contain a JSON object.")
    return value


def describe_result(archive, prefix, models):
    request = read_text(archive, f"{prefix}_job_request.json", 16 * 1024**2)
    job = json.loads(request) if request is not None else {}
    if isinstance(job, list):
        job = job[0] if len(job) == 1 else None
    if not isinstance(job, dict):
        raise ValueError("The ZIP does not contain a valid single-job request.")
    entities = []
    for entry in job.get("sequences", []):
        for kind, entity in entry.items():
            entities.append({
                "kind": kind, "count": entity.get("count", 1),
                "sequence": entity.get("sequence"), "identifier": entity.get("ligand") or entity.get("ion"),
            })
    return {"title": job.get("name") or Path(prefix).name, "ranks": sorted(models),
            "seeds": [str(seed) for seed in job.get("modelSeeds", [])], "entities": entities}


def read_model(archive, prefix, models, rank):
    if rank not in models:
        raise ValueError("That model rank is missing from this ZIP.")
    member = models[rank]
    full = read_object(archive, f"{prefix}_full_data_{rank}.json", 640 * 1024**2)
    summary = read_object(archive, f"{prefix}_summary_confidences_{rank}.json", 1024**2)
    confidence = {key: summary[key] for key in DISPLAY_CONFIDENCE
                  if type(summary.get(key)) in (float, int) and isfinite(summary[key])}
    if "pae" in full:
        matrix = full["pae"]
        chains, residues = (full.get(field) for field in RESULT_FIELDS[1:])
        if (not isinstance(matrix, list) or not matrix
                or not isinstance(chains, list) or not isinstance(residues, list)
                or len(matrix) != len(chains) or len(matrix) != len(residues)
                or any(not isinstance(row, list) or len(row) != len(matrix) for row in matrix)):
            raise ValueError("This model's PAE matrix does not match its chain and residue labels.")
    return {"filename": Path(member.filename).name,
            "cif": read_text(archive, member, 64 * 1024**2),
            "confidence": confidence,
            "paeJSON": json.dumps({key: full[key] for key in RESULT_FIELDS if key in full},
                                  separators=(",", ":"), allow_nan=False)}


def read_alphafold_result(path, rank=None):
    try:
        with ZipFile(Path(path)) as archive:
            prefix, models = result_members(archive)
            if rank is None:
                return {"alphafoldResult": describe_result(archive, prefix, models)}
            return {"alphafoldModel": read_model(archive, prefix, models, rank)}
    except BadZipFile as error:
        raise ValueError("Choose a readable AlphaFold Server results ZIP.") from error
