#!/usr/bin/env python3
"""Build VizNutrition3/Resources/SRRefuse.json — the USDA SR-28 refuse column.

Why this exists
---------------
`RefuseAdjustment` needs the inedible fraction of a whole scanned object. That
number is the SR-28 "Refuse_Pct" field, and it is NOT reachable any other way:

  * The FoodData Central API does not return it. Verified against
    /food/171688 (APPLES,RAW,WITH SKIN) — no refuse or yield field at any
    nesting depth, and `foodComponents` is empty.
  * FDC's own SR Legacy CSV export dropped the column too. None of its 19
    tables carry it; only 307 free-text `food_portion.modifier` strings so
    much as mention the word.
  * CoFID's "Edible proportion" is a different database on different
    conventions (grapefruit 0.29 vs SR's 0.50, lemon 0.36 vs 0.47) and has no
    row for egg, ginger or tomato.

So the value is read from the original SR28 ASCII release and joined onto FDC
ids, which is what the app actually has in hand after `NutritionService`
selects a row.

Inputs (both gitignored, under datasets/)
-----------------------------------------
  sr28abbr/ABBREV.txt
      SR28 abbreviated file. `^`-delimited, `~`-quoted, 53 fields.
      Field 1 = NDB_No, field 2 = Shrt_Desc, field 53 = Refuse_Pct.
      https://www.ars.usda.gov/ARSUserFiles/80400535/DATA/SR/SR28/dnload/sr28abbr.zip

  sr_legacy/FoodData_Central_sr_legacy_food_csv_2018-04/sr_legacy_food.csv
      FDC's fdc_id <-> NDB_number crosswalk.
      https://fdc.nal.usda.gov/fdc-datasets/FoodData_Central_sr_legacy_food_csv_2018-04.zip

Output
------
  VizNutrition3/Resources/SRRefuse.json
      [{"fdcId": 171688, "refuse": 0.10, "desc": "APPLES,RAW,WITH SKIN"}, ...]
      Only rows with refuse > 0 are emitted; anything absent means "no refuse",
      which is also the app's default, so the file stays small.

Run:  python3 scripts/convert_sr_refuse.py
"""

import csv
import io
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ABBREV = os.path.join(ROOT, "datasets", "sr28abbr", "ABBREV.txt")
CROSSWALK = os.path.join(
    ROOT, "datasets", "sr_legacy",
    "FoodData_Central_sr_legacy_food_csv_2018-04", "sr_legacy_food.csv")
OUT = os.path.join(ROOT, "VizNutrition3", "Resources", "SRRefuse.json")

# ABBREV.txt is fixed-layout: 53 ^-delimited fields, refuse last.
NDB_NO, SHRT_DESC, REFUSE_PCT, FIELD_COUNT = 0, 1, 52, 53


def load_refuse():
    """NDB number (leading zeros stripped) -> (description, refuse fraction)."""
    out = {}
    with io.open(ABBREV, encoding="latin-1") as fh:
        for line in fh:
            parts = [p.strip("~") for p in line.rstrip("\n").split("^")]
            if len(parts) < FIELD_COUNT:
                continue
            try:
                pct = float(parts[REFUSE_PCT] or 0)
            except ValueError:
                pct = 0.0
            out[parts[NDB_NO].lstrip("0")] = (parts[SHRT_DESC], pct / 100.0)
    return out


def load_crosswalk():
    """NDB number (leading zeros stripped) -> fdc_id (int)."""
    out = {}
    with io.open(CROSSWALK, encoding="utf-8") as fh:
        for row in csv.DictReader(fh):
            out[row["NDB_number"].lstrip("0")] = int(row["fdc_id"])
    return out


def main():
    for path in (ABBREV, CROSSWALK):
        if not os.path.exists(path):
            sys.exit("missing input: %s\n(see this file's docstring for the "
                     "download URLs; datasets/ is gitignored)" % path)

    refuse, crosswalk = load_refuse(), load_crosswalk()

    rows = []
    for ndb, (desc, frac) in refuse.items():
        if frac <= 0:
            continue
        fdc = crosswalk.get(ndb)
        if fdc is None:
            continue          # SR28 food that FDC did not carry forward
        rows.append({"fdcId": fdc, "refuse": round(frac, 4), "desc": desc})
    rows.sort(key=lambda r: r["fdcId"])

    with io.open(OUT, "w", encoding="utf-8") as fh:
        json.dump(rows, fh, separators=(",", ":"))
        fh.write("\n")

    unmatched = sum(1 for n, (_, f) in refuse.items()
                    if f > 0 and n not in crosswalk)
    print("ABBREV rows            : %d" % len(refuse))
    print("  with refuse > 0      : %d" % sum(1 for _, f in refuse.values() if f > 0))
    print("  no FDC crosswalk     : %d" % unmatched)
    print("emitted to SRRefuse.json: %d  (%.0f KB)"
          % (len(rows), os.path.getsize(OUT) / 1024))


if __name__ == "__main__":
    main()
