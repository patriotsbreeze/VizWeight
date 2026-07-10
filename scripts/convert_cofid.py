#!/usr/bin/env python3
"""Converts the CoFID 2021 xlsx (McCance & Widdowson) into the compact JSON the
app bundles: name + per-100g kcal/protein/carbs/fat/fiber only. The raw xlsx is
4.4 MB across 15 sheets; the app needs six numbers per food (~2,900 foods →
~350 KB). Run whenever the source dataset updates:

    python3 scripts/convert_cofid.py <cofid.xlsx> VizNutrition3/Resources/CoFIDNutrition.json

Requires openpyxl. 'Tr' (trace) → 0; 'N' (not determined) rows are kept with
nulls dropped unless kcal itself is missing, in which case the row is skipped.
"""
import json
import sys

import openpyxl

COLS = {  # 1.3 Proximates sheet, 0-based
    "name": 1,
    "protein": 9,
    "fat": 10,
    "carbs": 11,
    "kcal": 12,
    "fiber": 25,  # AOAC fibre (g)
}


def num(v):
    if v is None:
        return None
    s = str(v).strip()
    if s in ("Tr", "tr"):
        return 0.0
    try:
        return round(float(s), 2)
    except ValueError:
        return None  # 'N' = not determined


def main(src, dst):
    wb = openpyxl.load_workbook(src, read_only=True)
    ws = wb["1.3 Proximates"]
    out = []
    for row in ws.iter_rows(min_row=4, values_only=True):
        name = row[COLS["name"]]
        kcal = num(row[COLS["kcal"]])
        if not name or kcal is None:
            continue
        entry = {"name": str(name).strip(), "kcal": kcal}
        for key in ("protein", "carbs", "fat", "fiber"):
            v = num(row[COLS[key]])
            entry[key] = v if v is not None else 0.0
        out.append(entry)

    with open(dst, "w") as f:
        json.dump(out, f, separators=(",", ":"))
    print(f"{len(out)} foods -> {dst}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
