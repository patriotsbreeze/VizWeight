#!/usr/bin/env python3
"""
audit_volume_bias.py -- offline audit of the LiDAR volume estimator against the
kitchen scale, using the density priors the app ACTUALLY multiplied volume by
(Track D1 of the 2026-09-18 plan). Read-only; needs only openpyxl (no pandas).

    python3 scripts/audit_volume_bias.py --out validation_data/audit_volume_bias_091826.md
    python3 scripts/audit_volume_bias.py --all-sessions --out validation_data/audit_volume_bias_091826_all_sessions.md
    python3 scripts/audit_volume_bias.py --head-noun-gate            # sensitivity run
    python3 scripts/audit_volume_bias.py --selftest                  # pins the matcher port + helpers
    python3 scripts/audit_volume_bias.py --literature-template > lit.json   # skeleton to fill in

INPUTS (read-only; the workbooks are untracked, only this script is tracked)
  default          validation_data/082126_newest_build_viznutrition_data.xlsx, sheet Measurements
                   (Date, Method, Mode taken, Source, Meal, Food, Actual grams, Predicted grams,
                   ..., Volume estimate (cm3)); 80 usable rows on 07/31, 08/07, 08/14.
  --all-sessions   validation_data/081426_combined_viznutrition_data.xlsx (column "Mode";
                   5 sessions 07/17-08/14; 152 usable rows incl. 18 "top + side (with weight)").
  The mode column is the first header starting with "Mode". Rows whose Date is not a date
  and SnapCalorie rows are skipped. Rows without a positive Actual or Volume are skipped
  and counted.

DUPLICATE COPIES (one measurement exported twice)
  Usable rows that share (date, meal, volume to 0.001 cm3, actual grams to 0.001) with an
  earlier row are the SAME physical measurement, whatever the food string says (a workbook
  can carry a photo-only capture a second time as an "h2 hybrid" row under a different
  Source, sometimes with a re-typed food label such as "Raw Kiwi" vs "Raw Golden Kiwi").
  The first copy is kept (photo_only preferred, then sheet order); the copies are listed in
  the inventory with their Source column and dropped from EVERY table, so no date x arm
  group is scored twice on the same numbers.

CLASSIFICATION (per row, from the mode string)
  arm   = photo_only if "photo only" in mode else with_weight
  code  = new if "new code" or "h2" in mode else old
  kind  = top_side            "top + side" (07/17 only)
          support_base        photo-only or "h2 hybrid" (per-item local support base)
          legacy_global_plane as-run with-weight top+45 (global table plane)
  The same capture can carry a different mode string in another workbook; when the other
  known workbook is present the report cross-checks arm/code/kind of every shared row.

PRIOR PER ROW (first hit wins; the source is recorded on every row)
  (1) literature   --literature path.json: independent measured densities with a provenance
                   string per entry (FAO/INFOODS or cited literature). Format, either shape:
                     [{"food": "Raw Peach", "density": 0.96, "provenance": "FAO/INFOODS v2 ..."}, ...]
                     {"Raw Peach": {"density": 0.96, "provenance": "..."}, ...}
                   Keys match the workbook Food text (case/whitespace-insensitive). Entries
                   without a provenance string or with a density outside (0, 5] are rejected.
  (2) app_implied  Predicted / Volume, ONLY for old-code photo-only rows (old code had no
                   Gemini fusion, so Predicted = V x rho exactly up to quantisation: BOTH
                   Predicted and Volume are integers in the workbooks, so |P/V - rho| can reach
                   0.5 (1 + rho) / V -- about +-5 % at V = 18 cm3, never "exact"). Dead in the
                   default workbook. These rows collapse to Actual/Predicted and are EXCLUDED
                   from Table 2. This is also the only cross-check of the ported matcher against
                   real app output: agree = |P/V - port| within that bound, no other tolerance.
  (2b) app_implied(same-date)
                   When (2) exists on date D for food F and its value disagrees with the
                   port's prior for F by more than the quantisation bound above, the app
                   demonstrably used a network-tier density that day, so the port's value is
                   not what V was multiplied by on ANY row of (D, F). The same-date value
                   (median over the (2) rows) REPLACES the prior on every other row of (D, F).
                   Such rows stay in Table 2 -- the prior is observed from the app's own
                   output, not inferred by the port -- and the report repeats the verdict
                   without them. Within the bound the port's prior is kept, marked confirmed.
  (3) curated      faithful port of DensityDatabaseService.match over
                   VizWeight/Resources/FoodDensityDatabase.json (54 entries + aliases):
                   exact-name shortcut; tokenise on non-alphanumerics; head noun = last token
                   that is not a state word (raw/fresh/cooked/steamed/grilled/fried/roasted/
                   boiled/baked/sliced/diced/chopped/whole/peeled); score = 100 x headHit +
                   token overlap; tie -> longer term; first-better-wins. No head-noun
                   requirement (the app's curated tier has none), so the winner may share
                   only a modifier word -- flagged modifier-only and EXCLUDED from Table 2.
  (4) fao          same matcher with requireHeadNoun over FAODensityDatabase.json rows
                   filtered to 0.1-1.4 g/cm3 (as loadDatabase does).
  (5) fallback     port of fallbackEntry (salad/green/leaf 0.25; soup/broth/liquid 1.02;
                   meat/fish/protein 1.02; rice/grain/cereal 0.75; else 0.90), flagged
                   "network?" because the Aqua-Calc and USDA tiers sit between (4) and (5)
                   in the app and cannot be replayed offline. EXCLUDED from Table 2.
  CREDIBLE HEAD NOUN (Table-2 admission only; the matcher port is untouched). A head-noun
  hit qualifies only when the matched entry names the SAME food:
    curated  the (plural-stripped) head noun is a token of the entry NAME ("tomatoes" ->
             "tomato raw"), or the matched alias is a multi-word phrase wholly present in the
             food name ("corn on the cob" -> "corn cooked"). An alias that merely shares the
             head token is an ALIAS COLLISION ("Tortilla Chips" -> "french fries" via "chips").
    fao      the head noun must be the head (last token) of the entry's primary comma
             segment: "Peach, raw" yes; "Juice, apple, grape and pear blend, ..." no;
             "Peach liqueur" / "Mango nectar, canned" no.
    KNOWN_COLLISIONS is a short reviewed deny-list on top of the structural rule.
  Alias-collision rows are listed in Table 1 and EXCLUDED from Table 2; the verdict is
  repeated with them admitted so the effect is visible.
  --head-noun-gate applies requireHeadNoun to the curated tier too (the Follow-up #1 fix)
                   as a sensitivity run; modifier-only rows then fall through to (4)/(5).
  The harness constants in scripts/simulate_photoonly_fusion.py (SESSION_0731) are NOT
  independent priors -- they equal Predicted/Volume of 07/31 rows -- and appear only as a
  diagnostic column (harness_rho), never as a Table-2 prior. That comparison is meaningful
  only on old-code photo-only rows (on new-code rows Predicted is post-fusion), and the
  diagnostic says whether any such rows exist. The harness file is untracked, like the
  workbooks; when it is absent the harness_rho column is simply empty.
  Every key table (literature, harness) gets a startup check that REPORTS unmatched keys
  and continues; nothing aborts on a spelling mismatch.

PER ROW
  implied   = Actual / Volume                                   [g/cm3]
  ratio     = implied / prior = Actual / (Volume x prior)
              1.0  -> V x rho reproduces the scale
              < 1  -> V x rho OVER-estimates mass = volume over-read (if the prior is right)
              > 1  -> volume under-read
  log-ratio, size bucket (small < 50 cm3, medium 50-< --medium-max (200), large >= that),
  impossible = implied > 1.4 or < 0.1 (outside any real food's density band).
  item      = (date, food, actual grams): the physical thing on the plate. One egg captured
              at five volumes is five rows but one item.

REPORT (markdown to stdout and --out)
  Inventory  row counts, duplicate copies dropped, density-data provenance (git dates of the
             curated JSON, the FAO JSON and the matcher vs the earliest session), and the
             cross-workbook classification check.
  Table 1    matcher collisions: prior-source counts over distinct rows, modifier-only rows,
             alias collisions, same-date replacements, app-implied cross-check of the port.
  Table 2    volume verdict over rows whose prior is literature, a credible head-noun-hit
             curated/FAO match, or a same-date app-implied density ONLY, n stated per group,
             with sensitivity lines for each admission rule. Then tables by arm x code x kind,
             date x arm, (food, arm), size bucket, worst-20, harness diagnostic, gate sensitivity.
  Stats      n rows, distinct items, median ratio, geo-mean over rows (signed bias), geo-mean
             over items (each item's log-ratios averaged first, so the headline is not driven
             by whichever item was photographed most often), median |ratio-1|, impossible count.
  --csv      optional per-row dump incl. dropped duplicates (never defaulted into validation_data/).

PASS/FAIL RULE (Table 2 rows only; scored on the per-row geo-mean, the per-item value is
printed beside every scored number and the report says when the two would call differently)
  fine   = ALL of
           (a) geometric-mean ratio within [0.85, 1.15] overall and for EVERY date x arm
               group with n >= --min-group-n (default 3; smaller groups are listed, unscored);
           (b) overall median |ratio - 1| < 0.25;
           (c) overall impossible rows < 5 %;
           (d) no size trend: every size bucket with n >= --min-group-n has its geo-mean
               within [0.85, 1.15].
  biased = any check fails; the report names the failing checks and the direction
           (over-read when geo-mean < 1, under-read when > 1).
  inconclusive = fewer than --min-group-n Table-2 rows in total.
  No conclusion is hard-coded anywhere in this file; the verdict is computed from the rows.
"""

import argparse
import collections
import csv
import datetime as dt
import json
import math
import re
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    import openpyxl
except ImportError:  # pragma: no cover
    sys.exit("audit_volume_bias.py needs openpyxl (python3 -m pip install openpyxl). pandas is not required.")

