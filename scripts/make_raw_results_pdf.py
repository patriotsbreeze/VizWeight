#!/usr/bin/env python3
"""Render a validation-session raw-results PDF.

Companion to the per-date CSVs in ``validation_data/``. Called with no CSV it
emits the empty session scaffold (headers + blank tables, ready to fill);
called with a CSV it renders the recorded rows in the same layout, so the
scaffold and the filled sheet are the same document at two points in time.

    # empty scaffold for a new session
    python3 scripts/make_raw_results_pdf.py --date 081426

    # same document, once the session data exists
    python3 scripts/make_raw_results_pdf.py --date 081426 \
        --csv validation_data/081426_viznutrition_data.csv

The CSV schema is the canonical one used by 071726_viznutrition_data.csv:

    Mode,Meal,Food,Actual grams,Predicted grams,Predicted calories (kcal),
    Protein (g),Carbs (g),Fat (g),Volume estimate (cm3)

Rows are grouped by Mode, then by Meal (plate). Mode strings that match the
standard capture modes are ordered and titled as below; anything else is kept
in first-seen order under its own heading, so a session that adds a mode (or a
commercial baseline) needs no code change.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
from collections import OrderedDict
from pathlib import Path

from reportlab.lib import colors
from reportlab.lib.enums import TA_LEFT
from reportlab.lib.pagesizes import letter, landscape
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import inch
from reportlab.platypus import (
    PageBreak,
    Paragraph,
    SimpleDocTemplate,
    Spacer,
    Table,
    TableStyle,
)

REPO_ROOT = Path(__file__).resolve().parent.parent

# Canonical CSV header, in order.
CSV_COLUMNS = [
    "Mode",
    "Meal",
    "Food",
    "Actual grams",
    "Predicted grams",
    "Predicted calories (kcal)",
    "Protein (g)",
    "Carbs (g)",
    "Fat (g)",
    "Volume estimate (cm3)",
]

# Table columns as they appear in the PDF. "Gram err %" is derived from
# actual/predicted, not recorded — everything else is verbatim from the CSV.
TABLE_HEADER = [
    "Meal (plate)",
    "Food",
    "Actual\ng",
    "Predicted\ng",
    "Gram\nerr %",
    "Predicted\nkcal",
    "Protein\ng",
    "Carbs\ng",
    "Fat\ng",
    "Volume\ncm³",
]

COL_WIDTHS = [
    2.45 * inch,  # Meal
    1.85 * inch,  # Food
    0.62 * inch,  # Actual g
    0.72 * inch,  # Predicted g
    0.62 * inch,  # Gram err %
    0.72 * inch,  # kcal
    0.60 * inch,  # Protein
    0.58 * inch,  # Carbs
    0.52 * inch,  # Fat
    0.72 * inch,  # Volume
]

# Standard capture modes, in report order. Keys are the Mode strings written in
# the CSV; values are the section headings.
STANDARD_MODES = OrderedDict(
    [
        ("top + side (with weight)", "Top + Side — with scale"),
        ("top + 45 (with weight)", "Top + 45° — with scale (H2 hybrid)"),
        ("top + 45 (photo only)", "Top + 45° — photo only (no scale)"),
        ("quick scan (with weight)", "Quick Scan — with scale"),
        ("snapcalorie", "SnapCalorie — commercial baseline"),
    ]
)

# Session metadata rows. Values are filled in by hand (or via --meta) once the
# session is run; the scaffold ships them blank.
METADATA_FIELDS = [
    "Session date",
    "Operator",
    "Device / iOS",
    "App build (commit)",
    "Scale (make, resolution)",
    "Foods used",
    "Plates captured",
    "Modes captured",
    "Nutrition reference",
    "Baseline app / version",
]

PROTOCOL_NOTES = [
    "Every food is weighed individually on a gram scale before plating; the "
    "recorded actual grams are whole-object mass, including inedible parts.",
    "The same plate is measured with each capture mode and with the commercial "
    "baseline app, foods identical across modes.",
    "Grams are scored per food against the scale. Plate calories are scored "
    "against Σ actual grams × (1 − SR-28 refuse) × "
    "hand-verified USDA rows.",
    "Food identification is confirmed at the in-app confirmation step before "
    "results are recorded; any correction made there is noted in Observations.",
    "Gram err % is derived as (predicted − actual) / actual; every other "
    "column is transcribed verbatim from the session output.",
]


def build_styles() -> dict:
    styles = getSampleStyleSheet()
    return {
        "title": ParagraphStyle(
            "RawTitle",
            parent=styles["Title"],
            fontName="Helvetica-Bold",
            fontSize=17,
            leading=21,
            alignment=TA_LEFT,
            spaceAfter=2,
            textColor=colors.HexColor("#111111"),
        ),
        "subtitle": ParagraphStyle(
            "RawSubtitle",
            parent=styles["Normal"],
            fontName="Helvetica",
            fontSize=10.5,
            leading=14,
            textColor=colors.HexColor("#555555"),
            spaceAfter=14,
        ),
        "section": ParagraphStyle(
            "RawSection",
            parent=styles["Heading2"],
            fontName="Helvetica-Bold",
            fontSize=12,
            leading=15,
            spaceBefore=14,
            spaceAfter=6,
            textColor=colors.HexColor("#111111"),
        ),
        "mode": ParagraphStyle(
            "RawMode",
            parent=styles["Heading2"],
            fontName="Helvetica-Bold",
            fontSize=12,
            leading=15,
            spaceBefore=14,
            spaceAfter=6,
            textColor=colors.HexColor("#111111"),
            keepWithNext=1,
        ),
        "body": ParagraphStyle(
            "RawBody",
            parent=styles["Normal"],
            fontName="Helvetica",
            fontSize=8.8,
            leading=12,
            textColor=colors.HexColor("#333333"),
        ),
        "note": ParagraphStyle(
            "RawNote",
            parent=styles["Normal"],
            fontName="Helvetica-Oblique",
            fontSize=8.2,
            leading=11,
            textColor=colors.HexColor("#666666"),
        ),
    }


def parse_date_code(code: str) -> dt.date:
    """MMDDYY -> date. Two-digit years map into 2000-2099."""
    if len(code) != 6 or not code.isdigit():
        raise argparse.ArgumentTypeError(
            f"date code must be 6 digits, MMDDYY (got {code!r})"
        )
    month, day, year = int(code[:2]), int(code[2:4]), int(code[4:])
    return dt.date(2000 + year, month, day)


def read_rows(csv_path: Path) -> list[dict]:
    with csv_path.open(newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        missing = [c for c in CSV_COLUMNS if c not in (reader.fieldnames or [])]
        if missing:
            raise SystemExit(
                f"{csv_path}: missing required column(s): {', '.join(missing)}"
            )
        return [row for row in reader if any((v or "").strip() for v in row.values())]


def group_by_mode(rows: list[dict]) -> "OrderedDict[str, list[dict]]":
    """Group rows by Mode: standard modes first in report order, then the rest
    in first-seen order."""
    seen: "OrderedDict[str, list[dict]]" = OrderedDict()
    for row in rows:
        seen.setdefault((row["Mode"] or "").strip(), []).append(row)

    grouped: "OrderedDict[str, list[dict]]" = OrderedDict()
    for key in STANDARD_MODES:
        for mode, mode_rows in seen.items():
            if mode.lower() == key:
                grouped[mode] = mode_rows
    for mode, mode_rows in seen.items():
        grouped.setdefault(mode, mode_rows)
    return grouped


def mode_heading(mode: str) -> str:
    return STANDARD_MODES.get(mode.strip().lower(), mode.strip() or "Unlabelled mode")


def gram_error(actual: str, predicted: str) -> str:
    try:
        a, p = float(actual), float(predicted)
    except (TypeError, ValueError):
        return ""
    if a == 0:
        return ""
    return f"{(p - a) / a * 100:+.1f}"


def metadata_table(date_code: str, session_date: dt.date, overrides: dict) -> Table:
    values = {"Session date": session_date.strftime("%m/%d/%y (%A)")}
    values.update(overrides)
    data = [[field, values.get(field, "")] for field in METADATA_FIELDS]
    table = Table(data, colWidths=[1.9 * inch, 5.3 * inch], hAlign="LEFT")
    table.setStyle(
        TableStyle(
            [
                ("FONTNAME", (0, 0), (0, -1), "Helvetica-Bold"),
                ("FONTNAME", (1, 0), (1, -1), "Helvetica"),
                ("FONTSIZE", (0, 0), (-1, -1), 8.8),
                ("TEXTCOLOR", (0, 0), (0, -1), colors.HexColor("#333333")),
                ("TEXTCOLOR", (1, 0), (1, -1), colors.HexColor("#111111")),
                ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
                ("TOPPADDING", (0, 0), (-1, -1), 4),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
                ("LEFTPADDING", (0, 0), (-1, -1), 6),
                ("LINEBELOW", (0, 0), (-1, -2), 0.4, colors.HexColor("#DDDDDD")),
                ("BOX", (0, 0), (-1, -1), 0.6, colors.HexColor("#BBBBBB")),
                ("BACKGROUND", (0, 0), (0, -1), colors.HexColor("#F5F5F5")),
            ]
        )
    )
    return table


def results_table(mode_rows: list[dict], blank_rows: int) -> Table:
    """One mode's table. With no rows, emits `blank_rows` empty lines to write
    into; the header and column widths are identical either way."""
    data = [list(TABLE_HEADER)]
    meal_start_indices: list[int] = []
    last_meal = None

    if mode_rows:
        for row in mode_rows:
            meal = (row["Meal"] or "").strip()
            if meal != last_meal:
                meal_start_indices.append(len(data))
                last_meal = meal
                meal_cell = meal
            else:
                meal_cell = ""
            data.append(
                [
                    meal_cell,
                    (row["Food"] or "").strip(),
                    (row["Actual grams"] or "").strip(),
                    (row["Predicted grams"] or "").strip(),
                    gram_error(row["Actual grams"], row["Predicted grams"]),
                    (row["Predicted calories (kcal)"] or "").strip(),
                    (row["Protein (g)"] or "").strip(),
                    (row["Carbs (g)"] or "").strip(),
                    (row["Fat (g)"] or "").strip(),
                    (row["Volume estimate (cm3)"] or "").strip(),
                ]
            )
    else:
        for _ in range(blank_rows):
            data.append([""] * len(TABLE_HEADER))

    style = [
        ("FONTNAME", (0, 0), (-1, 0), "Helvetica-Bold"),
        ("FONTNAME", (0, 1), (-1, -1), "Helvetica"),
        ("FONTSIZE", (0, 0), (-1, 0), 7.6),
        ("FONTSIZE", (0, 1), (-1, -1), 8.2),
        ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#EDEDED")),
        ("TEXTCOLOR", (0, 0), (-1, 0), colors.HexColor("#111111")),
        ("TEXTCOLOR", (0, 1), (-1, -1), colors.HexColor("#222222")),
        ("ALIGN", (2, 0), (-1, -1), "RIGHT"),
        ("ALIGN", (2, 0), (-1, 0), "CENTER"),
        ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
        ("TOPPADDING", (0, 0), (-1, -1), 3.5),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 3.5),
        ("LEFTPADDING", (0, 0), (-1, -1), 5),
        ("RIGHTPADDING", (0, 0), (-1, -1), 5),
        ("GRID", (0, 0), (-1, -1), 0.35, colors.HexColor("#CCCCCC")),
        ("BOX", (0, 0), (-1, -1), 0.7, colors.HexColor("#888888")),
        ("LINEBELOW", (0, 0), (-1, 0), 0.7, colors.HexColor("#888888")),
    ]
    # Rule above each new plate so plates stay visually separable.
    for idx in meal_start_indices[1:]:
        style.append(
            ("LINEABOVE", (0, idx), (-1, idx), 0.7, colors.HexColor("#888888"))
        )

    table = Table(data, colWidths=COL_WIDTHS, hAlign="LEFT", repeatRows=1)
    table.setStyle(TableStyle(style))
    return table


def build_story(
    date_code: str,
    session_date: dt.date,
    grouped: "OrderedDict[str, list[dict]]",
    blank_rows: int,
    meta_overrides: dict,
) -> list:
    st = build_styles()
    story: list = []

    story.append(Paragraph("VizNutrition3 — Raw Validation Results", st["title"]))
    story.append(
        Paragraph(
            f"Session {session_date.strftime('%m/%d/%y')} "
            f"&nbsp;&middot;&nbsp; <font face='Helvetica-Bold'>{date_code}</font>"
            " &nbsp;&middot;&nbsp; per-food gram-scale ground truth",
            st["subtitle"],
        )
    )

    story.append(Paragraph("Session", st["section"]))
    story.append(metadata_table(date_code, session_date, meta_overrides))

    story.append(Paragraph("Protocol", st["section"]))
    for note in PROTOCOL_NOTES:
        story.append(Paragraph(f"•&nbsp;&nbsp;{note}", st["body"]))
        story.append(Spacer(1, 3))

    story.append(PageBreak())
    story.append(Paragraph("Raw results", st["section"]))
    story.append(
        Paragraph(
            "One row per food per plate, as recorded. Blank cells are "
            "measurements not taken in this session.",
            st["note"],
        )
    )
    story.append(Spacer(1, 8))

    for mode, mode_rows in grouped.items():
        # keepWithNext on the heading style stops a mode heading stranding at a
        # page foot; the table itself repeats its header row when it splits.
        story.append(Paragraph(mode_heading(mode), st["mode"]))
        story.append(results_table(mode_rows, blank_rows))
        story.append(Spacer(1, 6))

    story.append(PageBreak())
    story.append(Paragraph("Observations", st["section"]))
    story.append(
        Paragraph(
            "Identification corrections, failed or repeated captures, contested "
            "reference rows, and anything else that affects how a row should be "
            "read.",
            st["note"],
        )
    )
    story.append(Spacer(1, 8))
    notes_table = Table(
        [[""] for _ in range(14)], colWidths=[7.2 * inch], rowHeights=0.32 * inch
    )
    notes_table.setStyle(
        TableStyle(
            [
                ("LINEBELOW", (0, 0), (-1, -1), 0.35, colors.HexColor("#DDDDDD")),
                ("TOPPADDING", (0, 0), (-1, -1), 2),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 2),
            ]
        )
    )
    story.append(notes_table)
    return story


def make_footer(date_code: str):
    def footer(canvas, doc):
        canvas.saveState()
        canvas.setFont("Helvetica", 7.5)
        canvas.setFillColor(colors.HexColor("#888888"))
        canvas.drawString(
            doc.leftMargin,
            0.45 * inch,
            f"VizNutrition3 validation — raw results {date_code}",
        )
        canvas.drawRightString(
            doc.pagesize[0] - doc.rightMargin, 0.45 * inch, f"Page {doc.page}"
        )
        canvas.restoreState()

    return footer


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--date", required=True, help="session date code, MMDDYY (e.g. 081426)"
    )
    parser.add_argument(
        "--csv",
        type=Path,
        help="session CSV; omit to emit the empty scaffold",
    )
    parser.add_argument(
        "--out",
        type=Path,
        help="output path (default: validation_data/<date>_raw_results.pdf)",
    )
    parser.add_argument(
        "--blank-rows",
        type=int,
        default=10,
        help="empty rows per mode table in the scaffold (default: 10)",
    )
    parser.add_argument(
        "--meta",
        action="append",
        default=[],
        metavar="FIELD=VALUE",
        help="prefill a session metadata field, repeatable "
        '(e.g. --meta "Operator=BL")',
    )
    args = parser.parse_args()

    session_date = parse_date_code(args.date)
    out_path = args.out or REPO_ROOT / "validation_data" / f"{args.date}_raw_results.pdf"
    out_path.parent.mkdir(parents=True, exist_ok=True)

    overrides = {}
    for item in args.meta:
        field, sep, value = item.partition("=")
        if not sep:
            raise SystemExit(f"--meta expects FIELD=VALUE (got {item!r})")
        overrides[field.strip()] = value.strip()

    if args.csv:
        grouped = group_by_mode(read_rows(args.csv))
        if not grouped:
            raise SystemExit(f"{args.csv}: no data rows")
    else:
        grouped = OrderedDict((mode, []) for mode in STANDARD_MODES)

    doc = SimpleDocTemplate(
        str(out_path),
        pagesize=landscape(letter),
        leftMargin=0.7 * inch,
        rightMargin=0.7 * inch,
        topMargin=0.65 * inch,
        bottomMargin=0.7 * inch,
        title=f"VizNutrition3 raw validation results — {args.date}",
        author="VizNutrition3",
        subject="Per-food gram-scale validation session",
    )
    footer = make_footer(args.date)
    doc.build(
        build_story(args.date, session_date, grouped, args.blank_rows, overrides),
        onFirstPage=footer,
        onLaterPages=footer,
    )

    n_rows = sum(len(v) for v in grouped.values())
    kind = f"{n_rows} rows" if n_rows else "empty scaffold"
    try:
        shown = out_path.resolve().relative_to(REPO_ROOT)
    except ValueError:
        shown = out_path
    print(f"wrote {shown} ({kind})")


if __name__ == "__main__":
    main()
