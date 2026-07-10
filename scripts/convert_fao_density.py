#!/usr/bin/env python3
"""Extracts the FAO/INFOODS Density Database v2.0 PDF tables into the compact
JSON the app bundles: food name + density (g/mL). Ranges ("0.56-0.72") become
their midpoint; duplicate names are averaged. Implausible values (outside
0.05–1.6 g/mL) and category-header rows are skipped.

    python3 scripts/convert_fao_density.py <density_DB_v2.pdf> VizNutrition3/Resources/FAODensityDatabase.json

Requires pdfplumber.
"""
import json
import re
import sys
from collections import defaultdict

import pdfplumber

NUM = re.compile(r"^\s*(\d+(?:[.,]\d+)?)\s*(?:[-–]\s*(\d+(?:[.,]\d+)?))?\s*$")


def parse_density(cell):
    if not cell:
        return None
    m = NUM.match(str(cell).replace(",", "."))
    if not m:
        return None
    lo = float(m.group(1))
    hi = float(m.group(2)) if m.group(2) else lo
    return (lo + hi) / 2


def main(src, dst):
    densities = defaultdict(list)
    with pdfplumber.open(src) as pdf:
        for page in pdf.pages:
            for table in page.extract_tables():
                for row in table:
                    cells = [str(c).strip() if c else "" for c in row]
                    name = next((c for c in cells[:3] if c and not NUM.match(c)), "")
                    if not name or "Density in g/ml" in " ".join(cells):
                        continue
                    # First plausible number after the name = mass/bulk density.
                    # (Specific gravity comes later in the row; taking the first
                    # hit prefers the density column.)
                    value = next(
                        (v for c in cells[cells.index(name) + 1:]
                         if (v := parse_density(c)) is not None),
                        None,
                    )
                    if value is None or not (0.05 <= value <= 1.6):
                        continue
                    densities[name].append(value)

    out = [
        {"name": name, "density": round(sum(vals) / len(vals), 3)}
        for name, vals in sorted(densities.items())
    ]
    with open(dst, "w") as f:
        json.dump(out, f, separators=(",", ":"))
    print(f"{len(out)} foods -> {dst}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