REPO = Path(__file__).resolve().parent.parent
DEFAULT_WORKBOOK = REPO / "validation_data" / "082126_newest_build_viznutrition_data.xlsx"
ALL_SESSIONS_WORKBOOK = REPO / "validation_data" / "081426_combined_viznutrition_data.xlsx"
CURATED_JSON = REPO / "VizWeight" / "Resources" / "FoodDensityDatabase.json"
FAO_JSON = REPO / "VizWeight" / "Resources" / "FAODensityDatabase.json"
MATCHER_SWIFT = REPO / "VizWeight" / "Services" / "DensityDatabaseService.swift"
HARNESS_PY = REPO / "scripts" / "simulate_photoonly_fusion.py"
SHEET = "Measurements"

GEO_BAND = (0.85, 1.15)
MED_ABS_DEV_MAX = 0.25
IMPOSSIBLE_FRAC_MAX = 0.05
IMPLIED_MIN, IMPLIED_MAX = 0.1, 1.4
SMALL_MAX_CM3 = 50.0
DEFAULT_MEDIUM_MAX = 200.0
DEFAULT_MIN_GROUP_N = 3

# ---------------------------------------------------------------------------
# Faithful port of DensityDatabaseService.match (DensityDatabaseService.swift:96-162)
# ---------------------------------------------------------------------------

# DensityDatabaseService.stateWords (:96-99)
STATE_WORDS = frozenset([
    "raw", "fresh", "cooked", "steamed", "grilled", "fried", "roasted",
    "boiled", "baked", "sliced", "diced", "chopped", "whole", "peeled",
])


def tokenize(s):
    """s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter{!isEmpty}"""
    out, cur = [], []
    for ch in s.lower():
        if ch.isalnum():
            cur.append(ch)
        elif cur:
            out.append("".join(cur))
            cur = []
    if cur:
        out.append("".join(cur))
    return out


class Entry:
    __slots__ = ("name", "density", "aliases", "tier")

    def __init__(self, name, density, aliases, tier):
        self.name, self.density, self.aliases, self.tier = name, float(density), list(aliases or []), tier


class Match:
    __slots__ = ("entry", "head", "head_hit", "exact", "term", "score", "query")

    def __init__(self, entry, head, head_hit, exact, term, score, query):
        self.entry, self.head, self.head_hit, self.exact = entry, head, head_hit, exact
        self.term, self.score, self.query = term, score, query


def head_noun(query_tokens):
    """queryTokens.last(where: { !stateWords.contains($0) }) ?? queryTokens.last"""
    for t in reversed(query_tokens):
        if t not in STATE_WORDS:
            return t
    return query_tokens[-1] if query_tokens else None


def match(food_name, entries, require_head_noun=False):
    """Mirror of `match(_:in:requireHeadNoun:)` -- same shortcut, tokenisation, head noun,
    scoring (100 x headHit + overlap, overlap counted over query tokens incl. repeats),
    tie-break on longer term, and first-better-wins iteration order."""
    lower = food_name.lower()
    q = tokenize(lower)
    for e in entries:  # list.first(where: name.lowercased() == lower)
        if e.name.lower() == lower:
            return Match(e, None, True, True, e.name, None, q)
    if not q:
        return None
    head = head_noun(q)
    best, best_score, best_len = None, 0, 0
    for e in entries:
        for term in [e.name] + e.aliases:
            tt = set(tokenize(term))
            overlap = sum(1 for t in q if t in tt)
            if overlap == 0:
                continue
            head_hit = head is not None and head in tt
            if require_head_noun and not head_hit:
                continue
            score = (100 if head_hit else 0) + overlap
            length = len(term)
            better = score > best_score or (score == best_score and length > best_len)
            if best is None or better:
                best = Match(e, head, head_hit, False, term, score, q)
                best_score, best_len = score, length
    return best


def is_plausible(d):
    """isPlausibleFoodDensity (:166-168)"""
    return 0.1 <= d <= 1.4


def fallback_entry(name):
    """fallbackEntry(for:) (:351-366) -> (density_mean, keyword class)"""
    lower = name.lower()
    if any(k in lower for k in ("salad", "green", "leaf")):
        return 0.25, "salad/green/leaf"
    if any(k in lower for k in ("soup", "broth", "liquid")):
        return 1.02, "soup/broth/liquid"
    if any(k in lower for k in ("meat", "fish", "protein")):
        return 1.02, "meat/fish/protein"
    if any(k in lower for k in ("rice", "grain", "cereal")):
        return 0.75, "rice/grain/cereal"
    return 0.90, "default"


def load_curated(path=CURATED_JSON):
    with open(path) as f:
        rows = json.load(f)
    return [Entry(r["name"], r["density_mean"], r.get("aliases"), "curated") for r in rows]


def load_fao(path=FAO_JSON):
    with open(path) as f:
        rows = json.load(f)
    # loadDatabase: .filter { isPlausibleFoodDensity($0.density) }.map { makeEntry(...) }
    return [Entry(r["name"], r["density"], None, "fao") for r in rows if is_plausible(float(r["density"]))]


# ---------------------------------------------------------------------------
# Credible-head gate (Table-2 admission only -- NOT part of the matcher port)
# ---------------------------------------------------------------------------

def norm_key(s):
    return " ".join(str(s).lower().split())


# Reviewed deny-list of (food as identified, matched entry name), both normalised. The
# structural rule below already catches these two; the list pins them so a future change to
# the rule or the databases cannot silently re-admit a known collision.
KNOWN_COLLISIONS = frozenset([
    ("tortilla chips", "french fries"),
    ("asian pear", "juice, apple, grape and pear blend, with added ascorbic acid and calcium"),
])


def stem(t):
    """Light plural stripping for the credible-head check only (never used by the matcher
    port): cherries -> cherry, tomatoes -> tomato, peaches -> peach, grapes -> grape,
    chips -> chip, fries -> fry; egg, cob, glass unchanged."""
    if len(t) > 4 and t.endswith("ies"):
        return t[:-3] + "y"
    if len(t) > 4 and t.endswith(("oes", "ches", "shes", "sses", "xes")):
        return t[:-2]
    if len(t) > 3 and t.endswith("s") and not t.endswith("ss"):
        return t[:-1]
    return t


def credible_head(food, m):
    """(credible, reason): does a head-noun hit name the SAME food as the matched entry?
    The matcher accepts any alias token as a head hit ("chips" is an alias of french fries,
    "pear" occurs in a juice blend); Table 2 needs a density for the food itself."""
    credible, reason = _credible_head_structural(m)
    denied = (norm_key(food), norm_key(m.entry.name)) in KNOWN_COLLISIONS
    if denied and credible:
        return False, "reviewed collision (KNOWN_COLLISIONS) although the structural rule passes"
    if denied:
        return False, reason + " [also on KNOWN_COLLISIONS]"
    return credible, reason


def _credible_head_structural(m):
    if m.exact:
        return True, "exact name"
    if not m.head_hit:
        return False, "no head-noun hit"
    h = stem(m.head)
    if m.entry.tier == "curated":
        if h in {stem(t) for t in tokenize(m.entry.name)}:
            return True, "head noun is a token of the entry name"
        tt = tokenize(m.term)
        if len(tt) >= 2 and m.head in tt and set(tt) <= set(m.query):
            return True, f"alias phrase '{m.term}' is wholly present in the food name"
        return False, f"alias collision: '{m.term}' shares the head token but the entry is '{m.entry.name}'"
    first = tokenize(m.entry.name.split(",")[0])
    if first and stem(first[-1]) == h:
        return True, "head noun heads the FAO entry's primary segment"
    seg = " ".join(m.entry.name.split(",")[0].split())
    return False, f"alias collision: FAO primary segment '{seg}' is headed by '{first[-1] if first else '-'}', not '{m.head}'"


# ---------------------------------------------------------------------------
# Key tables: literature (optional) and harness constants (diagnostic only)
# ---------------------------------------------------------------------------

def load_literature(path):
    """Returns ({norm food -> (density, provenance)}, [rejection messages])."""
    with open(path) as f:
        raw = json.load(f)
    items = []
    if isinstance(raw, dict):
        for k, v in raw.items():
            if isinstance(v, dict):
                items.append(dict(v, food=k))
            else:
                items.append({"food": k, "density": v})
    elif isinstance(raw, list):
        items = [dict(x) for x in raw if isinstance(x, dict)]
    else:
        return {}, [f"literature file {path}: top level must be a list or an object"]
    table, rejected = {}, []
    for it in items:
        food = it.get("food") or it.get("name") or it.get("key")
        dens = it.get("density")
        prov = it.get("provenance")
        if not food:
            rejected.append(f"entry without food key: {it}")
            continue
        try:
            dens = float(dens)
        except (TypeError, ValueError):
            rejected.append(f"'{food}': density is not a number ({dens!r}) -- skipped")
            continue
        if not (0 < dens <= 5):
            rejected.append(f"'{food}': density {dens} outside (0, 5] -- skipped")
            continue
        if not isinstance(prov, str) or not prov.strip():
            rejected.append(f"'{food}': no provenance string -- skipped (every literature entry needs one)")
            continue
        table[norm_key(food)] = (dens, prov.strip())
    return table, rejected


HARNESS_RE = re.compile(r'dict\(\s*f="([^"]+)"\s*,\s*a=([\d.]+)\s*,\s*v=(\d+)\s*,\s*rho=([\d.]+)')


def load_harness_constants(path=HARNESS_PY):
    """Regex-parse SESSION_0731 (the module imports pandas at import time, so it cannot be
    imported here). Returns {norm food -> rho}. Diagnostic only."""
    try:
        text = Path(path).read_text()
    except OSError:
        return {}
    start = text.find("SESSION_0731")
    if start < 0:
        return {}
    table = {}
    for m in HARNESS_RE.finditer(text, start):
        table.setdefault(norm_key(m.group(1)), float(m.group(4)))
    return table


def key_check(label, table, foods_present):
    """Report which keys of a table are absent from the workbook. Never aborts."""
    present = {norm_key(f) for f in foods_present}
    unmatched = sorted(k for k in table if k not in present)
    matched = len(table) - len(unmatched)
    msg = f"{label}: {len(table)} keys, {matched} matched a workbook food"
    if unmatched:
        msg += "; UNMATCHED (reported, continuing): " + ", ".join(repr(k) for k in unmatched)
    return msg, unmatched


# ---------------------------------------------------------------------------
# Provenance of the replayed density data (computed, never asserted)
# ---------------------------------------------------------------------------

