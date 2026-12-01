"""Thermo Fisher v4 primer temperature calculations and lab run checks."""

from decimal import Decimal, ROUND_HALF_UP
from math import isfinite, log, log10


# Matched DNA nearest-neighbor enthalpy (cal/mol) and entropy (cal/mol/K).
# Thermo Fisher's public v4 seqanalyzer uses these three parameter sets.
BRESLAUER = {
    "AA": (-9100, -24.0), "AC": (-6500, -17.3), "AG": (-7800, -20.8), "AT": (-8600, -23.9),
    "CA": (-5800, -12.9), "CC": (-11000, -26.6), "CG": (-11900, -27.8), "CT": (-7800, -20.8),
    "GA": (-5600, -13.5), "GC": (-11100, -26.7), "GG": (-11000, -26.6), "GT": (-6500, -17.3),
    "TA": (-6000, -16.9), "TC": (-5600, -13.5), "TG": (-5800, -12.9), "TT": (-9100, -24.0),
}
ALLAWI_1997 = {
    "AA": (-7900, -22.2), "AC": (-8400, -22.4), "AG": (-7800, -21.0), "AT": (-7200, -20.4),
    "CA": (-8500, -22.7), "CC": (-8000, -19.9), "CG": (-10600, -27.2), "CT": (-7800, -21.0),
    "GA": (-8200, -22.2), "GC": (-9800, -24.4), "GG": (-8000, -19.9), "GT": (-8400, -22.4),
    "TA": (-7200, -21.3), "TC": (-8200, -22.2), "TG": (-8500, -22.7), "TT": (-7900, -22.2),
}
SANTALUCIA_1996 = {
    "AA": (-8400, -23.6), "AC": (-8600, -23.0), "AG": (-6100, -16.1), "AT": (-6500, -18.8),
    "CA": (-7400, -19.3), "CC": (-6700, -15.6), "CG": (-10100, -25.5), "CT": (-6100, -16.1),
    "GA": (-7700, -20.3), "GC": (-11100, -28.4), "GG": (-6700, -15.6), "GT": (-8600, -23.0),
    "TA": (-6300, -18.5), "TC": (-7700, -20.3), "TG": (-7400, -19.3), "TT": (-8400, -23.6),
}

GAS_CONSTANT = 1.9872
DEFAULT_CONCENTRATION = 0.5  # µM per primer, as on the Thermo Fisher page.

FRAGMENT_PROFILES = {
    "phusion": "phusion",
    "phire": "phusion",
    "phusion or phire": "phusion",
    "phusion dna polymerase": "phusion",
    "phire dna polymerase": "phusion",
    "phusion or phire dna polymerase": "phusion",
    "platinum superfi": "superfi",
    "platinum superfi dna polymerase": "superfi",
    "dreamtaq": "taq",
    "dreamtaq dna polymerase": "taq",
    "taq": "taq",
    "taq dna polymerase": "taq",
}


def fragment_profile(polymerase):
    return FRAGMENT_PROFILES.get(" ".join(polymerase.casefold().split()))


def annealing_sequence(value, label):
    sequence = "".join(value.upper().split()) if isinstance(value, str) else ""
    if len(sequence) < 2 or set(sequence) - set("ACGT"):
        raise ValueError(f"{label} needs an annealing sequence with at least two bases, using only A, C, G, and T.")
    return sequence


def _neighbor_sums(sequence, table, initiation):
    enthalpy, entropy = initiation
    for first, second in zip(sequence, sequence[1:]):
        dh, ds = table[first + second]
        enthalpy += dh
        entropy += ds
    return enthalpy, entropy


def _clip_tm(value):
    return min(max(value, 0), 95)


def _phusion_tm(sequence, log_molar):
    dh, ds = _neighbor_sums(sequence, BRESLAUER, (-3400, -12.4))
    # The website keeps its salt input hidden at 50 mM.
    return _clip_tm(dh / (ds + GAS_CONSTANT * (log_molar - log(160))) + 16.6 * log10(0.05) - 273.15)


def _superfi_tm(sequence, log_molar):
    terminal_at = sum(base in "AT" for base in (sequence[0], sequence[-1]))
    initiation = (2300 * terminal_at + 100 * (2 - terminal_at), 4.1 * terminal_at - 2.8 * (2 - terminal_at))
    dh, ds = _neighbor_sums(sequence, ALLAWI_1997, initiation)
    base_tm = dh / (ds + GAS_CONSTANT * (log_molar - log(4))) + 16.6 * log10(0.215273974689348) - 273.15
    return _clip_tm((base_tm + 3) * 0.9376798568 + 4.5185404499)


def _taq_tm(sequence):
    dh, ds = _neighbor_sums(sequence, SANTALUCIA_1996, (0, 0))
    # This profile fixes effective salt and the concentration term.
    ds += 0.368 * (len(sequence) - 1) * log(0.15527397)
    base_tm = _clip_tm(dh / (ds - GAS_CONSTANT * 15.894952) - 273.15)
    length_adjustment = 3 if len(sequence) >= 21 else 0
    return (base_tm + length_adjustment) * 0.9085395477132917 - 3.707388372789194


def _displayed_temperature(value):
    return Decimal.from_float(value).quantize(Decimal("0.1"), rounding=ROUND_HALF_UP)


def _run_checks(forward_tm, reverse_tm, pair_tm):
    tm_gap = abs(_displayed_temperature(forward_tm) - _displayed_temperature(reverse_tm))
    displayed_pair = _displayed_temperature(pair_tm)
    if tm_gap > 5:
        return float(tm_gap), "rejected", None
    if displayed_pair > 69:
        return float(tm_gap), "twoStep", 72.0
    return float(tm_gap), "standard", float(displayed_pair)


def calculate_pair(profile, forward, reverse, concentration=DEFAULT_CONCENTRATION):
    """Return each primer's Tm and GC content, the model's pair temperature, and lab run checks."""
    if profile not in ("phusion", "superfi", "taq"):
        raise ValueError("Choose a supported polymerase profile.")
    sequences = (annealing_sequence(forward, "Forward primer"), annealing_sequence(reverse, "Reverse primer"))
    short_primer = min(map(len, sequences)) < 21
    if profile == "taq":
        forward_tm, reverse_tm = map(_taq_tm, sequences)
        adjustment = 0
    else:
        try:
            micromolar = float(concentration)
        except (TypeError, ValueError, OverflowError):
            micromolar = 0
        if not isfinite(micromolar) or micromolar <= 0:
            raise ValueError("Enter a finite, positive primer concentration in µM.")
        log_molar = log(micromolar) - log(1e6)
        model = _phusion_tm if profile == "phusion" else _superfi_tm
        forward_tm, reverse_tm = (model(sequence, log_molar) for sequence in sequences)
        adjustment = 3 if profile == "phusion" and not short_primer else 0
    pair_tm = min(min(forward_tm, reverse_tm) + adjustment, 72)
    tm_gap, run_setup, run_temperature = _run_checks(forward_tm, reverse_tm, pair_tm)
    forward_gc, reverse_gc = (100 * (seq.count("G") + seq.count("C")) / len(seq) for seq in sequences)
    return {
        "forwardTm": forward_tm, "reverseTm": reverse_tm, "annealingTemperature": pair_tm,
        "forwardGcPercent": forward_gc, "reverseGcPercent": reverse_gc,
        "primerTmGap": tm_gap, "runSetup": run_setup, "runTemperature": run_temperature,
        "highGcBufferSuggested": max(forward_gc, reverse_gc) > 60,
    }