PROVENANCE_FILES = [CURATED_JSON, FAO_JSON, MATCHER_SWIFT]


def git_last_commit_date(path):
    """(YYYY-MM-DD of the last commit changing path's content or None, has uncommitted changes).

    --follow tracks the file across the 2026-11-26 VizNutrition3/ -> VizWeight/ move,
    and --diff-filter=AM skips pure-rename commits, so the date is the last real edit."""
    try:
        log = subprocess.run(["git", "log", "-1", "--follow", "--diff-filter=AM", "--format=%cs",
                              "--", str(path)],
                             cwd=REPO, capture_output=True, text=True, timeout=15)
        status = subprocess.run(["git", "status", "--porcelain", "--", str(path)],
                                cwd=REPO, capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return None, False
    if log.returncode != 0:
        return None, False
    return (log.stdout.strip() or None), bool(status.stdout.strip())


def provenance_lines(rows):
    """Do the curated JSON, the FAO JSON and the matcher predate every session in the workbook?
    That is what makes the port a replay of the data the app actually had."""
    earliest = min(r.date for r in rows)
    parts, later, unknown, dirty = [], [], [], []
    for p in PROVENANCE_FILES:
        d, is_dirty = git_last_commit_date(p)
        parts.append(f"{p.name} {d or 'no git date'}{' (uncommitted changes)' if is_dirty else ''}")
        if d is None:
            unknown.append(p.name)
        elif d >= earliest:
            later.append(p.name)
        if is_dirty:
            dirty.append(p.name)
    line = "Density data the port replays (last commit): " + "; ".join(parts) + f". Earliest session in this workbook: {earliest}."
    if not later and not unknown and not dirty:
        line += " All three predate every session, so the port replays the curated/FAO data and matcher the app had on the day."
    else:
        if later:
            line += f" WARNING: {', '.join(later)} changed on or after the earliest session -- the replay may not match what the app had then."
        if dirty:
            line += f" WARNING: {', '.join(dirty)} has uncommitted changes."
        if unknown:
            line += f" (no git date for {', '.join(unknown)})"
    return [line]


# ---------------------------------------------------------------------------
# Workbook rows
# ---------------------------------------------------------------------------

def classify(mode):
    m = mode.lower()
    arm = "photo_only" if "photo only" in m else "with_weight"
    code = "new" if ("new code" in m or "h2" in m) else "old"
    if "top + side" in m or "top+side" in m:
        kind = "top_side"
    elif "photo only" in m or "h2 hybrid" in m:
        kind = "support_base"
    else:
        kind = "legacy_global_plane"
    return arm, code, kind


def as_date(v):
    if isinstance(v, dt.datetime):
        return v.strftime("%Y-%m-%d")
    if isinstance(v, dt.date):
        return v.strftime("%Y-%m-%d")
    if isinstance(v, str) and re.match(r"^\d{4}-\d{2}-\d{2}", v.strip()):
        return v.strip()[:10]
    return None


def as_num(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v)
    if isinstance(v, str):
        try:
            return float(v.strip().replace(",", ""))
        except ValueError:
            return None
    return None


class Row:
    pass


def make_row(index, date, mode, food, actual, volume, predicted=None, meal="", method="", source_wb=""):
    """One usable measurement. `index` is the sheet order (used to keep the first duplicate copy)."""
    row = Row()
    row.index, row.date, row.mode, row.method, row.food = index, date, mode, method, food
    row.meal, row.source_wb = meal, source_wb
    row.actual, row.predicted, row.volume = float(actual), predicted, float(volume)
    row.arm, row.code, row.kind = classify(mode)
    row.implied = row.actual / row.volume
    row.duplicate_of = None
    return row


def read_rows(path, sheet=SHEET):
    wb = openpyxl.load_workbook(path, data_only=True, read_only=True)
    if sheet not in wb.sheetnames:
        sys.exit(f"{path}: no sheet '{sheet}' (sheets: {wb.sheetnames})")
    ws = wb[sheet]
    it = ws.iter_rows(values_only=True)
    header = next(it, None)
    if header is None:
        sys.exit(f"{path}: sheet {sheet} is empty")
    hdr = [str(h).strip() if h is not None else "" for h in header]

    def find(pred, label, required=True):
        for i, h in enumerate(hdr):
            if pred(h):
                return i
        if required:
            sys.exit(f"{path.name}: no '{label}' column in sheet {sheet}; headers = {hdr}")
        return None

    i_date = find(lambda h: h.lower() == "date", "Date")
    i_mode = find(lambda h: h.startswith("Mode"), "Mode*")
    i_food = find(lambda h: h.lower() == "food", "Food")
    i_meal = find(lambda h: h.lower() == "meal", "Meal", required=False)
    i_method = find(lambda h: h.lower() == "method", "Method", required=False)
    i_source = find(lambda h: h.lower() == "source", "Source", required=False)
    i_actual = find(lambda h: h.lower().startswith("actual grams"), "Actual grams")
    i_pred = find(lambda h: h.lower().startswith("predicted grams"), "Predicted grams")
    i_vol = find(lambda h: h.lower().startswith("volume"), "Volume estimate (cm3)")

    rows, skipped = [], collections.Counter()
    total = 0
    for r in it:
        total += 1
        r = list(r) + [None] * (len(hdr) - len(r))
        date = as_date(r[i_date])
        if date is None:
            skipped["non-date row"] += 1
            continue
        mode = str(r[i_mode] or "").strip()
        method = str(r[i_method] or "").strip() if i_method is not None else ""
        if "snapcalorie" in (mode + " " + method).lower():
            skipped["snapcalorie row"] += 1
            continue
        food = str(r[i_food] or "").strip()
        actual, pred, vol = as_num(r[i_actual]), as_num(r[i_pred]), as_num(r[i_vol])
        if not food:
            skipped["no food name"] += 1
            continue
        if actual is None or actual <= 0 or vol is None or vol <= 0:
            skipped["no positive Actual/Volume"] += 1
            continue
        rows.append(make_row(len(rows), date, mode, food, actual, vol, pred,
                             meal=str(r[i_meal] or "").strip() if i_meal is not None else "",
                             method=method,
                             source_wb=str(r[i_source] or "").strip() if i_source is not None else ""))
    return rows, skipped, total, hdr[i_mode]


def dedup_key(r):
    """Identity of a physical measurement: the food string is deliberately NOT part of it
    (the same capture can be re-labelled between exports)."""
    return (r.date, r.meal, round(r.volume, 3), round(r.actual, 3))


def mark_duplicates(rows):
    """Split rows into (distinct, copies). Within a duplicate group the photo_only row is kept
    (it is the original capture; an h2-hybrid row re-attributes the same volume), else the
    first in sheet order; every copy gets .duplicate_of = the kept row."""
    groups = collections.OrderedDict()
    for r in rows:
        groups.setdefault(dedup_key(r), []).append(r)
    kept, copies = [], []
    for rs in groups.values():
        rs = sorted(rs, key=lambda r: (0 if r.arm == "photo_only" else 1, r.index))
        keep = rs[0]
        keep.duplicate_of = None
        kept.append(keep)
        for c in rs[1:]:
            c.duplicate_of = keep
            copies.append(c)
    kept.sort(key=lambda r: r.index)
    copies.sort(key=lambda r: r.index)
    return kept, copies


def item_key(r):
    """The physical item on the plate: one egg captured at five volumes is one item."""
    return (r.date, norm_key(r.food), round(r.actual, 1))


def cross_workbook_check(rows, copies, other_path, sheet=SHEET):
    """Do the rows shared with the other known workbook (same date, volume, actual grams --
    the meal string is not required to match across exports) carry the same arm/code/kind
    there? Table 3 attributes bias to a code path, so a disagreement must be visible. The
    dropped duplicate copies are reported separately: how the other export labels them says
    whether they are re-exports of the kept capture."""
    try:
        other, _, _, _ = read_rows(other_path, sheet)
    except SystemExit as e:
        return [f"cross-check against {other_path.name} skipped: {e}"]
    key = lambda r: (r.date, round(r.volume, 3), round(r.actual, 3))
    idx = collections.defaultdict(list)
    for o in other:
        idx[key(o)].append(o)
    matched, same, diff = 0, 0, collections.Counter()
    for r in rows:
        others = idx.get(key(r))
        if not others:
            continue
        matched += 1
        cls = (r.arm, r.code, r.kind)
        ocls = {(o.arm, o.code, o.kind) for o in others}
        if cls in ocls:
            same += 1
        else:
            for oc in sorted(ocls):
                diff[(r.date, cls, oc)] += 1
    lines = [f"Cross-workbook check against `{other_path.name}`: {matched} of {len(rows)} distinct rows also appear there "
             f"(same date, volume, actual grams); {same} carry the same arm/code/kind there"
             + ("." if not diff else "; the rest are classified differently:")]
    for (date, cls, oc), n in sorted(diff.items()):
        lines.append(f"  - {n} row(s) on {date}: here {'/'.join(cls)}, there {'/'.join(oc)} -- Table 3 is not comparable across the two archives for these rows.")
    if copies:
        where = collections.Counter()
        for c in copies:
            others = idx.get(key(c))
            where["absent there" if not others else ", ".join(sorted({"/".join((o.arm, o.code, o.kind)) for o in others}))] += 1
        lines.append(f"  The {len(copies)} dropped duplicate copies (here " +
                     "; ".join(f"{k} {n}" for k, n in sorted(collections.Counter('/'.join((c.arm, c.code, c.kind)) for c in copies).items())) +
                     ") appear there as: " + "; ".join(f"{k} {n}" for k, n in sorted(where.items())) + ".")
    return lines


# ---------------------------------------------------------------------------
# Priors
# ---------------------------------------------------------------------------

class Prior:
    __slots__ = ("tier", "detail", "value", "eligible", "modifier_only", "credible", "reason",
                 "head", "term", "exact", "note", "replaced")

    def __init__(self, tier, detail, value, eligible, modifier_only=False, credible=True, reason="",
                 head=None, term=None, exact=False, note="", replaced=None):
        self.tier, self.detail, self.value, self.eligible = tier, detail, value, eligible
        self.modifier_only, self.credible, self.reason = modifier_only, credible, reason
        self.head, self.term, self.exact, self.note, self.replaced = head, term, exact, note, replaced

    @property
    def alias_collision(self):
        return self.tier in ("curated", "fao") and not self.modifier_only and not self.credible

    @property
    def label(self):
        if self.tier == "app_implied":  # the per-row numbers live in .detail (CSV, App-implied table)
            return "app_implied:Predicted/Volume"
        s = f"{self.tier}:{self.detail}"
        if self.modifier_only:
            s += " [modifier-only]"
        elif self.alias_collision:
            s += " [alias-collision]"
        return s

    @property
    def exclusion(self):
        """Bucket name for the 'Excluded:' counter."""
        if self.modifier_only:
            return "curated modifier-only"
        if self.alias_collision:
            return f"{self.tier} alias-collision"
        return self.tier


def local_chain(name, curated, fao, gate):
    """Tiers (3)-(5): curated (gated or not) -> FAO (always gated) -> fallback."""
    m = match(name, curated, require_head_noun=gate)
    if m is not None:
        cred, why = credible_head(name, m)
        return Prior("curated", m.entry.name, m.entry.density, eligible=m.head_hit and cred,
                     modifier_only=not m.head_hit, credible=cred, reason=why,
                     head=m.head, term=m.term, exact=m.exact)
    m = match(name, fao, require_head_noun=True)
    if m is not None:  # FAO names may contain literal newlines; collapse for display only
        cred, why = credible_head(name, m)
        return Prior("fao", " ".join(m.entry.name.split()), m.entry.density, eligible=cred,
                     credible=cred, reason=why, head=m.head, term=m.term, exact=m.exact)
    d, kw = fallback_entry(name)
    return Prior("fallback(network?)", kw, d, eligible=False, credible=False,
                 reason="fallback: the Aqua-Calc/USDA tiers between (4) and (5) cannot be replayed offline")


def rounding_bound(volume, rho):
    """Predicted = round(rho x V_true) and Volume = round(V_true) in the workbooks (both columns
    are integers; the caption reports the fraction), so |Predicted/Volume - rho| <=
    0.5 / V (Predicted rounding) + 0.5 rho / V (Volume rounding). No other tolerance."""
    return 0.5 * (1 + rho) / volume


def assign_priors(rows, curated, fao, literature, harness, gate):
    """Pass 1: per-row prior by the tier order in the docstring. Pass 2: propagate a same-date
    app-implied density to every other row of (date, food) when it contradicts the port."""
    same_date_sources = collections.defaultdict(list)
    for row in rows:
        key = norm_key(row.food)
        row.harness_rho = harness.get(key) if row.date == "2026-07-31" else None
        row.pred_over_v = (row.predicted / row.volume) if (row.predicted is not None and row.predicted > 0) else None
        row.gated = local_chain(row.food, curated, fao, gate=True)     # diagnostic: what the gate would do
        row.asrun_local = row.gated if gate else local_chain(row.food, curated, fao, gate=False)
        if key in literature:
            d, prov = literature[key]
            row.prior = Prior("literature", prov, d, eligible=True, reason="independent measured density")
        elif row.code == "old" and row.arm == "photo_only" and row.pred_over_v is not None:
            row.prior = Prior("app_implied", f"Predicted/Volume={row.predicted:g}/{row.volume:g}", row.pred_over_v,
                              eligible=False, credible=False, reason="circular: ratio would collapse to Actual/Predicted")
            if row.duplicate_of is None:
                same_date_sources[(row.date, key)].append(row)
        else:
            row.prior = row.asrun_local
    for row in rows:
        row.same_date = None  # (median app-implied, bound, source rows) when a replacement happened
        if row.prior.tier in ("literature", "app_implied"):
            continue
        src = same_date_sources.get((row.date, norm_key(row.food)))
        if not src:
            continue
        med = statistics.median(r.pred_over_v for r in src)
        tol = max(rounding_bound(r.volume, row.prior.value) for r in src) + 1e-9
        diff = med - row.prior.value
        if abs(diff) > tol:
            old = row.prior
            row.same_date = (med, tol, src)
            row.prior = Prior("app_implied(same-date)", f"{row.food} {row.date}", med, eligible=True, credible=True,
                              reason=(f"replaces {old.label} {old.value:.3f}: the app's own output on {row.date} implies "
                                      f"{med:.3f} for this food (diff {diff:+.3f}, quantisation bound +-{tol:.3f})"),
                              replaced=old)
        else:
            row.prior.note = f"confirmed by same-date app-implied {med:.3f} (diff {diff:+.3f} within +-{tol:.3f})"
    for row in rows:
        row.ratio = row.implied / row.prior.value
        row.log_ratio = math.log(row.ratio)
        row.impossible = row.implied > IMPLIED_MAX or row.implied < IMPLIED_MIN


def bucket_of(vol, medium_max):
    if vol < SMALL_MAX_CM3:
        return "small (<50)"
    if vol < medium_max:
        return f"medium (50-<{medium_max:g})"
    return f"large (>={medium_max:g})"


# ---------------------------------------------------------------------------
# Stats and markdown helpers
# ---------------------------------------------------------------------------

def stats(rows):
    n = len(rows)
    if n == 0:
        return {"n": 0, "items": 0, "median": None, "geo": None, "geo_item": None, "mad": None, "imp": 0, "imp_pct": None}
    ratios = [r.ratio for r in rows]
    geo = math.exp(sum(math.log(x) for x in ratios) / n)
    per_item = collections.defaultdict(list)
    for r in rows:
        per_item[item_key(r)].append(r.log_ratio)
    item_means = [sum(v) / len(v) for v in per_item.values()]
    imp = sum(1 for r in rows if r.impossible)
    return {"n": n, "items": len(per_item), "median": statistics.median(ratios), "geo": geo,
            "geo_item": math.exp(sum(item_means) / len(item_means)),
            "mad": statistics.median(abs(x - 1) for x in ratios), "imp": imp, "imp_pct": imp / n}


def spearman(xs, ys):
    def ranks(v):
        order = sorted(range(len(v)), key=lambda i: v[i])
        r = [0.0] * len(v)
        i = 0
        while i < len(order):
            j = i
            while j + 1 < len(order) and v[order[j + 1]] == v[order[i]]:
                j += 1
            avg = (i + j) / 2 + 1
            for k in range(i, j + 1):
                r[order[k]] = avg
            i = j + 1
        return r
    n = len(xs)
    if n < 3:
        return None
    rx, ry = ranks(xs), ranks(ys)
    mx, my = sum(rx) / n, sum(ry) / n
    sxy = sum((a - mx) * (b - my) for a, b in zip(rx, ry))
    sxx = sum((a - mx) ** 2 for a in rx)
    syy = sum((b - my) ** 2 for b in ry)
    return sxy / math.sqrt(sxx * syy) if sxx > 0 and syy > 0 else None


def f3(x):
    return "-" if x is None else f"{x:.3f}"


def f2(x):
    return "-" if x is None else f"{x:.2f}"


def pct(x):
    return "-" if x is None else f"{100 * x:.0f}%"


def stat_cells(st):
    imp = f"{st['imp']} ({pct(st['imp_pct'])})" if st["n"] else "-"
    return [str(st["n"]), str(st["items"]), f3(st["median"]), f3(st["geo"]), f3(st["geo_item"]), f3(st["mad"]), imp]


STAT_HEADERS = ["n rows", "items (date,food,actual)", "median ratio", "geo-mean (rows)", "geo-mean (items)",
                "median abs(ratio-1)", "impossible (n, %)"]


def md_table(headers, rows):
    esc = lambda c: " ".join(str(c).split()).replace("|", "\\|")
    out = ["| " + " | ".join(esc(h) for h in headers) + " |",
           "|" + "|".join(" --- " for _ in headers) + "|"]
    for r in rows:
        out.append("| " + " | ".join(esc(c) for c in r) + " |")
    return "\n".join(out)


def source_summary(rows):
    c = collections.Counter(r.prior.tier for r in rows)
    return ", ".join(f"{k} x{v}" for k, v in sorted(c.items(), key=lambda kv: (-kv[1], kv[0])))


def group_rows(rows, keyfn):
    g = collections.OrderedDict()
    for r in rows:
        g.setdefault(keyfn(r), []).append(r)
    return g


def geo_text(st):
    """'geo-mean 0.702 (per-item 0.710 over 4 items), n=5'"""
    return f"geo-mean {st['geo']:.3f} (per-item {st['geo_item']:.3f} over {st['items']} items), n={st['n']}"


# ---------------------------------------------------------------------------
# Verdict
# ---------------------------------------------------------------------------

def in_band(g):
    lo, hi = GEO_BAND
    return lo <= g <= hi


def compute_verdict(elig, medium_max, min_n):
    """Returns (verdict, checks, overall). checks = (label, ok, detail) with ok True/False
    (scored), None (listed, unscored: group too small) or "info" (companion, never scored)."""
    checks = []
    if len(elig) < min_n:
        return "inconclusive", [("Table-2 rows", None, f"only {len(elig)} rows with an admissible prior (< {min_n})")], None
    lo, hi = GEO_BAND
    overall = stats(elig)
    checks.append((f"(a) overall geo-mean in [{lo}, {hi}]", in_band(overall["geo"]), geo_text(overall)))
    same = in_band(overall["geo"]) == in_band(overall["geo_item"])
    checks.append(("(a') overall per-item geo-mean (companion, not scored)", "info",
                   f"{overall['geo_item']:.3f} over {overall['items']} items -> {'inside' if in_band(overall['geo_item']) else 'outside'} the band; "
                   f"{'same call as' if same else 'DIFFERENT call from'} the per-row geo-mean"))
    for (date, arm), rs in sorted(group_rows(elig, lambda r: (r.date, r.arm)).items()):
        st = stats(rs)
        if st["n"] < min_n:
            checks.append((f"(a) {date} x {arm}", None, f"n={st['n']} < {min_n}: listed, not scored ({geo_text(st)})"))
        else:
            checks.append((f"(a) {date} x {arm}", in_band(st["geo"]), geo_text(st)))
    checks.append((f"(b) median |ratio-1| < {MED_ABS_DEV_MAX}", overall["mad"] < MED_ABS_DEV_MAX, f"{overall['mad']:.3f}"))
    checks.append((f"(c) impossible < {pct(IMPOSSIBLE_FRAC_MAX)}", overall["imp_pct"] < IMPOSSIBLE_FRAC_MAX,
                   f"{overall['imp']}/{overall['n']} = {pct(overall['imp_pct'])}"))
    for b, rs in group_rows(sorted(elig, key=lambda r: r.volume), lambda r: bucket_of(r.volume, medium_max)).items():
        st = stats(rs)
        if st["n"] < min_n:
            checks.append((f"(d) size bucket {b}", None, f"n={st['n']} < {min_n}: listed, not scored ({geo_text(st)})"))
        else:
            checks.append((f"(d) size bucket {b}", in_band(st["geo"]), geo_text(st)))
    scored = [c for c in checks if c[1] is True or c[1] is False]
    passed = all(c[1] for c in scored)
    return ("fine" if passed else "biased"), checks, overall


def direction(geo):
    if geo is None:
        return "-"
    if geo < 1:
        return f"over-read: V x rho over-estimates mass by {(1 / geo - 1) * 100:.0f}% (ratio {geo:.3f})"
    return f"under-read: V x rho under-estimates mass by {(1 - 1 / geo) * 100:.0f}% (ratio {geo:.3f})"


# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

def flags_from_args(args):
    """The header records the PARSED run, so a programmatic main(argv=...) call is described
    correctly (sys.argv would describe whatever process happened to import us)."""
    parts = []
    if args.workbook:
        parts += ["--workbook", str(args.workbook)]
    if args.sheet != SHEET:
        parts += ["--sheet", args.sheet]
    if args.all_sessions:
        parts.append("--all-sessions")
    if args.literature:
        parts += ["--literature", str(args.literature)]
    if args.head_noun_gate:
        parts.append("--head-noun-gate")
    if args.medium_max != DEFAULT_MEDIUM_MAX:
        parts += ["--medium-max", f"{args.medium_max:g}"]
    if args.min_group_n != DEFAULT_MIN_GROUP_N:
        parts += ["--min-group-n", str(args.min_group_n)]
    if args.out:
        parts += ["--out", str(args.out)]
    if args.csv:
        parts += ["--csv", str(args.csv)]
    if args.quiet:
        parts.append("--quiet")
    return " ".join(parts) or "(defaults)"


def build_report(rows, copies, skipped, total, mode_header, wb_path, args, key_msgs, lit_rejected, literature,
                 harness, provenance, xcheck):
    """`rows` are the distinct measurements; `copies` the dropped duplicates (inventory only)."""
    L = []
    P = L.append
    elig = [r for r in rows if r.prior.eligible]
    medium_max = args.medium_max
    verdict, checks, overall = compute_verdict(elig, medium_max, args.min_group_n)
    flags = flags_from_args(args)
    usable = len(rows) + len(copies)

    P(f"# Volume-bias audit -- {wb_path.name}")
    P("")
    P(f"Generated {dt.datetime.now().strftime('%Y-%m-%d %H:%M')} by `scripts/audit_volume_bias.py {flags}`. "
      f"Inputs read-only; the workbook is untracked, the script is tracked. Head-noun gate on curated tier: "
      f"**{'ON (sensitivity run)' if args.head_noun_gate else 'OFF (as the app runs)'}**.")
    P("")
    P("## Inputs and row inventory")
    P("")
    P(f"- Workbook: `{wb_path}`, sheet `{args.sheet}`, mode column `{mode_header}`.")
    sk = "; ".join(f"{k} {v}" for k, v in sorted(skipped.items())) or "none"
    P(f"- Rows read {total}; skipped: {sk}; **usable {usable}**.")
    if copies:
        relabelled = [c for c in copies if norm_key(c.food) != norm_key(c.duplicate_of.food)]
        pairs = collections.Counter((f"{c.duplicate_of.arm}/{c.duplicate_of.source_wb or '-'}", f"{c.arm}/{c.source_wb or '-'}") for c in copies)
        P(f"- Duplicate copies: **{len(copies)} of {usable}** usable rows repeat an earlier row's (date, meal, volume, actual grams) -- "
          f"one physical measurement exported twice ({len(relabelled)} under a different food string"
          + (", e.g. " + "; ".join(f"'{c.duplicate_of.food}' vs '{c.food}' on {c.date}" for c in relabelled[:3]) if relabelled else "")
          + "). The first copy is kept (photo_only preferred) and the copies are dropped from every table below. "
          f"**Distinct measurements: {len(rows)}.** Pairs by kept arm/Source <- dropped arm/Source: "
          + "; ".join(f"{k} <- {d} {n}" for (k, d), n in sorted(pairs.items())) + ".")
        by_date = collections.Counter(c.date for c in copies)
        P("  Copies by date: " + ", ".join(f"{d} ({n})" for d, n in sorted(by_date.items())) + ".")
    else:
        P(f"- Duplicate copies: none (no two usable rows share date, meal, volume and actual grams). **Distinct measurements: {len(rows)}.**")
    arms = collections.Counter((r.arm, r.code, r.kind) for r in rows)
    P("- Arm x code x kind (distinct rows): " + "; ".join(f"{a}/{c}/{k} {n}" for (a, c, k), n in sorted(arms.items())) + ".")
    dates = collections.Counter(r.date for r in rows)
    P("- Dates (distinct rows): " + ", ".join(f"{d} ({n})" for d, n in sorted(dates.items())) + ".")
    for line in provenance:
        P(f"- {line}")
    for line in xcheck:
        P(f"- {line}" if not line.startswith("  ") else line)
    P(f"- Literature table: {'none given (--literature not passed)' if not literature else f'{len(literature)} entries'}.")
    for m in key_msgs:
        P(f"- Key check -- {m}")
    for m in lit_rejected:
        P(f"- Literature entry rejected -- {m}")
    P("")
    P("## Definitions")
    P("")
    P("- implied = Actual / Volume (g/cm3); prior = density the app multiplied V by (source per row; tiers in the docstring); "
      "**ratio = implied / prior = Actual / (V x prior)**. ratio < 1: V x rho over-estimates mass = volume over-read if the prior is right; "
      "ratio > 1: under-read.")
    P(f"- impossible = implied > {IMPLIED_MAX} or < {IMPLIED_MIN} g/cm3. Size buckets by V: small < {SMALL_MAX_CM3:g}, "
      f"medium {SMALL_MAX_CM3:g}-<{medium_max:g}, large >= {medium_max:g} cm3.")
    P("- geo-mean (rows) = exp(mean(log ratio)) over rows (signed multiplicative bias); median |ratio-1| = spread around the scale. "
      "**n rows counts repeated measures of the same physical item** (one egg captured at several volumes); items = distinct "
      "(date, food, actual grams); geo-mean (items) averages each item's log-ratios first. The pass rule scores the per-row "
      "geo-mean; the per-item value is printed beside every scored number and the verdict block says when the two would call differently.")
    P("- Table 2 uses ONLY rows whose prior is (i) literature, (ii) a head-noun-hit curated/FAO match whose entry names the same food "
      "(credible head noun -- an alias that merely shares the head token, e.g. 'chips' -> french fries, or a FAO entry whose primary "
      "segment is a different food, e.g. a juice blend for a pear, is an alias collision), or (iii) a same-date app-implied density "
      "observed from the app's own output. Modifier-only curated matches, alias collisions, fallback (network?) rows and circular "
      "app-implied rows are excluded because their prior is not a credible density for the food.")
    P("")

    # ---- Table 1
    P("## Table 1 -- matcher collisions (prior source per row, distinct rows)")
    P("")
    src = group_rows(rows, lambda r: r.prior.label)
    t1 = []
    for label, rs in sorted(src.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        foods = sorted({r.food for r in rs})
        p = rs[0].prior
        note = p.reason if not p.eligible or p.tier == "app_implied(same-date)" else (p.note or "")
        t1.append([label, f3(p.value), len(rs), f"{len(rs) / len(rows) * 100:.0f}%",
                   "yes" if p.eligible else "no", note, ", ".join(foods)])
    P(md_table(["prior source (tier:entry)", "prior g/cm3", "rows", "share", "Table 2", "note (why excluded / confirmation)", "foods"], t1))
    P("")
    tiers = collections.Counter(r.prior.exclusion if not r.prior.eligible else r.prior.tier for r in rows)
    P("Tier totals: " + "; ".join(f"{k} {v}" for k, v in sorted(tiers.items(), key=lambda kv: -kv[1])) + ".")
    P("")
    mod = [r for r in rows if r.prior.modifier_only]
    P(f"### Modifier-only curated matches ({len(mod)} rows -- the winner shares no head noun with the food)")
    P("")
    if mod:
        by = group_rows(sorted(mod, key=lambda r: r.food), lambda r: (r.food, r.prior.detail))
        t = []
        for (food, entry), rs in by.items():
            p = rs[0].prior
            gated = rs[0].gated
            t.append([food, p.head or "-", entry, p.term or "-", f3(p.value), len(rs),
                      f"{gated.label} {f3(gated.value)}"])
        P(md_table(["food (as identified)", "head noun", "curated winner", "via term", "prior", "rows", "with head-noun gate ->"], t))
    else:
        P("(none)")
    P("")
    coll = [r for r in rows if r.prior.alias_collision]
    P(f"### Alias collisions ({len(coll)} rows -- a head-noun hit whose entry is a different food; excluded from Table 2)")
    P("")
    if coll:
        by = group_rows(sorted(coll, key=lambda r: r.food), lambda r: (r.food, r.prior.tier, r.prior.detail))
        t = [[food, rs[0].prior.head or "-", tier, entry, rs[0].prior.term or "-", f3(rs[0].prior.value), len(rs), rs[0].prior.reason]
             for (food, tier, entry), rs in by.items()]
        P(md_table(["food (as identified)", "head noun", "tier", "winner", "via term", "prior", "rows", "why not credible"], t))
    else:
        P("(none)")
    P("")
    sd = [r for r in rows if r.prior.tier == "app_implied(same-date)"]
    P(f"### Same-date app-implied replacements ({len(sd)} rows -- the app's own output that day contradicts the port; admitted to Table 2)")
    P("")
    if sd:
        by = group_rows(sorted(sd, key=lambda r: (r.date, r.food)), lambda r: (r.date, r.food))
        t = []
        for (date, food), rs in by.items():
            med, tol, src = rs[0].same_date
            old = rs[0].prior.replaced
            t.append([date, food, len(rs), f"{old.label} {f3(old.value)}", f3(med), f"{med - old.value:+.3f}", f"+-{tol:.3f}",
                      f"{len(src)} row(s), V=" + ", ".join(f"{r.volume:g}" for r in src)])
        P(md_table(["date", "food", "rows replaced", "port's prior", "same-date app-implied", "diff", "quantisation bound",
                    "old-code photo-only source(s)"], t))
        P("")
        P("The app-implied value is Predicted/Volume of that date's old-code photo-only row(s) for the same food name; "
          "on those rows the ratio would be circular, but on the other rows of the same (date, food) it is an independent volume "
          "measurement divided by the density the app demonstrably used. The verdict is repeated without these rows below.")
    else:
        P("(none)")
    P("")
    app = [r for r in rows if r.prior.tier == "app_implied"]
    if app:
        P(f"### App-implied rows ({len(app)} old-code photo-only rows: prior = Predicted/Volume, excluded from Table 2)")
        P("")
        v_int = sum(1 for r in rows if float(r.volume).is_integer())
        p_int = sum(1 for r in rows if r.predicted is not None and float(r.predicted).is_integer())
        p_n = sum(1 for r in rows if r.predicted is not None)
        P("Old code had no Gemini fusion, so Predicted/Volume must reproduce the matcher's prior up to quantisation: Predicted and "
          f"Volume are integers in this workbook (Volume integral in {v_int}/{len(rows)} rows, Predicted in {p_int}/{p_n}), so "
          "|P/V - rho| <= 0.5 (1 + rho) / V. No other tolerance is applied (a curated 0.97 vs a network 0.95 at V = 100 reads as "
          "'differs'); a mismatch means a network tier (Aqua-Calc/USDA) answered on the day. This is the only cross-check of the "
          "ported matcher against real app output.")
        P("")
        t = []
        agree = 0
        for r in sorted(app, key=lambda r: (r.date, r.food)):
            diff = r.prior.value - r.asrun_local.value
            bound = rounding_bound(r.volume, r.asrun_local.value)
            close = abs(diff) <= bound + 1e-9
            agree += close
            t.append([r.date, r.food, f"{r.volume:g}", f"{r.predicted:g}", f3(r.prior.value),
                      f"{r.asrun_local.label} {f3(r.asrun_local.value)}", f"{diff:+.3f}", f"+-{bound:.3f}",
                      "=" if close else "differs (network?)"])
        P(md_table(["date", "food", "V", "Predicted", "Predicted/V", "matcher would give", "diff (P/V - matcher)", "quantisation bound", "agree?"], t))
        P("")
        P(f"{agree} of {len(app)} app-implied rows agree with the ported matcher within the quantisation bound; "
          f"{len(app) - agree} differ, i.e. a network tier answered for that food on that day.")
        P("")
    else:
        P("### App-implied cross-check of the port: not possible on this workbook")
        P("")
        P("This workbook has no old-code photo-only rows, so Predicted/Volume is post-fusion everywhere and the ported matcher "
          "cannot be cross-checked against the app's real output here. The only validation of the port against app output is the "
          "App-implied section of the `--all-sessions` run (validation_data/audit_volume_bias_091826_all_sessions.md), which "
          "compares Predicted/Volume of that workbook's old-code photo-only rows with what the port gives and counts the agreements.")
        P("")

    # ---- Table 2
    P("## Table 2 -- volume verdict (literature, credible head-noun-hit curated/FAO, or same-date app-implied priors only)")
    P("")
    excl = collections.Counter(r.prior.exclusion for r in rows if not r.prior.eligible)
    P(f"Eligible rows: **{len(elig)} of {len(rows)} distinct** ({stats(elig)['items']} distinct items). Excluded: " +
      ("; ".join(f"{k} {v}" for k, v in sorted(excl.items(), key=lambda kv: -kv[1])) or "none") + ".")
    P("")
    t2 = []
    t2.append(["all"] + stat_cells(stats(elig)) + [source_summary(elig)])
    for arm, rs in sorted(group_rows(elig, lambda r: r.arm).items()):
        t2.append([f"arm {arm}"] + stat_cells(stats(rs)) + [source_summary(rs)])
    for kind, rs in sorted(group_rows(elig, lambda r: r.kind).items()):
        t2.append([f"kind {kind}"] + stat_cells(stats(rs)) + [source_summary(rs)])
    for code, rs in sorted(group_rows(elig, lambda r: r.code).items()):
        t2.append([f"code {code}"] + stat_cells(stats(rs)) + [source_summary(rs)])
    P(md_table(["group"] + STAT_HEADERS + ["priors used"], t2))
    P("")
    P(f"**Verdict: {verdict.upper()}**" + (f" -- {direction(overall['geo'])}" if overall else "") + ".")
    P("")
    for label, ok, detail in checks:
        mark = "PASS" if ok is True else ("FAIL" if ok is False else ("INFO" if ok == "info" else "n/a"))
        P(f"- {mark}: {label} -- {detail}")
    P("")
    used = collections.Counter(r.prior.label for r in elig)
    if used:
        P("Priors behind Table 2: " + "; ".join(f"{k} ({v})" for k, v in sorted(used.items(), key=lambda kv: -kv[1])) + ".")
        P("")

    # ---- sensitivity of the verdict to each admission rule (same pass rule re-run)
    def alt_line(title, alt):
        v, _, o = compute_verdict(alt, medium_max, args.min_group_n)
        if o is None:
            return f"- {title}: {v.upper()} (n={len(alt)})"
        return f"- {title}: **{v.upper()}**, {geo_text(o)}, median |ratio-1| {o['mad']:.3f}, impossible {o['imp']}/{o['n']}"

    alts = []
    if coll:
        alts.append(alt_line(f"with the {len(coll)} alias-collision rows admitted", elig + coll))
    if sd:
        alts.append(alt_line(f"without the {len(sd)} same-date app-implied rows", [r for r in elig if r.prior.tier != "app_implied(same-date)"]))
    if copies:
        cop_elig = [c for c in copies if c.prior.eligible]
        alts.append(alt_line(f"with the {len(cop_elig)} eligible duplicate copies re-admitted (double-counting the same measurements)", elig + cop_elig))
    if alts:
        P("Sensitivity of the verdict to the Table-2 admission rules (same pass rule re-run on the alternative row set):")
        P("")
        for a in alts:
            P(a)
        P("")

    # ---- breakdown tables (Table-2 rows)
    def breakdown(title, keyfn, headers, keyfmt):
        P(f"## {title} (Table-2 rows)")
        P("")
        g = group_rows(elig, keyfn)
        t = [list(keyfmt(k)) + stat_cells(stats(rs)) for k, rs in sorted(g.items())]
        P(md_table(headers + STAT_HEADERS, t) if t else "(no eligible rows)")
        P("")

    breakdown("Table 3 -- arm x code x kind", lambda r: (r.arm, r.code, r.kind), ["arm", "code", "kind"], lambda k: k)
    breakdown("Table 4 -- date x arm", lambda r: (r.date, r.arm), ["date", "arm"], lambda k: k)
    breakdown("Table 5 -- food x arm", lambda r: (r.food, r.arm), ["food", "arm"], lambda k: k)

    P("## Table 6 -- size bucket (Table-2 rows)")
    P("")
    g = group_rows(sorted(elig, key=lambda r: r.volume), lambda r: bucket_of(r.volume, medium_max))
    t = []
    for b, rs in g.items():
        vols = [r.volume for r in rs]
        t.append([b, f"{min(vols):g}-{max(vols):g}"] + stat_cells(stats(rs)))
    P(md_table(["bucket", "V range cm3"] + STAT_HEADERS, t) if t else "(no eligible rows)")
    rho = spearman([r.volume for r in elig], [r.ratio for r in elig]) if len(elig) >= 3 else None
    P("")
    P(f"Spearman rank correlation of ratio vs volume over Table-2 rows: {f3(rho)} (diagnostic only; the pass rule uses the buckets).")
    P("")

    P("## Table 7 -- worst 20 rows by |log ratio| (Table-2 rows)")
    P("")
    worst = sorted(elig, key=lambda r: -abs(r.log_ratio))[:20]
    t = [[r.date, r.arm, r.kind, r.food, f"{r.volume:g}", f"{r.actual:g}", f3(r.implied), f3(r.prior.value),
          r.prior.label, f3(r.ratio), "yes" if r.impossible else ""] for r in worst]
    P(md_table(["date", "arm", "kind", "food", "V cm3", "actual g", "implied", "prior", "prior source", "ratio", "impossible"], t)
      if t else "(no eligible rows)")
    P("")

    # ---- all-rows view (including excluded) for context
    P("## Table 8 -- all distinct rows by arm x code x kind (INCLUDING excluded priors; context only, not the verdict)")
    P("")
    g = group_rows(rows, lambda r: (r.arm, r.code, r.kind))
    t = [list(k) + stat_cells(stats(rs)) + [source_summary(rs)] for k, rs in sorted(g.items())]
    P(md_table(["arm", "code", "kind"] + STAT_HEADERS + ["priors"], t))
    P("")

    # ---- harness diagnostic
    hrows = [r for r in rows if r.harness_rho is not None and r.arm == "photo_only"]
    P("## Diagnostic -- harness constants vs Predicted/Volume (07/31 photo-only rows; never a prior)")
    P("")
    if hrows:
        applies = lambda r: r.code == "old" and r.arm == "photo_only"
        eq_of = lambda r: r.pred_over_v is not None and abs(r.pred_over_v - r.harness_rho) < 0.01
        t = [[r.food, f"{r.arm}/{r.code}", f"{r.volume:g}", f"{r.predicted:g}" if r.predicted is not None else "-", f3(r.pred_over_v),
              f2(r.harness_rho), f3(r.prior.value), r.prior.label,
              "=" if eq_of(r) else "differs",
              "yes (old code: Predicted = V x rho)" if applies(r) else "no (new code: Predicted is post-fusion)"]
             for r in sorted(hrows, key=lambda r: r.food)]
        P(md_table(["food", "arm/code", "V", "Predicted", "Predicted/V", "harness rho", "as-run prior", "as-run source",
                    "harness = P/V?", "P/V is a density?"], t))
        P("")
        app_rows = [r for r in hrows if applies(r)]
        eq_all = sum(1 for r in hrows if eq_of(r))
        eq_app = sum(1 for r in app_rows if eq_of(r))
        P(f"{eq_all}/{len(hrows)} harness constants equal Predicted/Volume to +-0.01 over all matched rows. "
          + (f"None of the {len(hrows)} matched rows is old-code photo-only (Predicted is post-fusion on new-code rows, so P/V is not a "
             "density there); the comparison does not apply in this workbook and says nothing either way about how the constants were derived."
             if not app_rows else
             (f"On the {len(app_rows)} old-code photo-only row(s), where P/V is a density, {eq_app}/{len(app_rows)} agree"
              + (": consistent with the constants being back-solved from the app's output rather than measured independently."
                 if eq_app == len(app_rows) else
                 "; the remainder differ, which is not evidence either way without the session log.")))
          + " By construction the constants are never used as a prior in this audit.")
    else:
        P("(no 07/31 photo-only rows matched a harness key in this workbook)")
    P("")

    # ---- gate sensitivity
    if not args.head_noun_gate:
        P("## Sensitivity -- what the head-noun gate on the curated tier would change")
        P("")
        moves = collections.Counter()
        for r in rows:
            if r.prior.tier in ("literature", "app_implied", "app_implied(same-date)"):
                continue
            if r.prior.label != r.gated.label:
                moves[(r.prior.label, r.gated.label)] += 1
        if moves:
            t = [[a, b, n] for (a, b), n in sorted(moves.items(), key=lambda kv: -kv[1])]
            P(md_table(["as-run source", "gated source", "rows"], t))
            gated_elig = sum(1 for r in rows if (r.prior.tier in ("literature", "app_implied(same-date)")
                                                 or (r.prior.tier != "app_implied" and r.gated.eligible)))
            P("")
            P(f"Table-2 eligible rows would go from {len(elig)} to {gated_elig}. Re-run with `--head-noun-gate` for the full sensitivity report.")
        else:
            P("(no row changes source under the gate)")
        P("")
    return "\n".join(L), verdict, elig


def write_csv(path, rows, medium_max):
    """All usable rows incl. dropped duplicate copies (duplicate_of names the kept row)."""
    cols = ["date", "arm", "code", "kind", "mode", "method", "source_workbook", "meal", "food", "actual_g", "predicted_g",
            "volume_cm3", "implied_g_per_cm3", "prior_g_per_cm3", "prior_tier", "prior_detail", "prior_term", "head_noun",
            "modifier_only", "alias_collision", "credible_head", "prior_reason", "prior_note", "prior_replaced",
            "table2_eligible", "duplicate_of", "item_key", "ratio", "log_ratio", "size_bucket", "impossible",
            "predicted_over_volume", "harness_rho_diagnostic", "gated_prior_tier", "gated_prior_detail", "gated_prior_value"]
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(cols)
        for r in sorted(rows, key=lambda r: r.index):
            p = r.prior
            w.writerow([r.date, r.arm, r.code, r.kind, r.mode, r.method, r.source_wb, r.meal, r.food, r.actual,
                        r.predicted if r.predicted is not None else "", r.volume, f"{r.implied:.4f}", f"{p.value:.4f}",
                        p.tier, p.detail, p.term or "", p.head or "", int(p.modifier_only), int(p.alias_collision),
                        int(p.credible), p.reason, p.note, p.replaced.label if p.replaced else "",
                        int(p.eligible), f"{r.duplicate_of.date}/{r.duplicate_of.arm}/{r.duplicate_of.food}" if r.duplicate_of else "",
                        "|".join(str(k) for k in item_key(r)), f"{r.ratio:.4f}", f"{r.log_ratio:.4f}", bucket_of(r.volume, medium_max),
                        int(r.impossible), f"{r.pred_over_v:.4f}" if r.pred_over_v is not None else "",
                        r.harness_rho if r.harness_rho is not None else "", r.gated.tier, r.gated.detail, f"{r.gated.value:.4f}"])


# ---------------------------------------------------------------------------
# Self-test: pins the matcher port, the credible-head gate and the row helpers
# ---------------------------------------------------------------------------

def selftest():
    curated = load_curated()
    fao = load_fao()
    failures = []

    def check(cond, msg):
        (print("  ok  ", msg) if cond else (failures.append(msg), print("  FAIL", msg)))

    cases = [
        ("Raw Peach", "raw kiwi fruit", False, "modifier-only via bare token 'raw' (longest tied term)"),
        ("Steamed Halibut", "broccoli cooked", False, "alias 'steamed broccoli' beats 'steamed rice' on length"),
        ("Air Fried Halibut", "egg cooked", False, "alias 'fried egg'"),
        ("white rice cooked", "white rice cooked", True, "exact-name shortcut"),
        ("grape tomato", "tomato raw", True, "head noun 'tomato' (100) beats modifier 'grape' (1)"),
        ("Triple Cream Brie Wheel", "ice cream", False, "token 'cream' -> ice cream 0.62"),
    ]
    print("matcher port (curated tier, no gate):")
    for name, expect, expect_head, why in cases:
        m = match(name, curated)
        got = m.entry.name if m else None
        check(got == expect, f"{name!r} -> {got!r} (expected {expect!r}; {why})")
        check(m is not None and m.head_hit == expect_head, f"{name!r} head_hit={m.head_hit if m else None} (expected {expect_head})")
    print("curated tier WITH head-noun gate:")
    check(match("Raw Peach", curated, True) is None, "'Raw Peach' -> None under the gate (no curated peach)")
    check(match("grape tomato", curated, True).entry.name == "tomato raw", "'grape tomato' -> tomato raw under the gate")
    print("FAO tier (requireHeadNoun):")
    m = match("Raw Peach", fao, True)
    check(m is not None and "peach" in m.entry.name.lower(), f"'Raw Peach' -> FAO {m.entry.name if m else None!r}")
    check(match("Air Fried Halibut", fao, True) is None or "halibut" in match("Air Fried Halibut", fao, True).entry.name.lower(),
          "'Air Fried Halibut' FAO hit, if any, contains 'halibut'")
    check(all(is_plausible(e.density) for e in fao), f"FAO rows filtered to 0.1-1.4 ({len(fao)} kept)")
    print("helpers:")
    check(tokenize("Pan-Fried Tofu (x2 combined)") == ["pan", "fried", "tofu", "x2", "combined"], "tokenize splits on non-alphanumerics")
    check(head_noun(["raw", "egg", "in", "shell"]) == "shell", "head noun = last non-state token")
    check(head_noun(["raw", "fresh"]) == "fresh", "all-state-word query falls back to last token")
    check(fallback_entry("Steamed Rice Vermicelli") == (0.75, "rice/grain/cereal"), "fallback keyword order")
    check(fallback_entry("Air Fried Halibut") == (0.90, "default"), "fallback default 0.90")
    check(classify("top + 45 (photo only, new code)") == ("photo_only", "new", "support_base"), "classify photo-only new")
    check(classify("top + 45 (h2 hybrid, new code)") == ("with_weight", "new", "support_base"), "classify h2 hybrid")
    check(classify("top + 45 (with weight, new code)") == ("with_weight", "new", "legacy_global_plane"), "classify with-weight new")
    check(classify("top + 45 (with weight)") == ("with_weight", "old", "legacy_global_plane"), "classify with-weight old")
    check(classify("top + 45 (photo only)") == ("photo_only", "old", "support_base"), "classify photo-only old")
    check(classify("top + side (with weight)") == ("with_weight", "old", "top_side"), "classify top+side")
    check(bucket_of(49.9, 200) == "small (<50)" and bucket_of(50, 200).startswith("medium") and bucket_of(200, 200).startswith("large"), "size buckets")

    print("credible-head gate (Table-2 admission only; the port above is untouched):")
    check([stem(w) for w in ("cherries", "tomatoes", "peaches", "grapes", "chips", "fries", "egg", "cob", "glass")]
          == ["cherry", "tomato", "peach", "grape", "chip", "fry", "egg", "cob", "glass"], "stem() plural stripping")
    m = match("Tortilla Chips", curated)
    check(m.head_hit and m.entry.name == "french fries" and not credible_head("Tortilla Chips", m)[0],
          "'Tortilla Chips' -> french fries via alias 'chips' is a head hit but NOT credible")
    m = match("Raw Cherry Tomatoes", curated)
    check(m.term == "tomatoes" and credible_head("Raw Cherry Tomatoes", m)[0], "'Raw Cherry Tomatoes' -> tomato raw via 'tomatoes' is credible (stem)")
    m = match("Raw Corn On The Cob", curated)
    check(m.term == "corn on the cob" and credible_head("Raw Corn On The Cob", m)[0], "'Raw Corn On The Cob' -> corn cooked: alias phrase wholly present")
    m = match("Fried Egg", curated)
    check(m.term == "fried egg" and credible_head("Fried Egg", m)[0], "'Fried Egg' -> egg cooked via 'fried egg' is credible")
    m = match("Asian Pear", fao, True)
    check(m is not None and m.entry.name.startswith("Juice") and not credible_head("Asian Pear", m)[0],
          "'Asian Pear' -> FAO juice blend is a head hit but NOT credible (primary segment 'Juice')")
    m = match("Raw Peach", fao, True)
    check(m is not None and credible_head("Raw Peach", m)[0] == (stem(tokenize(m.entry.name.split(',')[0])[-1]) == "peach"),
          f"'Raw Peach' -> FAO {' '.join(m.entry.name.split()) if m else None!r}: credible iff its primary segment is headed by 'peach'")
    p = local_chain("Tortilla Chips", curated, fao, gate=False)
    check(p.alias_collision and not p.eligible and p.label.endswith("[alias-collision]"), "local_chain marks the collision ineligible and labels it")
    check(local_chain("Raw Kiwi", curated, fao, gate=False).eligible, "'Raw Kiwi' -> raw kiwi fruit stays eligible")
    check(not local_chain("Raw Peach", curated, fao, gate=False).eligible, "'Raw Peach' modifier-only stays ineligible")
    check(local_chain("Steamed Rice Vermicelli", curated, fao, gate=True).tier in ("fao", "fallback(network?)"), "gated chain falls through")

    print("duplicates, same-date propagation, per-item stats (synthetic rows):")
    rows = [
        make_row(0, "2026-07-31", "top + 45 (photo only, new code)", "Raw Kiwi", 150.8, 236.0, 140, meal="Fruit", source_wb="081426"),
        make_row(1, "2026-07-31", "top + 45 (h2 hybrid, new code)", "Raw Golden Kiwi", 150.8, 236.0, 142, meal="Fruit", source_wb="h2_080726"),
        make_row(2, "2026-07-31", "top + 45 (with weight, new code)", "Raw Kiwi", 150.8, 210.0, 150, meal="Fruit", source_wb="081426"),
        make_row(3, "2026-07-17", "top + 45 (photo only)", "Raw Egg", 55.0, 61.0, 54),
        make_row(4, "2026-07-17", "top + 45 (with weight)", "Raw Egg", 55.0, 100.0, 60),
        make_row(5, "2026-07-17", "top + 45 (with weight)", "Raw Egg", 55.0, 120.0, 61),
        make_row(6, "2026-07-17", "top + 45 (photo only)", "Fried Beef", 44.0, 42.0, 44),
        make_row(7, "2026-07-17", "top + 45 (with weight)", "Fried Beef", 44.0, 50.0, 52),
    ]
    kept, copies = mark_duplicates(rows)
    check(len(copies) == 1 and copies[0] is rows[1] and copies[0].duplicate_of is rows[0],
          "h2 row with the same (date, meal, volume, actual) but another food string is a copy of the photo-only row")
    check(rows[2] in kept and rows[2].duplicate_of is None, "same actual grams at a different volume is NOT a duplicate")
    assign_priors(rows, curated, fao, {}, {}, False)
    check(rows[3].prior.tier == "app_implied" and not rows[3].prior.eligible and rows[3].prior.label == "app_implied:Predicted/Volume",
          "old-code photo-only row is app_implied, excluded, single Table-1 label")
    check(rows[4].prior.tier == "app_implied(same-date)" and abs(rows[4].prior.value - 54 / 61) < 1e-9 and rows[4].prior.eligible
          and rows[4].prior.replaced.detail == "egg cooked",
          "same-date egg 0.885 contradicts curated 1.03 -> replaces the prior on the with-weight rows, admitted to Table 2")
    check(rows[7].prior.tier == "curated" and rows[7].prior.note.startswith("confirmed"),
          "same-date beef 1.048 is within 0.5(1+1.05)/42 of curated 1.05 -> port's prior kept and marked confirmed")
    check(abs(rounding_bound(184.0, 1.03) - 0.5 * 2.03 / 184) < 1e-12 and abs(189 / 184 - 1.03) <= rounding_bound(184.0, 1.03),
          "quantisation bound covers Predicted 189 at V 184 for rho 1.03 (both columns integer-rounded)")
    check(rows[4].same_date is not None and rows[4].same_date[2] == [rows[3]] and rows[7].same_date is None,
          "same_date carries the source rows only when a replacement happened")
    check(abs(rows[4].ratio - 55.0 / (100.0 * 54 / 61)) < 1e-9, "ratio uses the propagated prior")
    st = stats([rows[4], rows[5], rows[7]])
    exp_item = math.exp(((rows[4].log_ratio + rows[5].log_ratio) / 2 + rows[7].log_ratio) / 2)
    check(st["n"] == 3 and st["items"] == 2 and abs(st["geo_item"] - exp_item) < 1e-12,
          "stats: 3 rows = 2 items (the same 55 g egg twice); per-item geo-mean averages the egg first")
    v, checks, overall = compute_verdict([rows[4], rows[5], rows[7]], 200.0, 3)
    check(v in ("fine", "biased") and any(c[1] == "info" for c in checks) and all(c[1] != "info" or "per-item" in c[0] for c in checks),
          "verdict block carries the per-item companion as INFO, never scored")

    print("literature loader and key check:")
    with tempfile.TemporaryDirectory() as td:
        lp = Path(td) / "lit.json"
        lp.write_text(json.dumps([
            {"food": "Raw Peach", "density": 0.96, "provenance": "FAO/INFOODS v2"},
            {"density": 1.0, "provenance": "x"},
            {"food": "Bad Num", "density": "abc", "provenance": "x"},
            {"food": "Too Dense", "density": 7, "provenance": "x"},
            {"food": "No Prov", "density": 1.0},
        ]))
        table, rej = load_literature(lp)
        check(table == {"raw peach": (0.96, "FAO/INFOODS v2")} and len(rej) == 4, f"list shape: 1 accepted, 4 rejected ({len(rej)})")
        check(any("without food key" in r for r in rej) and any("not a number" in r for r in rej)
              and any("outside (0, 5]" in r for r in rej) and any("no provenance" in r for r in rej), "all four rejection paths named")
        lp.write_text(json.dumps({"Raw  Egg": {"density": 1.03, "provenance": "cited"}, "Bare": 0.9}))
        table, rej = load_literature(lp)
        check(table == {"raw egg": (1.03, "cited")} and len(rej) == 1 and "Bare" in rej[0], "dict shape: nested entry accepted, bare number rejected (no provenance)")
        lp.write_text("42")
        table, rej = load_literature(lp)
        check(table == {} and len(rej) == 1, "scalar top level rejected")
    msg, unmatched = key_check("t", {"raw egg": 1, "zzz spelling": 2}, ["Raw Egg"])
    check(unmatched == ["zzz spelling"] and "1 matched" in msg and "UNMATCHED" in msg, "key_check reports the unmatched key and continues")

    print("report helpers:")
    ap = build_parser()
    check(flags_from_args(ap.parse_args([])) == "(defaults)", "flags_from_args: defaults")
    check(flags_from_args(ap.parse_args(["--all-sessions", "--min-group-n", "5", "--head-noun-gate"]))
          == "--all-sessions --head-noun-gate --min-group-n 5", "flags_from_args reconstructs the parsed run")
    print()
    if failures:
        print(f"SELFTEST FAILED: {len(failures)} failure(s)")
        return 1
    print("SELFTEST PASSED")
    return 0


# ---------------------------------------------------------------------------

def build_parser():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--workbook", type=Path, help="override the input workbook path")
    ap.add_argument("--sheet", default=SHEET)
    ap.add_argument("--all-sessions", action="store_true", help=f"use {ALL_SESSIONS_WORKBOOK.name} (5 sessions)")
    ap.add_argument("--literature", type=Path, help="JSON of independent measured densities with provenance (tier 1)")
    ap.add_argument("--head-noun-gate", action="store_true", help="sensitivity: require a head-noun hit in the curated tier too")
    ap.add_argument("--medium-max", type=float, default=DEFAULT_MEDIUM_MAX, help="upper edge of the medium size bucket in cm3 (default 200)")
    ap.add_argument("--min-group-n", type=int, default=DEFAULT_MIN_GROUP_N, help="smallest group scored by the pass rule (default 3)")
    ap.add_argument("--out", type=Path, help="write the markdown report here as well as stdout")
    ap.add_argument("--csv", type=Path, help="write a per-row CSV here (no default; never into validation_data/)")
    ap.add_argument("--quiet", action="store_true", help="do not echo the report to stdout (with --out)")
    ap.add_argument("--selftest", action="store_true", help="pin the matcher port and the helpers, then exit")
    ap.add_argument("--literature-template", action="store_true", help="print a JSON skeleton of the workbook's foods for --literature")
    return ap


def main(argv=None):
    args = build_parser().parse_args(argv)

    if args.selftest:
        return selftest()

    wb_path = args.workbook or (ALL_SESSIONS_WORKBOOK if args.all_sessions else DEFAULT_WORKBOOK)
    if not wb_path.exists():
        sys.exit(f"workbook not found: {wb_path} (the validation workbooks are untracked; copy it into validation_data/)")
    all_rows, skipped, total, mode_header = read_rows(wb_path, args.sheet)
    if not all_rows:
        sys.exit(f"{wb_path.name}: no usable rows (skipped: {dict(skipped)})")

    if args.literature_template:
        foods = sorted({r.food for r in all_rows})
        print(json.dumps([{"food": f, "density": None, "provenance": ""} for f in foods], indent=2))
        return 0

    rows, copies = mark_duplicates(all_rows)
    curated, fao = load_curated(), load_fao()
    literature, lit_rejected = ({}, [])
    if args.literature:
        literature, lit_rejected = load_literature(args.literature)
    harness = load_harness_constants()
    foods = {r.food for r in all_rows}
    key_msgs = []
    if args.literature:
        key_msgs.append(key_check(f"literature ({args.literature.name})", literature, foods)[0])
    key_msgs.append(key_check("harness SESSION_0731 (diagnostic column only)", harness, foods)[0])
    for m in key_msgs + lit_rejected:
        print(f"[key check] {m}", file=sys.stderr)

    assign_priors(all_rows, curated, fao, literature, harness, args.head_noun_gate)
    provenance = provenance_lines(rows)
    xcheck = []
    for other in (DEFAULT_WORKBOOK, ALL_SESSIONS_WORKBOOK):
        if other.exists() and other.resolve() != wb_path.resolve():
            xcheck += cross_workbook_check(rows, copies, other, args.sheet)
    report, verdict, elig = build_report(rows, copies, skipped, total, mode_header, wb_path, args, key_msgs, lit_rejected,
                                         literature, harness, provenance, xcheck)

    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(report + "\n")
        print(f"[written] {args.out}", file=sys.stderr)
    if args.csv:
        args.csv.parent.mkdir(parents=True, exist_ok=True)
        write_csv(args.csv, all_rows, args.medium_max)
        print(f"[written] {args.csv}", file=sys.stderr)
    if not (args.quiet and args.out):
        print(report)
    print(f"[verdict] {verdict} over {len(elig)} Table-2 rows of {len(rows)} distinct ({len(all_rows)} usable, {len(copies)} duplicate copies dropped)",
          file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
