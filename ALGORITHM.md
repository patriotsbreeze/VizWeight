# VizNutrition3 — algorithm reference

How the app turns a LiDAR scan of a plate into "grams eaten per food" and the calories that follow, written so a new engineer can follow one plate end to end and then look any formula up.

**Part 1** is a walkthrough: the pipeline in one screen, one worked plate carried through every step, and a table of what changed in this version. **Part 2** is the appendix: symbols, every formula with its file and line, the constants, the data sources, what is legacy, what is known to be wrong, and a calibration protocol for the volume estimator.

Conventions used throughout:

- **Shipping path only.** Everything below describes `ConsumedViewModel.compute()` (ViewModels/ConsumedViewModel.swift:744-1179), the before/after "calories consumed" flow that `HomeView` opens. `ResultsViewModel` (the single-meal flow) still compiles but no UI reaches it; it is covered only in §2.5.
- **OLD / NEW.** OLD is the pipeline as it shipped before serving anchoring, the per-food Barcode and Label scan modes, last-write-wins overrides and the mass instrumentation (git `38294d3`). NEW is this working tree: `main` at `9803d7e` plus the weighted label split (`bf444cc`, counted label items held fixed in the weighted split; `4319e3f`, the live results-screen re-split). Where step 8b says **"the previous build"** it means `main` at `9803d7e`, whose weighted split took a counted label item in as a *weight* (`604ac1d`). Where a step's numbers differ the walkthrough shows both. Where they are identical only one is shown, and the "byte-identical" column in §1.5 says why.
- **`file:line` references** are to the working tree of 2026-09-18, except four files the weighted label split rewrote — `ViewModels/ConsumedViewModel.swift`, `Views/Consumed/ConsumedResultsView.swift`, `Views/Consumed/PortionSliderView.swift` and `Models/FoodComponent.swift` — whose citations were re-derived symbol by symbol on 2026-10-08. Line numbers rot; the symbol name beside each one does not. Seven files were rewritten by the instrumentation pass (Track D) while this document was first written — `ViewModels/ConsumedViewModel.swift`, `Services/MealAnalyzer.swift`, `Views/Consumed/ConsumedResultsView.swift`, `Views/History/MealDetailView.swift`, `ViewModels/ResultsViewModel.swift`, `Models/FoodComponent.swift` and `Models/MealEntry.swift`; every citation into those files was re-derived against the tree at 23:58 on 2026-09-18, after that pass's last edit. If one moves again, re-sweep it by symbol. The symbols themselves will not change.
- **Units.** Volumes in cm³ (the estimators work in metres and convert once), masses in grams, densities in g/cm³, macros on a 0.1 grid.
- Formulas are given twice: a plain-ASCII line you can paste into a calculator, and a rendered block.

---

## Part 1 — Walkthrough

### 1.1 Purpose

The app answers one question per meal: **how many grams of each food did you eat, and what macros does that imply?** It has two ways to get there, chosen on the Home screen (`HomeView.offeredModes`, Views/Home/HomeView.swift:16):

| Mode | `ScanQuality` | Capture | What anchors the total |
|---|---|---|---|
| Photo + Weight | `.topOblique` | top view + 45° view, before and after eating | a kitchen scale: consumed = before weight − after weight, exactly |
| Photo Only (No Scale) | `.photoOnly` | same capture, no scale | nothing — each food's grams come from its own geometry fused with an AI portion estimate |

Both modes run: scan before → confirm foods → (weigh) → scan after, or "I ate everything" → confirm → (weigh) → compute → results → save.

The two identities everything else serves:

```
no scale : consumed_i = max(0, m_before_i - m_after_i)      where m = fuse(V * rho, LLM grams)
scale    : C = W_before - W_after, shared three ways (step 8b, F25), with F_i = pieces eaten * grams per piece
           no counted label item (B empty)   : consumed_i = C * w_i / sum_j w_j
           some, the rest N, sum F <= C      : consumed_i = F_i for i in B ;  consumed_i = (C - sum F) * w_i / sum_{j in N} w_j for i in N
           every item in B, or sum F > C     : consumed_i = C * F_i / sum F for i in B ;  0 for the rest (sum F > C warns)
```

$$
\text{no scale: } c_i = \max(0,\; m^{\text{before}}_i - m^{\text{after}}_i), \qquad
\text{scale: } c_i = \begin{cases}
C\,\dfrac{w_i}{\sum_j w_j} & \mathcal B = \varnothing\\[4pt]
F_i & i\in\mathcal B,\ \mathcal N\neq\varnothing,\ \Sigma_F \le C\\[4pt]
(C-\Sigma_F)\,\dfrac{w_i}{\sum_{j\in\mathcal N} w_j} & i\in\mathcal N,\ \Sigma_F \le C\\[4pt]
C\,\dfrac{F_i}{\Sigma_F} & i\in\mathcal B,\ (\mathcal N=\varnothing \lor \Sigma_F > C)\\[4pt]
0 & i\in\mathcal N,\ \Sigma_F > C
\end{cases},\quad C = W_{\text{before}} - W_{\text{after}}
$$

NEW in this version: when a food's nutrition comes from a **Branded row or a scanned label whose serving is countable** ("3 COOKIES (34g)"), its grams come from *pieces counted on the plate × grams per piece* instead of volume × density; when the serving is a **volume measure** ("1/2 cup (55g)") the label's own density replaces the generic prior. On a **weighted** plate a counted label item is **held fixed** at exactly pieces eaten × grams per piece, and every other food shares what is left of the scale total by the standard split run on those foods alone; when every food is a counted label item the label grams are scaled to the total instead, and when the label grams exceed the scale total they are shrunk to it, the other foods get nothing and the label rows warn. Volume-type servings (which keep the density swap) and grams-only servings are never held; they share the remainder like any other food. On the results screen a weighted plate re-splits live when a label is scanned or the stepper or slider moves, so the headline always stays the scale reading (step 12). All of it is gated so a plate with no branded/label item computes byte-identical numbers and makes no extra network call (`ServingAnchoredMass.gate`, Models/ServingSize.swift:332), and a weighted plate with no *counted* label item takes the previous build's split call verbatim.

### 1.2 The pipeline in one screen

Each box names the class that owns it. Boxes 1–4 run once per frame (before and after); 5–13 run in `compute()`.

```
 ┌──────────────────────────┐
 │ 1  CAPTURE               │  LiDARCaptureService (+ ARScanViewController / ScanView guidance)
 │ depth frames → world     │  → CapturedFrame { pointCloud, rgbImage, camera, meshTriangles,
 │ point cloud + mesh       │                    meshAnchorCount, keyframes[top, 45°] }
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 2  IDENTIFY + CONFIRM    │  FoodIdentificationService (Gemini) → FoodConfirmView.resolve
 │ names, bboxes, flags;    │  BrandedProductPickerView · LabelScanView(.barcode | .label)
 │ brand pick / suggestion  │  NutritionLabelService · BrandedFoodService
 │ / scan → FoodResolution  │  ConsumedViewModel.confirmBeforeFoods / mergeResolution
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 3  SEGMENT               │  MealAnalyzer.computeVolumes: PointCloudProcessor.detectTablePlaneY,
 │ one clean cloud per food │  FoodMaskService, PointCloud.subset / carved / largestCluster /
 │                          │  trimmingTopOutliers, the shed loop (detectSegmentSheetY)
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 4  VOLUME                │  TopSideVolume (shipping modes) · MeshVolume · ConvexHullBySlices ·
 │ V_raw and pvol per food  │  HeightMapVolume; PointCloudProcessor.detectLocalSupportY,
 │                          │  MealAnalyzer.slabBoundedPhotoVolume
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 5  DENSITY PRIOR         │  DensityDatabaseService: curated → FAO/INFOODS → Aqua-Calc → USDA
 │ rho, rho_max per food    │  → keyword fallback.  NEW: ServingAnchoredMass.applyDensityOverrides
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 6  LLM PORTION (+ COUNT) │  PortionEstimationService (grams per item)
 │                          │  NEW: PieceCountService (pieces per countable item)
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 7  FUSION                │  PhotoOnlyFusion.fuse, called through
 │ m_i = fuse(V·rho, LLM)   │  ConsumedViewModel.fuseIsolatingDensitySwaps
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 8  MASS PER FOOD         │  ConsumedViewModel.compute:  no scale → fusedConsumedMasses +
 │ served_i, consumed_i     │  anchoredConsumedMasses;  scale → weightedSplit: counted label items
 │                          │  fixed (labelPin) + attribute over the rest (hybrid | proportional)
 │                          │  | all-label rescale to C
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 9  NUTRITION per 100 g   │  FoodResolution.override if set, else NutritionService.fetchNutrition
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 10 REFUSE                │  RefuseAdjustment.edibleFraction(for:name:)
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 11 MACROS                │  ConsumedComponent.macros · MealMacros (tenths grid) ·
 │                          │  ConsumedViewModel.recomputeTotals
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 12 CORRECTIONS           │  PortionSlider / PortionScale · ServingSize · pieces stepper
 │ slider, servings, pieces │  (ConsumedViewModel.setConsumedMass / setPiecesEaten) · rescan
 │ rescan, re-split         │  (applyNutritionOverride → anchorAfterRescan | weightedRescan →
 │                          │  piece count) · weighted: resplitWeightedPlate on the frozen inputs
 └────────────┬─────────────┘
              ▼
 ┌──────────────────────────┐
 │ 13 SAVE + DIAGNOSTICS    │  ConsumedResultsView.makeFoodComponent → FoodComponent, MealEntry;
 │                          │  MassDiagnostics · [Anchor] / [Split] / [Mass] / [Plate] logs ·
 │                          │  MealDetailView
 └──────────────────────────┘
```

### 1.3 The worked plate

One plate is carried through every step: **an apple, three Oreo cookies, and a heap of granola**, eaten with leftovers (some apple and some granola remain; the cookies are gone). It is run four ways: Photo Only and Photo + Weight, each under OLD and NEW.

> **These inputs are assumed, realistic values chosen to exercise every branch — not a recorded session.** The volumes, the LLM grams, the piece counts and the scale readings were picked by hand; the density priors, the refuse fraction, the serving lines and every constant are the real ones from the code and bundled data. Every number downstream of this table was recomputed from the formulas in Part 2.

| Item | Identified name → nutrition source | V_raw (cm³) | pvol (cm³) | ρ prior (source), ρ_max | LLM grams (before) | After scan V (cm³), LLM |
|---|---|---|---|---|---|---|
| Apple | "apple", generic — USDA SR Legacy 171688 *Apples, raw, with skin*, SR-28 refuse 0.10 | 206.1 | 206.1 | 0.82 (curated `apple`), 0.92 | 150 | 98, 80 |
| Oreo cookies | "oreo cookies" — Branded row, household serving **"3 COOKIES (34g)"** | 45.0 | 45.0 | 0.90 (keyword fallback, both network tiers assumed to miss), 1.20 | 36 | **absent** |
| Granola | "granola" — Branded row, household serving **"1/2 cup (55g)"** | 165.0 | 138.0 | 0.45 (curated `granola`), 0.60 → **NEW 0.465 (label serving), 0.535** | 30 | 40, 12 |
| Scale (Photo + Weight only) | | | | | **660 g before → 502 g after: C = 158 g** | |

On the after frame no local-support raise is assumed, so its V_raw and pvol coincide (98 and 40 cm³ under both volume selectors).

Assumed per-100 g profiles (realistic label / database values, again not a recording):

| Item | Source | kcal | protein | carbs | fat | fiber | Edible basis |
|---|---|---|---|---|---|---|---|
| Apple | USDA 171688 | 52 | 0.26 | 13.81 | 0.17 | 2.4 | no — refuse 0.10 applies |
| Oreo cookies | Brand Database (160 kcal / 34 g serving) | 470.6 | 2.94 | 73.53 | 20.59 | 2.94 | yes |
| Granola | Brand Database (240 kcal / 55 g serving) | 436.4 | 9.09 | 72.73 | 14.55 | 7.27 | yes |

What OLD and NEW disagree on for this plate, in one line each:

- **Oreo** — NEW: the serving is countable, so its grams are *3 counted cookies × 11.333 g* = 34.0 g — on the no-scale plate, and on the weighted plate too, where the 34.0 g is held fixed out of C and apple + granola share the remaining 158 − 34 = 124 g; OLD: fusion of 45 cm³ × 0.90 with the 36 g LLM guess (no scale), or a 40.5 g weight in the scale split.
- **Granola** — NEW: "1/2 cup (55g)" implies ρ = 55 ÷ (0.5 × 236.588) = 0.465 g/cm³, which replaces the curated 0.45 on both frames; OLD: 0.45. A volume-type serving is never held fixed: on the weighted plate the granola stays a free food and only its density changes.
- **Apple** — identical in both on the no-scale plate, by construction (§1.4 step 7 and step 8a). On the weighted plate its weight is unchanged, but its grams move 75.54 → 74.90 through the remainder it shares with the granola (step 8b).

### 1.4 The steps

#### Step 1 — Capture (`LiDARCaptureService`)

Every third ARKit frame while tracking is `.normal` (Services/LiDARCaptureService.swift:414, :418) is unprojected from the smoothed depth map into world space and merged into a voxel accumulator:

```
x = (col - cx/sx) / (fx/sx) * d ;  y = (row - cy/sy) / (fy/sy) * d ;  world = camToWorld * [x, -y, -d, 1]
```

$$
\begin{aligned}
x &= \frac{\mathrm{col} - c_x/s_x}{f_x/s_x}\, d, \qquad y = \frac{\mathrm{row} - c_y/s_y}{f_y/s_y}\, d,\\
\mathbf{p}_{\text{world}} &= T_{\text{cam}\to\text{world}} \cdot [\,x,\ -y,\ -d,\ 1\,]^{\mathsf T}
\end{aligned}
$$

(`buildPointCloud`, :279-285). Depth is clipped to 5–80 cm (:274), points quantised to a 4 mm grid (`accumulationVoxelSize`, :46) with last-write-wins per voxel and a 300 000 point cap (`maxAccumulatedPoints`, :47). A first table-plane guess is the 15th-percentile Y of the first frame (`estimatePlaneY`, :324-330) and points within ±5 mm of it are dropped at capture (:316). Two RGB keyframes — the top view and the 45° view, classified by the camera's forward-Y against `ScanQuality.keyframeBands` (Models/ScanQuality.swift:88-95: top ≤ −0.90, oblique in (−0.82, −0.60]) — are kept for visual-hull carving, and the scene-reconstruction mesh anchors are flattened to world-space triangles at capture (`extractMeshTriangles`, :339-378).

*Worked plate:* one `CapturedFrame` per scan; the after scan for the apple/granola leftovers, no Oreo left on it.

#### Step 2 — Identify and confirm (`FoodIdentificationService`, `FoodConfirmView`, the scan sheet)

Gemini names each food and returns a bbox in 0–1000 image coordinates plus `is_granular`, `inedible_parts`, `is_packaged` and `brand_candidates` (Services/FoodIdentificationService.swift:27-41; temperature 0.1, 4096 output tokens, thinking "low", 2 attempts). The user confirms every food on a card. Beyond the name, a card can set the food's nutrition three ways, and NEW adds a fourth entry point:

| Action on the card | Payload on `FoodResolution` | `overrideSource` |
|---|---|---|
| Tap a brand candidate / "Search brands…" and pick a USDA Branded row | `brandRow` | `.brandRow` |
| Type a name and tap a suggestion (generic USDA or Branded) | `override` (+ `brandRow` if the suggestion was Branded) | `.suggestion` |
| **Scan label** (photo of the Nutrition Facts panel, Gemini reads it) | `labelScan` with `sourceKind == .label` | `.scan` |
| **NEW — Scan barcode** (code only, no photo of the panel) | `labelScan` with `sourceKind == .barcode` | `.scan` |

**NEW — last-write-wins.** Each action stamps `ItemState.lastOverride` (Views/Results/FoodConfirmView.swift:61; stamped at :122-123, :132, :410-412, :506). The winner is the slot touched last *if its payload is still on the card*, else the first present of scan → suggestion → brand row:

```
winner = lastOverride if present(lastOverride) else first present of [scan, suggestion, brandRow]
present(brandRow) = choice is .brand ; present(suggestion) = pickedSuggestion != nil ; present(scan) = labelScan != nil
```

$$
\text{winner} = \begin{cases} \ell & \text{if } \ell = \texttt{lastOverride} \text{ and present}(\ell) \\ \text{first present of } (\text{scan}, \text{suggestion}, \text{brandRow}) & \text{otherwise} \end{cases}
$$

(`effectiveOverride`, :594-608). `resolve` (:622-693) writes the winner's per-100 g profile into `override`, records it in `overrideSource`, and **always carries `labelScan`** so a losing scan can still be shown ("Not in use — your later brand pick / suggestion sets the nutrition", with a *Use* button) and re-seeded on the after card (`defaultState`, :149-). The after card is authoritative — a cleared scan or a deselected brand row sticks; the only carry-forward in `ConsumedViewModel.mergeResolution` (ViewModels/ConsumedViewModel.swift:660, the static rule; the instance method at :648 calls it) is a tapped *generic* suggestion under an unchanged name, because the card cannot always re-seed that one.

Two different serving accessors come out of this (Models/FoodResolution.swift:78-101):

- `serving` — permissive, for **display** (slider text): the winner's serving, then any carried payload's.
- `anchorServing` — strict, for **mass**: only the winner's own serving. `.scan` → the label's serving line, else the barcode row's; `.brandRow` → the row's; `.suggestion` → the row's only if the suggestion was Branded; nil → nil. A carried, losing scan never anchors.

**NEW — Barcode mode** (`LabelScanView(mode: .barcode)`, Views/LabelScan/LabelScanView.swift:8-11, coordinator :347-533). The live camera reads EAN-13 / EAN-8 / UPC-E only (`LabelCameraController.swift:26`, :137; EAN-13 covers UPC-A), the digits go to `BrandedFoodService.lookup(gtin:)` (Services/BrandedFoodService.swift:85-95), which tries the scanned string, its 12-digit and its 14-digit zero-padded forms (`gtinQueryVariants`, :132-141) and accepts a row only if its own `gtinUpc` matches ignoring leading zeros (`gtinMatches`, :144-149). A hit becomes `NutritionLabelService.barcodeOutcome` (Services/NutritionLabelService.swift:263-270: source `.brandDB`, no warnings, the row's serving, clarity `.clear`) shown for review; a miss shows "Barcode <gtin> isn't in the USDA Branded Foods database" with *Scan again*, *Scan label instead* and a photo picker. A picked photo is run through Vision's barcode detector and fed back in; **the same GTIN is retried after a miss** — barcode mode remembers nothing but the phase (`handleBarcode`, :420-455). `retake()` (:399-402) resets the resolved product **only in barcode mode**; label mode keeps a passively-seen barcode so it can still rescue the next attempt. `switchToLabel()` (:407-412) clears it unconditionally.

**NEW — Label mode with clarity.** The label prompt now asks for `"legibility": "clear"|"partial"|"unclear"` (:73-97); `readingClarity` (:138-145) maps that field alone — never the free-text notes — to `LabelScanOutcome.Clarity`, with a not-found or failed read counted as `.unclear` (:523). `merge` (:210-258) can only *raise* clarity: an Atwater-implausible read (§2.2 F37) with a barcode row present is replaced by the row and reported `.barcode`/`.unclear`; implausible without a row stays the label but becomes `.unclear`; a legible label that disagrees with its barcode row by >15% on energy keeps an informational warning. The review sheet shows the amber "This capture looks unclear — retake?" banner **only for `.unclear`** (:233-247), with *Retake* first and *Use anyway* second; `.partial` shows only its warnings.

**NEW — Serving-weight resolution.** A panel that prints per-serving values but no metric serving size used to dead-end: `normalize` returned nil, `merge` (handed `label: nil`, no barcode) returned nil, and `read()` landed on `.failed` — throwing away a per-serving column it had read perfectly. `LabelReading` now also carries `servingsPerContainer` and `netWeightGrams` (the prompt asks for both, converting oz/lb), and `NutritionLabelService.servingWeight(for:)` resolves a weight in order of directness:

| tier | source | note |
|---|---|---|
| printed metric mass | `.printed` | silent |
| printed millilitres | `.printedVolume` | existing 1 g/ml warning |
| `netWeightGrams ÷ servingsPerContainer` | `.package` | exact arithmetic on two printed numbers |

Every tier is gated by `0 < g ≤ LabelScanOutcome.maxServingGrams` (`plausibleServingGrams`), and the package tier additionally needs `servingsPerContainer ≥ 1` — a count below 1 would multiply rather than divide. The Atwater check is per 100 g and blind to a bad serving size, so this band is the only guard against "245" misread as "2450".

When all three miss, `needsServingWeight(_:)` is true and `LabelScanCoordinator` resolves one instead of failing (`Phase.needsServingWeight(LabelReading)`):

1. a barcode latched in the same capture → `.barcode`, applied **silently** (the row is already resolved; no network, no interruption);
2. otherwise the recovery sheet asks for the package's net weight (g/oz, `ServingSize.massOunceGrams`) plus the servings count when the panel didn't print it → `.package`;
3. *I don't know* → `BrandedProductPickerView(requiresServing: true)`, and the row the **user picks** supplies the weight → `.usdaRow`. The picker is used rather than the top FDC hit because a free-text search verifies nothing, unlike `lookup(gtin:)`'s `gtinMatches`;
4. failing that, the user states the serving weight → `.manual`;
5. giving up → `.failed`, naming what was missing.

The resolved weight goes back through the same pure `normalize(_:foodName:servingGramsOverride:)`, so the outcome is an ordinary `LabelScanOutcome` and nothing downstream changes. `servingWeightNote` puts the provenance in the warnings whenever the weight was not printed ("Serving weight (56.6 g) came from the package: 453 g ÷ 8 servings"), so a borrowed or typed figure never passes as the label's own. Crucially the label keeps **its own numbers** — unlike the pre-existing barcode rescue at :326-374, which replaces them with the database row's.

Deliberately not a tier: household measure × looked-up density. `volumeMillilitres` and the density chain would supply it, but tier 1 of that chain has no head-noun requirement (limitation 3 below), so an uncurated food silently lands on `raw kiwi fruit` — a wrong density here would mean a wrong serving weight and wrong calories with nothing to catch it. It also never helps "2 cookies".

`LabelScanCoordinator.actionableReason` also fixes a display bug: Gemini's free-text `notes` is appended to `warnings` first, so `.failed(warnings.first)` showed the model's commentary and buried the real reason.

**NEW — Review basis (display only).** The review sheet used to print a hardcoded `per 100 g`, which is the storage basis and appears nowhere on a US panel. It now defaults to **per serving as printed** with a `Per serving | Per 100 g` chip pair (`BasisChips`, Views/LabelScan/LabelScanView.swift), remembered in the app's only `@AppStorage` key, `NutritionBasis.storageKey == "scanReviewBasis"` (default `.perServing`). All of the logic is pure and unit-tested in `extension LabelScanOutcome` (Services/NutritionLabelService.swift, after `LabelScanOutcome`):

$$
\text{shown}(b) = \texttt{nutrition.scaled(toGrams:}\; g_b \texttt{)}, \qquad
g_b = \begin{cases} g_{\text{serving}} & b = \texttt{.perServing} \\ 100 & b = \texttt{.per100g} \end{cases}
$$

- `servingAmount` — `servingSize?.grams` gated to finite, `> 0`, `<= maxServingGrams` (1000). Both `serving` bridges only guard `g > 0`, and the Atwater check is per 100 g and blind to the serving size, so this band is the only thing standing between a misread "245 → 2450" and a tenfold per-serving column. Nil ⇒ the per-serving chip is greyed with `perServingUnavailableReason`; **no weight is invented and no unit is converted** (FDC's `MG`/`IU` are mis-entered grams, ~2.3% of Branded rows — converting 245 MG would give a 0.245 g serving).
- `resolvedBasis(preferred:)` downgrades the **display** to `.per100g` when `servingAmount == nil`. The stored preference is never rewritten, so one odd product cannot flip it for every later scan.
- Per serving is **computed, never the retained printed column.** For a US panel `normalize` stored `perServing × 100/g` unrounded, so `× g/100` is its exact inverse (150 → 61.224489795918366 → 150.0). Where a panel prints *both* columns the per-100 one wins the profile, so per serving reads `per100 × g/100` (139.8 against a printed 140) — deliberate: the sheet must show the number the pipeline will use, and a retained block would also have to be cleared in both barcode-rescue branches or silently pair the label's column with the database's values. `LabelScanOutcome` therefore gains **no stored property**.
- `servingIsVolume` (`ServingSize.isVolumeDeclared`) relabels the second chip *Per 100 ml* and the caption *per 100 ml*. Per serving stays available for a millilitre serving: those printed values are exact, and it is the per-100 **g** view that assumes 1 g/ml. `ServingSize.metricText` ("245 g" / "240 ml") now backs `oneServingText` and `equationText`, which said "g" for a millilitre serving until now (~18% of Branded rows are `ml`/`MLT`).
- `perServingWarnings` — amber badges shown in the per-serving basis only, since a bad serving weight cannot touch the per-100 view: serving `< 5 g` (values round to 0.0), `>= 400 g` (may be a per-container column, which this feature must never present as a serving), a volume household unit whose `derivedDensity` is nil (grams contradict the measure), and a `.barcode` outcome whose `servingSize` is not the row's own — `merge` prefers the label's serving line even in the branches where it just discarded the label's numbers (:217-225, :248-256), so the sheet says where each half came from rather than passing the scaled figure off as the database's.

`onResult(outcome)` still hands back the identical `LabelScanOutcome` with the identical `NutritionPer100g`; nothing in the mass, anchor, density or storage path sees this change. `FoodConfirmView.labelScanRow` reads the same key so the summary line keeps the basis the user just approved, while the brand-row and search-suggestion subtitles stay `kcal/100 g` — those are candidates to compare against each other, and a search hit has no serving at all.

On the results screen the same two buttons exist on every row (`ConsumedResultsView.swift:116-126`); a scan there goes through `applyNutritionOverride` (ViewModels/ConsumedViewModel.swift:1764-1818), which sets `overrideSource = .scan` and re-derives that row's macros from the stored grams. On a weighted plate a scan whose serving is countable then also counts that food's pieces on the stored photos and re-splits the scale total with the row held at its count (see step 12 for the rules and for what a scan does to the anchor).

*Worked plate:* apple confirmed as-is (no override). The user picks the Oreo Branded row on the confirm card — `overrideSource = .brandRow`, `anchorServing = ServingSize(grams: 34, householdText: "3 COOKIES (34g)")` — and the granola Branded row, `anchorServing = ServingSize(grams: 55, householdText: "1/2 cup (55g)")`. Under OLD the same picks set the nutrition but never the mass.

#### Step 3 — Segment (`MealAnalyzer.computeVolumes`, `PointCloudProcessor`, `FoodMaskService`)

1. **Table plane.** `detectTablePlaneY` (Services/PointCloudProcessor.swift:83-98): the mode of a 3 mm Y histogram over points within 0.40 m below the scene's 99th-percentile Y (so a visible floor cannot win). Points are kept between the plane and 0.30 m above it (`maxFoodHeight`, Services/MealAnalyzer.swift:49).
2. **Masks.** Vision subject-lifting (`FoodMaskService.masks`, Services/FoodMaskService.swift:37-132): an instance counts for a bbox when it covers ≥ 8% of the sampled pixels (:88); each foreground pixel gets exactly one owner — the nearest bbox centre in bbox-scaled coordinates among the bboxes (padded by 0.03) that claim its instance (`nearestOwner`, :225-240); a mask under 50 px falls back to the bbox (:129).
3. **Subset.** `PointCloud.subset` (Models/PointCloud.swift:31-90) keeps points whose projection (`.landscapeRight`) lands in the mask (or bbox), then a 0.20 m depth band from the 5th-percentile nearest distance so the wall behind the food is dropped.
4. **Carve, cluster, trim.** Points must lie inside the foreground silhouette of every keyframe that sees them (`carved(by:)`, :93); the largest 8-connected XZ blob on a 1 cm grid survives (`largestCluster`, :158); points above the 90th-percentile height + 2 cm are dropped (`trimmingTopOutliers`, :145-153).
5. **Shed loop** (MealAnalyzer.swift:169-240). Up to 4 passes try to cut a table/plate strip from the segment's bottom. Candidates: the flatness detector's sheet (`detectSegmentSheetY`, PointCloudProcessor.swift:42-74 — a 2-bin, 6 mm window within 9 mm of the base holding ≥ 20% of the points) and blind cuts at +10/+15/+20 mm when the segment is taller than 45 mm. A cut is kept only if

```
enoughLeft   : n_after >= max(30, n_before / 4)
footprintShrank : extent_after <= 0.85 * extent_before
maxCutY      : cut <= initialMinY + 0.022
isPlate      : fromDetector && (cut - tableY) > 0.015   → integration base rises to the cut
```

$$
\text{keep} \iff n' \ge \max(30, n/4)\ \wedge\ e' \le 0.85\,e\ \wedge\ y_{\text{cut}} \le y_{\min}^{(0)} + 0.022
$$

(:214-215, :189, :225). Only a detector-found sheet ≥ 15 mm above the table is a *plate* and raises the base; blind cuts remove junk but leave the base on the table.

6. **Instance refinement** (:242-264): project the cleaned cloud into each keyframe, vote on the Vision label under it (≥ 30% majority over ≥ 20 visible samples, `dominantLabel` :390-423) and carve against that single instance.

*Worked plate:* three clean clouds. Assume no plate was shed (all three items sit on a table), so `segmentBaseY = tableY`.

#### Step 4 — Volume (`TopSideVolume` and friends, local support, slab clamp)

Both shipping modes have `usesTopSide == true` (`ScanQuality.usesTopSide`, Models/ScanQuality.swift:71-73), so the selection chain (MealAnalyzer.swift:287-304) almost always lands on the first branch:

```
if useTopSide && topside > 0.5        → "topside"
elif mesh > 0.5 && meshTris >= 150    → "mesh"
elif entry.algorithm == "chbs" || isGranular → "hull"   (ConvexHullBySlices)
else                                  → "heightmap"
V_raw = max(volume, 0.1) ; measured = points >= 20 && volume > 0.5
```

$$
V_{\text{raw}} = \max(V_{\text{selected}}, 0.1),\qquad \text{measured} \iff n_{\text{pts}} \ge 20 \wedge V_{\text{selected}} > 0.5
$$

**TopSideVolume** (Algorithms/TopSideVolume.swift) slices the cloud along its PCA major axis into 60 slabs (`sliceCount`, :31). Per slab: width from the top view (the v-extent plus the median inter-sample gap, :118-123), peak height from the side view (90th-percentile h, :127). One fill factor for the whole item, point-weighted over dense slabs and clamped to [0.5, 1] (:148-152); midpoint integration (:161-167):

```
V = sum_i fill * w_i * h_i * (u_hi_i - u_lo_i) ;   fill = clamp( sum(mean_h * n) / sum(peak_h * n), 0.5, 1 )
```

$$
V = \sum_i \text{fill}\cdot w_i\, h_i\,(u^{\text{hi}}_i - u^{\text{lo}}_i),\qquad
\text{fill} = \operatorname{clamp}\!\left(\frac{\sum_i \bar h_i n_i}{\sum_i h^{\text{peak}}_i n_i},\,0.5,\,1\right)
$$

**Apple — the overhang / spheroid branch.** A whole fruit bulges above its contact patch, so a base column over-reads it. Two triggers (:205, :216-224): `baseNarrowing` (widest height-layer above 30% of the height and the base layer < 75% of it) or `roundedSolid` (tall: peak ≥ 0.6 × min footprint; dome: 0.64 ≤ fill ≤ 0.90; round: 0.7 ≤ W/L ≤ 1/0.7). Either replaces the integral (:230):

```
V_spheroid = pi/6 * L * W * H
```

$$
V = \frac{\pi}{6}\, L\, W\, H
$$

*Worked apple:* L = 7.30 cm, W = 7.30 cm, H = 7.386 cm → L·W·H = 393.60, π/6 × 393.60 = 206.09 ≈ **206.1 cm³**, the value the inputs table in §1.3 carries. The overhang decision is written into `volumeDebug` as `oh Y fill 0.72 asp 1.00 tall 1.01`.

**Photo-only counterfactual `pvol`** (:329-356). The global table plane can lock 1–3 cm below the surface an item actually rests on; every base-integrating estimator then adds footprint × offset of phantom volume. `detectLocalSupportY` (PointCloudProcessor.swift:124-215) measures the support from a ring of scene points just outside the item's footprint (1 cm cells, annulus between 2 and 5 cells out; band from global − 5 mm up to min(item floor + 10 mm, global + 50 mm); mode of a 3 mm histogram whose 2-bin window holds ≥ 20% of ≥ 40 ring points), falling back to the item's own 5th-percentile floor − 8 mm when nothing beside it returned depth. It is **raise-only**: clamped to ≤ item floor + 3 mm and ≤ global + 40 mm (`maxRaise`), and a raise ≤ 6 mm (`deadZone`) is a no-op. When it raises, the whole estimator chain is re-run from the new base (`photoOnlyVolume`, MealAnalyzer.swift:483-504) and the result is clamped by the **slab bound** (:458-468):

```
slab  = footprint_cm2 * raised_m * 100 * 1.2
pvol  = min( max(photoVolume, max(V_raw - slab, 0.1)), V_raw )
```

$$
\text{slab} = A_{\text{fp}}\cdot h_{\text{raise}}\cdot 100\cdot 1.2,\qquad
\text{pvol} = \min\!\big(\max(V_{\text{photo}},\ \max(V_{\text{raw}} - \text{slab},\,0.1)),\ V_{\text{raw}}\big)
$$

where `footprint_cm2` counts occupied 1 cm XZ cells (`footprintAreaCM2`, :471-479) and the 1.2 is slack for tilt and grid quantisation. `pvol` is computed in **every** mode but read only by the no-scale paths (`ConsumedViewModel.volumeSelector`, ViewModels/ConsumedViewModel.swift:738-742: weighted flows read `volumeCM3`, no-scale flows read `volumeCM3PhotoOnly` when > 0).

*Worked granola:* the slice integral from the table gives V_raw = 165.0. The support ring finds the heap's contact surface 9 mm above the global plane (source `ring`); re-integrating from there gives 138.0. Footprint 88 cm² → slab = 88 × 0.009 × 100 × 1.2 = **95.04 cm³**; floor = 165.0 − 95.04 = 69.96; the clamp leaves 138.0 inside [69.96, 165.0], so **pvol = 138.0**. `volumeDebug` gains `pbase 0.012(+9mm ring) slab 95 pvol 138`. *Apple and Oreo:* raise 0 (dead zone) → pvol = V_raw (206.1, 45.0).

An unmeasured item (fewer than 20 points, or every estimator ≈ 0) gets the mean of the measured volumes as a stand-in and `volumeMeasured = false` (:360-380) — the fusion treats it as having no geometry.

#### Step 5 — Density prior (`DensityDatabaseService`; NEW `ServingAnchoredMass.applyDensityOverrides`)

For each segment (MealAnalyzer.swift:120-136), first hit wins, never nil:

| Tier | Call | Data | Match rule |
|---|---|---|---|
| 1 | `lookup` (DensityDatabaseService.swift:114-116) | curated `FoodDensityDatabase.json`, 54 entries + aliases | exact name, else token overlap: `score = 100·headHit + overlap`, tie → longer term (:127-162). **No head-noun requirement** — see §2.6 |
| 2 | `lookupFAO` (:121-125) | `FAODensityDatabase.json`, 622 FAO/INFOODS rows filtered to 0.1–1.4 | same matcher, head noun **required** |
| 3 | `lookupFromAquaCalc` (:186-210) | Aqua-Calc API | head-noun gate on candidates (:232-237), then token overlap / non-UPC / brevity |
| 4 | `lookupFromUSDA` (:270-295) | FDC generic rows only (`dataType` SR Legacy, Foundation, FNDDS — Branded excluded, :303) | first head-noun hit; density = gramWeight ÷ (cup 236.588 / tbsp 14.787 / tsp 4.929 × amount) (:325-346) |
| 5 | `fallbackEntry` (:351-366) | keywords | salad/green/leaf 0.25; soup/broth/liquid 1.02; meat/fish/protein 1.02; rice/grain/cereal 0.75; else **0.90** [0.50, 1.20] σ 0.15 |

Tiers 2, 3 and 4 wrap a single number with `makeEntry` (:173-182; the FAO rows at load, :88): min = 0.85 ρ, max = 1.15 ρ, σ = 0.08 ρ, routing tag `chbs` when ρ < 0.6. Anything outside 0.1–1.4 is rejected (`isPlausibleFoodDensity`, :167-169).

**NEW — serving-derived density.** When the winner's `anchorServing` is a volume measure, `ServingSize.derivedDensity` (Models/ServingSize.swift:131-136):

```
rho_serving = grams / (count * ml(unit))     if unit is exactly one volume token and the serving was not declared in ml
accepted only if 0.1 <= rho_serving <= 1.4
```

$$
\rho_{\text{serving}} = \frac{g_{\text{serving}}}{n \cdot \mathrm{ml}(\text{unit})},\qquad 0.1 \le \rho_{\text{serving}} \le 1.4
$$

`volumeMillilitres` (:71-83) accepts cup 236.588, tbsp/tablespoon 14.787, tsp/teaspoon 4.929, ml 1, l/liter/litre 1000, pint 473.176, quart 946.353 and the one two-token form "fl oz" 29.5735; "cup dry", "cup prepared", oz and g give nil. A serving whose metric size was printed in **ml** is flagged `isVolumeDeclared` (Branded rows with `servingSizeUnit` ml/mlt, :282-288; label readings that fell back to `servingSizeML`, :295-301) and never derives a density — the ratio would be a circular 1.0. `ServingAnchoredMass.densityEntry` (:339-343) wraps the value with the same `makeEntry` band, named "<food> (label serving)", and `applyDensityOverrides` (:349-363) swaps it into `densityEntry` on **both** frames before anything reads a density (ViewModels/ConsumedViewModel.swift:819-840), appending `· ρ 0.465 (serving)` to `volumeDebug`. Duplicate keys on one plate (`skipKeys`, :797-798) are never swapped. The chain's *selection* in `MealAnalyzer` is untouched; the swap happens after `computeVolumes` returns, and `entry.algorithm` is read only for hull routing, which the top+side estimator pre-empts in both shipping modes.

*Worked plate:*
- Apple → exact name hit on curated `apple`: **0.82**, band [0.75, 0.92], σ 0.03.
- Oreo → "oreo cookies" matches no curated or FAO entry; Aqua-Calc and USDA are assumed to miss (offline, or no volumetric portion) → fallback default **0.90**, band [0.50, 1.20], σ 0.15.
- Granola → curated `granola`: **0.45**, band [0.32, 0.60], σ 0.10, tag `chbs` (irrelevant here — topside won).
- NEW granola: "1/2 cup (55g)" → `parseHousehold` strips the parenthetical, reads count 0.5, unit "cup" → ρ = 55 ÷ (0.5 × 236.588) = **0.46494 ≈ 0.465**, band [0.395, 0.535], σ 0.0372. The device log prints `[Anchor] granola: ρ 0.465 from label serving "1/2 cup (55g)" replaces granola 0.450`. The Oreo's "3 COOKIES" is not a volume unit → no density swap (it anchors by count instead, step 8).

#### Step 6 — LLM portion estimate (`PortionEstimationService`) and NEW piece count (`PieceCountService`)

Both branches call Gemini once for the before frame with every item's name and bbox and get grams per item (Services/PortionEstimationService.swift:37-57; temperature 0.1; answers outside 1–3000 g or with an inverted range are dropped to nil, :166-169; any failure → all nil). The prompt asks for the mass *as served, including inedible parts*. On the sentinel API key the service returns 120 g for every item (:188-192), so the pipeline is exercisable offline.

**NEW — piece count**, only on anchored plates and only for items whose winning serving is countable (`pieceCounts`, ViewModels/ConsumedViewModel.swift:1721-1738; no countable item → no call). `PieceCountService` (Services/PieceCountService.swift) sends the same bbox convention and the label's own count ("count in cookies (one label serving = 3 cookies)"), accepts finite answers in 0…500 rounded to the nearest half (:78-79), aligns by index then by unclaimed name, and never throws (all nil on failure). Options: temperature 0, 1024 tokens, 15 s, one attempt (:110-114). On the sentinel key it returns the serving count itself (:103-105).

Timing (ViewModels/ConsumedViewModel.swift:865-871): the before-frame portion call and the before-frame count are awaited at one shared point after the density swap; the after-frame count runs beside the after-volume sums for **both** branches (:847-857); the after-frame *portion* call is no-scale only (:1013). A weighted plate with no branded/label item therefore makes zero extra calls; a weighted plate with one makes exactly one extra call per frame in `compute()`. NEW: a label or barcode scanned on a weighted results row whose serving is countable adds one more call per frame, for that food alone — the before frame always, the after frame only when the after scan ran and still shows that food (`launchLabelCount`, :1900-1923; same `pieceCounts` prompt). No-scale results rows never count.

A serving is **countable** (`isCountable`, Models/ServingSize.swift:103-115) when its count is a whole number ≥ 1, no token of its unit is a measure word, and the original household text's parenthetical (lowercased — FDC stores "1 PACKAGE (2 BARS)") contains no count of a non-metric unit (`nonMetricCountPattern`, :119). So "3 COOKIES (34g)" is countable, "1 cup (245g)" is a measure, "1 PACKAGE (2 BARS)" is rejected.

*Worked plate:* before-frame LLM grams 150 / 36 / 30; after-frame 80 / 12. NEW: piece count sent for the Oreo only; Gemini answers **3** (the mock would also return 3). After frame: the Oreo is absent from the after foods, so the count request list is empty and **no after-count call is made**; `pieceCountAfter` stays nil. `resolutions["oreo cookies"].pieceCount = 3`.

#### Step 7 — Fusion (`PhotoOnlyFusion.fuse` through `ConsumedViewModel.fuseIsolatingDensitySwaps`)

Constants (Algorithms/PhotoOnlyFusion.swift:41-46): `sigmaLLM` 0.33, `sigmaGeomGood` 0.10, `sigmaGeomBad` 0.60, `gateLow` 0.6, `gateHigh` 1.6, `biasVolumeFloor` 0.2. Inputs per item: the **pvol** volume (both branches use `volumeSelector(usesScale: false)` for fusion, ViewModels/ConsumedViewModel.swift:935 and :1003), ρ, ρ_max, `volumeMeasured`, LLM grams.

**Stage 1 — shared base-plane bias** (:85-91): over items with a measured volume and a positive LLM guess,

```
delta_i = V_i - llm_i / rho_i ;  bias = max(0, min_i delta_i) if >= 2 such items else 0
```

$$
\delta_i = V_i - \frac{\ell_i}{\rho_i},\qquad b = \begin{cases}\max(0, \min_i \delta_i) & |\{i\}| \ge 2\\ 0 & \text{otherwise}\end{cases}
$$

**Stage 2 — per item** (:93-152). No LLM → `V·ρ` exactly, flagged only if unmeasured. Unmeasured with an LLM → the LLM grams, flagged. Otherwise:

```
V' = max(V - bias, 0.2 V) ;  g = V' * rho ;  r = g / llm ;  gate = 0.6 <= r <= 1.6
implausible = (llm / V') > rho_max              (only when rho_max given)
sigma_geom = 0.60 if (!gate || implausible) else 0.10
m = exp( (wG ln g + wL ln llm) / (wG + wL) ) ,  wG = 1/sigma_geom^2 , wL = 1/0.33^2 = 9.1827
```

$$
\begin{aligned}
V' &= \max(V - b,\ 0.2\,V), \quad g = V'\rho, \quad r = g/\ell,\quad \text{gate} \iff 0.6 \le r \le 1.6\\
\sigma_g &= \begin{cases}0.60 & \neg\text{gate} \vee \ell/V' > \rho_{\max}\\ 0.10 & \text{otherwise}\end{cases},\qquad
m = \exp\!\left(\frac{\sigma_g^{-2}\ln g + \sigma_\ell^{-2}\ln \ell}{\sigma_g^{-2} + \sigma_\ell^{-2}}\right)
\end{aligned}
$$

`lowConfidence` is true whenever geometry was distrusted; the debug suffix (`· llm 30g bias 5cm³ r 1.99 LOW → 35g`) is appended to `volumeDebug`.

**Worked plate, before frame, OLD** (ρ = 0.82 / 0.90 / 0.45):

| Item | δ = V − llm/ρ | V' | g = V'ρ | r | gate | σ_geom | m (g) | flags |
|---|---|---|---|---|---|---|---|---|
| Apple | 206.1 − 182.93 = 23.17 | 201.1 | 164.90 | 1.099 | pass | 0.10 | exp((100·5.10535 + 9.1827·5.01064)/109.1827) = **163.59** | — |
| Oreo | 45.0 − 40.00 = **5.00** (the minimum → bias 5.0) | 40.0 | 36.00 | 1.000 | pass | 0.10 | **36.00** | — |
| Granola | 138.0 − 66.67 = 71.33 | 133.0 | 59.85 | 1.995 | **fail** | 0.60 | exp((2.7778·4.09184 + 9.1827·3.40120)/11.9605) = **35.22** | LOW |

Plausibility never fires: llm/V' is 0.746, 0.900 and 0.226 against ρ_max 0.92, 1.20 and 0.60.

**NEW — the isolation rule.** Fusion is not per item: the bias is the plate-wide minimum δ, so swapping one item's ρ can move every other item's fused mass (a "1 cup (30g)" swap in the unit test lifts two untouched neighbours from 80 → 89.1 g and 124.6 → 133.7 g). To keep the mixed-plate rule — *unanchored items are byte-identical to the unanchored plate* — the frame is fused **twice** (`fuseIsolatingDensitySwaps`, ViewModels/ConsumedViewModel.swift:1564-1576): once with the swapped priors, once with the chain's originals; a swapped item takes its value from the swapped plate and every other item from the untouched one. An unanchored plate passes `legacyItems == nil` and makes exactly one `fuse` call — the pre-anchor path.

**Worked plate, before frame, NEW** (granola ρ 0.46494): δ_granola = 138.0 − 64.52 = 73.48, so the Oreo still pins the bias at 5.0; g = 133.0 × 0.46494 = 61.84, r = 2.061 (still LOW), m = exp((2.7778·4.12450 + 9.1827·3.40120)/11.9605) = **35.49**. Apple and Oreo are taken from the untouched plate: **163.59** and **36.00** — in this example the swapped plate happens to give the same values because the Oreo pins the bias either way; the rule guarantees it in general.

**After frame** (apple 98 cm³ / 80 g; granola 40 cm³ / 12 g): δ = 0.439 and 13.33 (OLD) → bias 0.439. Apple: V' = 97.561, g = 80.00, r = 1.000 → **80.00**. Granola OLD: V' = 39.561, g = 17.80, r = 1.484 (in gate), m = exp((100·2.87932 + 9.1827·2.48491)/109.1827) = **17.22**. Granola NEW: g = 39.561 × 0.46494 = 18.39, r = 1.533, m = **17.74** (17.7446 exactly; 17.7466 → 17.75 if ρ is rounded to 0.465 before fusing — a pinning test should feed the exact derived value or allow ±0.01). Likewise the apple pins at **163.59**: the exact fuse output is 163.5936 at bias 5.0, not 163.58. The swap applies to the after frame too, which is why the leftover granola moves.

`photoOnlyFusionState` (no-scale only, set at :1053 from `fusionState(of:)`, :1632-1636): any item used the LLM → `.fused`, and `.fusedLowConfidence` if any of those was flagged (here: yes, the granola) → the results caption reads "low confidence, scan and AI portion estimates disagree".

#### Step 8 — Mass per food (`ConsumedViewModel.compute`, `weightedSplit`, `attribute`, `fusedConsumedMasses`, `anchoredConsumedMasses`)

**NEW — the anchor vectors** (ViewModels/ConsumedViewModel.swift:790-794, :883-904). One slot per before-item, nil = not anchored. For an item whose winner's serving is countable and whose before count is > 0 (`pieceAnchor`, Models/ServingSize.swift:368-374):

```
perPiece = grams / count ;  anchoredServed = n_before * perPiece
piecesEaten = n_before                if the key is absent from the after scan
            = max(0, n_before - n_after) if present and counted
            = nil                     if present but uncounted   → no scale: served × the fused eaten fraction (8a)
anchoredEaten = piecesEaten * perPiece
```

$$
p = \frac{g_{\text{serving}}}{n_{\text{serving}}},\quad s = n_{\text{before}}\,p,\quad
e = \begin{cases} n_{\text{before}}\,p & \neg\text{presentAfter}\\ \max(0, n_{\text{before}} - n_{\text{after}})\,p & \text{counted}\\ \text{nil} & \text{uncounted}\end{cases}
$$

**NEW — pieces eaten on a weighted plate** (`labelPin`, :1281-1308, called per anchored row at :961-967). The weighted split holds a row at F_i = pieces eaten × p, and has to know the pieces in every after-plate state, not only the counted ones:

| After-plate state | Pieces eaten (`PieceSource`) |
|---|---|
| Declared finished ("I ate everything") | n_before (`.declaredFinished`) |
| After scan taken but its volumes could not be computed | **none — the row is not fixed** and shares the remainder like any other food |
| Scanned, key absent | n_before (`.absentAfter`) |
| Scanned, present, every after segment counted | max(0, n_before − n_after) (`.counted`) |
| Scanned, present but uncounted | n_before × clamp((V − V_after)/V, 0, 1) (`.volumeFraction`); V ≤ 0 or a non-finite value → not fixed |

```
pieces = n_before                                  declared finished, or scanned and absent
       = nil                                       after scan failed            (row stays free)
       = max(0, n_before - n_after)                scanned, present, counted
       = n_before * clamp((V - Vafter) / V, 0, 1)  scanned, present, uncounted  (V <= 0 or non-finite → nil)
F_i = pieces * perPiece
```

$$
F_i = p\cdot\begin{cases} n_{\text{before}} & \text{finished or absent}\\ \max(0, n_{\text{before}} - n_{\text{after}}) & \text{counted}\\ n_{\text{before}}\operatorname{clamp}\!\big((V_i - V^{\text{after}}_i)/V_i,\,0,\,1\big) & \text{uncounted}\\ \text{none (free row)} & \text{after scan failed}\end{cases}
$$

A failed after scan is *not* "absent": with no after volumes at all nothing says what was left, so the count holds nothing. The uncounted rule is the no-scale path's eaten fraction (8a) taken in volume space, on the legacy V_raw the weighted path reads.

`presentAfter(key)` is one predicate shared with `itemFinished`: `!((afterVolByKey[key] ?? 0) <= 0)` (`afterScanShows`, :1601-1603). After-plate counts are summed per key like the volumes, but a key is reported **only when every segment of it was counted** (`pieceCountsByKey`, :1585-1593) — a partial sum would under-report leftovers with no warning. **Plausibility is flagged, never rejected** (`anchorPlausible`, ServingSize.swift:393-402): the warning "Piece count looks off — check the pieces stepper" appears only when the anchored grams disagree with **both** the geometry (V·ρ) and the LLM grams by more than 2.5× in either direction; with the portion call failed there is only one reference and it never flags (geometry alone is the signal the anchor exists to overrule).

*Worked Oreo:* perPiece = 34/3 = **11.333 g**; anchoredServed = 3 × 11.333 = **34.0**; absent from the after scan → piecesEaten = 3 → anchoredEaten = **34.0**, and on the weighted plate `labelPin` gives 3 pieces (`.absentAfter`), F = **34.0**. Plausibility: 34.0 vs geometry 45 × 0.90 = 40.5 (ratio 0.84) and LLM 36 (0.94) → plausible, no warning.

##### 8a — No scale (`.photoOnly`, :997-1054)

```
fusedServed_i   = m_before_i
fusedConsumed_i = max(0, m_before_i - sum of m_after over the same canonical key)      (absent key → 0 left)
served_i   = anchoredServed_i ?? fusedServed_i
consumed_i = anchoredEaten_i ?? (anchoredServed_i * clamp(fusedConsumed_i / fusedServed_i, 0, 1)) ?? fusedConsumed_i
total = sum consumed_i  (must be > 0, else "nothing appears to have been eaten")
```

$$
c^{\text{fused}}_i = \max\!\big(0,\ m^{\text{before}}_i - \textstyle\sum_{k(j)=k(i)} m^{\text{after}}_j\big),\qquad
c_i = \begin{cases} e_i & \text{anchored, counted}\\ s_i \cdot \operatorname{clamp}(c^{\text{fused}}_i / m^{\text{before}}_i, 0, 1) & \text{anchored, uncounted}\\ c^{\text{fused}}_i & \text{unanchored}\end{cases}
$$

(`fusedConsumedMasses` :1500-1509, `anchoredConsumedMasses` :1517-1537; the fraction is guarded against a zero or non-finite fused served mass). Mass-space differencing is deliberate: the LLM anchor corrects each frame *before* the subtraction, because base-plane errors do not cancel between two independent captures.

| Item | OLD served | OLD consumed | NEW served | NEW consumed |
|---|---|---|---|---|
| Apple | 163.59 | 163.59 − 80.00 = **83.59** | 163.59 | **83.59** (untouched — no shared total on a no-scale plate) |
| Oreo | 36.00 | 36.00 − 0 = **36.00** | **34.00** (3 × 11.333) | **34.00** (3 pieces eaten) |
| Granola | 35.22 | 35.22 − 17.22 = **18.00** | 35.49 | 35.49 − 17.74 = **17.74** |
| Plate | | **137.59 g** | | **135.34 g** |

Every cell is the rounded display of an exactly computed value — the NEW granola row is 35.4876 − 17.7446 = 17.7430 and the NEW plate is 83.5936 + 34.0 + 17.7430 = 135.337 — so a difference or sum of the rounded cells can miss the printed result by 0.01.

Device log, NEW: `[Anchor] oreo cookies: before 3.0 × 11.33 g cookies, after - → consumed 34.0 g (fused was 36.0 g)`.

##### 8b — With a scale (`.topOblique`, :927-996)

The scale sets the total exactly: C = 660 − 502 = **158 g**. NEW shares it with `weightedSplit` (:1340-1477), a pure function that `compute()` and every results-screen re-split (step 12) call on the same frozen inputs. Each row is one of two kinds:

- a **label row** (set 𝓑): its winning serving is countable, its key is not duplicated on the plate, the before photo was counted and `labelPin` knows the pieces eaten (the table above). It is held at **F_i = pieces eaten × grams per piece**.
- a **free row** (set 𝓝): everything else — generic foods, volume-type servings (they keep step 5's density swap and nothing more), grams-only servings, uncounted items, an item whose after scan failed, a duplicated key.

The free rows go through the **standard split** — the pre-existing arithmetic of `attribute` (:1189-1200, a thin wrapper over `attributeDetailed`, :1208-1260, which also reports the branch that ran), run on the free rows only:

```
C   = W_before − W_after                 scale total (> 0)
F_i = piecesEaten_i × gramsPerPiece_i    countable label serving ("3 cookies (34g)") with a photo/stepper count
B   = rows with F_i ;  N = every other row (generic foods, volume-type or grams-only servings, uncounted, after scan failed, duplicate key) ;  SF = Σ_{i∈B} F_i
standard(S, T): the pre-existing split, run on rows S only
    hybrid = (≥ 50% of S's keys appear in the after scan) and the after scan is non-empty
    w_i = hybrid ? max(0, V_i − min(Vafter_i, 1.2·V_i))·ρ_i   (all zero → proportional)          (legacy V_raw, not pvol)
                 : fused_i (Σ_S fused > 0) else V_i·ρ_i
    c_i = T·w_i / Σ_S w        (Σ_S w = 0 → T/|S| each)
NO BRANDED    B = ∅          : c = standard(all, C)                          byte-identical to the previous build
SOME BRANDED  B ≠ ∅, N ≠ ∅
              SF ≤ C         : c_i = F_i (i∈B) ;  c_N = standard(N, C − SF)
              SF > C         : c_i = C·F_i/SF (i∈B) ; c_i = 0 (i∈N) ; warn → "check the pieces stepper"
ALL BRANDED   N = ∅
              SF > 0         : c_i = C·F_i/SF        (SF = C → F_i exactly ; SF > C → warn)
              SF = 0         : c_i = C·s_i/Σs,  s_i = n_before·gramsPerPiece  (Σs = 0 → C/|B|) ; warn
Results screen: slider grams U are taken off the top — T = C − ΣU replaces C above; U rows never rescale.
served_i = plateFinished ? c_i : (labelServed_i ?? V_i·ρ_i)
```

$$
c_i=\begin{cases}
C\,\dfrac{w_i}{\sum_{j} w_j} & \mathcal B=\varnothing\\[4pt]
F_i & i\in\mathcal B,\ \mathcal N\neq\varnothing,\ \Sigma_F\le C\\[4pt]
(C-\Sigma_F)\,\dfrac{w_i}{\sum_{j\in\mathcal N} w_j} & i\in\mathcal N,\ \Sigma_F\le C\\[4pt]
C\,\dfrac{F_i}{\Sigma_F} & i\in\mathcal B,\ (\mathcal N=\varnothing\ \lor\ \Sigma_F>C),\ \Sigma_F>0\\[4pt]
0 & i\in\mathcal N,\ \Sigma_F>C
\end{cases}\qquad \Sigma_F=\sum_{i\in\mathcal B}F_i,\quad w \text{ from } \mathrm{standard}(\mathcal N)
$$

with T = C − ΣU in place of C once the user has set grams with the slider. The fine print, all in `weightedSplit`:

- **No label row** runs `attributeDetailed` over every row with the whole total and `wantsHybrid` (:1266-1270) over every key — the previous build's call with the previous build's arguments, so the numbers are byte-identical and no extra call is made (pinned by `AnchorGateNeutralityTests`).
- **Some label rows:** the hybrid test counts **only the free rows' keys**, and the fused weights are the whole-plate fusion sliced to the free rows (the fusion still runs on weighted plates, :934-947; only the proportional path reads it). Σ_F = C exactly leaves the free rows 0 g with no warning; a remainder whose free weights are all zero falls back exactly as the standard split does (proportional, then T/|𝓝|).
- **Over the total** (Σ_F > T with free rows present) shrinks the label rows to T in proportion and gives the free rows 0 (`SplitBranch.noRemainder`); every label row warns "Counted pieces add up to X g, more than the Y g the scale leaves for them — check the pieces stepper" (to 0.1 g). There is no tolerance beyond floating-point rounding: 1 g over is over.
- **Every row a label row:** the label grams are scaled to T whichever way (`.labelScaled`; Σ_F = T is reported `.labelFixed`); scaling *up* is the rule, not an error, so only Σ_F > T warns. If the counts say nothing was eaten (Σ_F = 0) the rows share T by their served label grams, with "The piece counts say nothing was eaten, but the scale measured X g — check the pieces stepper". A plate whose only food is a label item therefore takes C, whatever the count.
- **Slider grams** (step 12) come off the top and are never rescaled. The view model's clamp and lock keep ΣU ≤ C and at least one non-slider row; should either fail, the slider rows are scaled to C (with a warning unless they already summed to it) and the others get 0 — so the rows always sum to C (`testWeightedSplitAlwaysHonoursTheScaleTotal`).

**Worked plate.** The Oreo is the one label row (absent from the after scan → 3 pieces eaten); apple and granola are free. Both free keys reappear in the after scan, so the remainder is split by the leftovers hybrid (2 of 2 free keys; OLD's test was 2 of 3 keys):

| Item | OLD weight | OLD consumed | NEW weight | NEW consumed |
|---|---|---|---|---|
| Apple | (206.1 − 98) × 0.82 = 88.642 | 158 × 88.642 / 185.392 = **75.54** | 88.642 (free) | 124 × 88.642 / 146.760 = **74.90** |
| Oreo | (45 − 0) × 0.90 = 40.500 | **34.52** | fixed: 3 × 11.333 = **34.000** (label row) | **34.00** |
| Granola | (165 − 40) × 0.45 = 56.250 | **47.94** | (165 − 40) × 0.46494 = 58.118 (free) | 124 × 58.118 / 146.760 = **49.10** |
| Σ | Σw 185.392 | 158.00 | Σ_F 34.000 · R = 158 − 34 = 124 · Σ_𝓝 w 146.760 | 158.00 |

**The remainder note.** The Oreo keeps exactly its counted 34.00 g, and the scale total is honoured by the free rows alone: they share R = C − Σ_F = 124 g in their own ratio, apple : granola = 88.642 : 58.118, which no count can change. The apple's weight is the OLD one, yet its grams move 75.54 → 74.90 — through the smaller remainder and the granola's swapped density, never through a weight of the Oreo's. Without the density swap the free rows would get 75.86 / 48.14 (Oreo 34.00). The flip side is that a counting error now lands on the free foods gram for gram: a 4-cookie count holds the Oreo at 45.33 g and leaves 112.67 g, giving **68.05 / 45.33 / 44.62**. That is the mixed-plate criterion on a weighted plate: *free rows keep their mutual ratios and share C − ΣU − Σ_F*; on a no-scale plate they do not move at all. For comparison, the previous build (`604ac1d`'s weight overlay) fed the 34 g into Σw as a weight and gave 77.48 / 29.72 / 50.80 — the counted Oreo was never held at its count.

Served masses (`weightedSplit`, :1467-1472): when the plate is finished (declared, or the after scan ran and found nothing) served = consumed for every row; otherwise `labelServed_i ?? V_i × ρ_i` with the legacy volume, where labelServed = n_before × p for any row with a counted label serving (held or not):

| Item | OLD served | NEW served |
|---|---|---|
| Apple | 206.1 × 0.82 = 169.00 | 169.00 |
| Oreo | 45 × 0.90 = 40.50 | 34.00 |
| Granola | 165 × 0.45 = 74.25 | 165 × 0.46494 = 76.72 |

Had the after scan matched nothing (say the leftovers were re-identified under different names), the split would have been proportional by the fused masses: 158 × [163.59, 36.00, 35.22]/234.81 = 110.08 / 24.22 / 23.70 under OLD. Under NEW the Oreo is still held (it is absent either way) and only the free rows go proportional, by their slice of the fused masses: 124 × [163.59, 35.49] / 199.08 = **101.90 / 34.00 / 22.10**.

Two hypothetical variations of the same plate show the other branches:

- **Over the total.** Weighed 660 → 630 g (C = 30) with the same count: Σ_F = 34 > 30, so the Oreo is scaled to 30 × 34/34 = **30.00 g** (`labelScaled`), apple and granola get **0** (`noRemainder`), and the Oreo row warns "Counted pieces add up to 34 g, more than the 30 g the scale leaves for them — check the pieces stepper".
- **Every food a label item.** Oreos (34 g counted) and chips (28 g counted) alone at C = 100: 𝓝 = ∅, so both scale to the total, 100 × 34/62 = **54.84** and 100 × 28/62 = **45.16**, with no warning. At C = 62 they keep 34 / 28 exactly; below 62 they shrink and warn.

Device log, NEW: `[Anchor] oreo cookies: before 3.0 × 11.33 g cookies, after - → consumed 34.0 g (split was 34.2 g)` — on a weighted plate the comparison is the standard split with no label row, 158 × 40.5 / 187.260 on the swapped granola (`anchorLogLine`, :1542-1552) — then `[Split] C 158.0 · user 0.0 ×0 · label 34.0 ×1 · remainder 124.0 over 2 · hybrid Y · split leftoversHybrid` (`MassLog.splitLine`, :329-342; printed when the plate has an anchor, and again on every results-screen re-split except a slider move).

#### Step 9 — Nutrition per 100 g (`NutritionService.fetchNutrition`, overrides)

Per item (`ConsumedViewModel.nutrition(for:)`, ViewModels/ConsumedViewModel.swift:1748-1757): a `FoodResolution.override` (brand row, tapped suggestion or scan) is used as-is with the food name rewritten; otherwise `NutritionService.fetchNutrition(for:hint:)` (Services/NutritionService.swift:201-) runs two FDC searches in parallel — the generic tiers and Branded — and decides whether Branded rows may lead (`brandSignal`, :364-: an explicit hint, or a query word that appears in the Branded results' brand names and in no generic description). The deterministic generic pick is the minimum of the rank tuple (`selectBestFood`, :565-600):

```
rank = ( headPenalty + min(noise, 1),  prepMismatch,  -specificity,  dataTypePriority,  usdaIndex )   lowest wins
headPenalty: 0 primary head noun in description, 1 secondary, 2 neither (2 → no pick)
dataTypePriority: Foundation 0, SR Legacy 1, Survey (FNDDS) 2, Branded 3, else 99
```

$$
\text{rank}(d) = \big(h(d) + \min(\nu(d), 1),\ \pi(d),\ -\sigma(d),\ \tau(d),\ i\big),\quad \text{pick} = \arg\min_d \text{rank}(d)\ \text{with}\ h < 2
$$

A Gemini adjudication then re-decides over the same merged list and may veto everything; a veto, no head-noun match, or two empty searches falls to a Google-grounded web search (accepted only if Atwater-plausible, `WebNutritionSearchService.swift:72`), then bundled CoFID (`lookupCoFID`, :112-148: `score = 10·overlap − 15·prepMismatch − 5·weighedWith`), then the resolver's own terminal estimate, `NutritionService.fallbackNutrition` (:699-730, reached from `webSearchOrLocalFallback` :336-341): keyword profiles, each flagged `isEstimate` — chicken/turkey 165 kcal, salmon/fish 208, beef/steak 250, rice 130, pasta/noodle 158, salad/lettuce/green 20, potato 93, bread 265, egg 155 — and only then the generic 150 kcal / 8 P / 18 C / 5 F / 2 fiber default. A parsed row at 0 kcal takes the same `fallbackNutrition` (:324-329) unless it is a Branded product that genuinely reports zero energy. That chain never throws. The separate 150/8/18/5/2 estimate in `ConsumedViewModel.nutrition(for:)` (ViewModels/ConsumedViewModel.swift:1756) is a guard, not a tier: it fires only when `fetchNutrition` itself throws (network or decoding failure), and is flagged `isEstimate` too. The cache key folds in the brand hint (:187-189).

*Worked plate:* apple → generic leg → 171688 (SR Legacy, data-type priority 1, head noun "apple" in the description); Oreo and granola → their Branded rows' profiles (`source == .brandDB`), never the resolver.

#### Step 10 — Refuse (`RefuseAdjustment.edibleFraction(for:name:)`)

```
edible = 1.0                          if profile.source is brandDB or nutritionLabel        (product as sold)
       = 1.0                          if matchedDescription contains "weighed with"        (CoFID whole-object rows)
       = 1 - srRefuse[fdcId]          if the row has an SR-28 refuse entry (1,943 foods)
       = 1 - refuseTable[first keyword row whose keywords all appear in the name]
       = 1.0                          otherwise
```

$$
\eta = \begin{cases}1 & \text{edible-basis profile or "weighed with"}\\ 1 - r_{\text{SR-28}}(\text{fdcId}) & \text{tier 1}\\ 1 - r_{\text{keyword}} & \text{tier 2}\\ 1 & \text{no row}\end{cases}
$$

(Algorithms/RefuseAdjustment.swift:152-157 and :123-144; table order is load-bearing, :60-94). Whether the discount hits the *consumed* grams depends on `itemFinished` (ViewModels/ConsumedViewModel.swift:1082-1083): declared finished, or the after scan ran and this key is absent. A finished item carried its refuse off the plate, so consumed is discounted; an unfinished item's before − after is already flesh-only and is not. Served is always discounted.

*Worked plate:* apple `srRefuse[171688] = 0.10` → η = 0.90; present after → not finished → consumed macros on 100% of the grams, served macros on 90%. Oreo and granola: Brand Database → η = 1.0; the Oreo is finished (absent), the granola is not — both irrelevant at η = 1.

#### Step 11 — Macros (`ConsumedComponent.macros`, `MealMacros`)

```
consumed macros = per100 * (consumed * (finished ? edible : 1)) / 100
served macros   = per100 * (served * edible) / 100
every value rounded to 0.1 at construction and after every sum; leftover = max(served - consumed, 0) per macro
```

$$
M^{c} = \frac{c_i\,(\text{finished}?\,\eta:1)}{100}\,\mathbf{n}_i,\qquad M^{s} = \frac{s_i\,\eta}{100}\,\mathbf{n}_i,\qquad
\text{round}_{0.1}(\cdot)\ \text{after each op},\qquad M^{\ell} = \max(M^{s} - M^{c}, 0)
$$

(`ConsumedComponent.macros`, ViewModels/ConsumedViewModel.swift:439-444, Models/NutritionData.swift:99-108, :144-163, :168; totals `recomputeTotals` :2091-2107).

Per-item consumed kcal and the plate totals for all four runs:

| Run | Apple | Oreo | Granola | **Consumed total** (kcal / P / C / F / fiber) | Served total | Leftover |
|---|---|---|---|---|---|---|
| No scale, OLD | 83.59 g → 43.5 | 36.00 g → 169.4 | 18.00 g → 78.5 | **291.4 / 2.9 / 51.1 / 10.1 / 4.4** | 399.7 / 4.7 / 72.4 / 12.8 / 7.2 | 108.3 / 1.8 / 21.3 / 2.7 / 2.8 |
| No scale, NEW | 83.59 g → 43.5 | 34.00 g → 160.0 | 17.74 g → 77.4 | **280.9 / 2.8 / 49.4 / 9.7 / 4.3** | 391.5 / 4.6 / 71.1 / 12.5 / 7.1 | 110.6 / 1.8 / 21.7 / 2.8 / 2.8 |
| Scale, OLD | 75.54 g → 39.3 | 34.52 g → 162.4 | 47.94 g → 209.2 | **410.9 / 5.6 / 70.7 / 14.2 / 6.3** | 593.7 / 8.3 / 104.8 / 19.4 / 10.3 | 182.8 / 2.7 / 34.1 / 5.2 / 4.0 |
| Scale, NEW | 74.90 g → 38.9 | 34.00 g → 160.0 | 49.10 g → 214.3 | **413.2 / 5.7 / 71.0 / 14.2 / 6.4** | 573.9 / 8.4 / 101.8 / 18.5 / 10.3 | 160.7 / 2.7 / 30.8 / 4.3 / 3.9 |

(Apple served kcal: 169.00 × 0.90 × 0.52 = 79.1 on the scale runs; 163.59 × 0.90 × 0.52 = 76.6 no-scale. Scale, OLD served protein is 0.4 + 1.2 + 6.7 = 8.3 g and its leftover protein 8.3 − 5.6 = 2.7 g; earlier revisions of this table printed 8.4 and 2.8. Scale, NEW served is unchanged from the previous build — only the consumed split moved.)

#### Step 12 — Slider, servings, the NEW pieces stepper and the NEW weighted re-split

**Slider** (`PortionSlider`, Views/Consumed/PortionSliderView.swift). The 1× stop is the pipeline's consumed estimate (`base`, 50 g when the estimate is 0, :72-74); stops are multipliers `[0, ¼, ½, ¾, 1, 1¼, 1½, 1¾, 2, 3, 4, 5, 6, 8, 10]` (`PortionScale.stops`, :8), default window 0–2× (:12), never narrower than 1¼× (:14). A move writes `grams = base × stop` (exactly the estimate at 1×, :159-166) into `ConsumedViewModel.setConsumedMass` (:2055-2086):

- **No scale:** that row's macros are recomputed on the same profile and edible fraction, and the headline grams become the sum of the rows. Served never moves; leftover clamps at zero.
- **NEW — weighted:** the value **pins** the row's grams (`UserPin.grams`), clamped to [0, C − the grams the other held rows (label or slider) already take], and the plate is re-split on the frozen inputs (`resplitWeightedPlate`, :1849-1873) with T = C − ΣU: label rows keep their pieces, the other free rows absorb the change in their own ratio, and the headline stays C. A value within 0.5 g of the row's estimate (*Reset*, or the 1× stop) releases the pin — checked on both the asked-for and the clamped value, so a clamp can never leave a pin sitting invisibly on the estimate. A row the user has not set is **locked** when no other free row could absorb a change — a single-food plate ("Set by the scale total"), or the last free food beside label or slider rows ("Set by the scale total — change another food or the pieces stepper") — with every control disabled (`portionLockReason`; `PortionSlider.lockedReason`); a row the user did set, with the slider or the stepper, stays movable so it can always be reset. Every re-split rebuilds the rows under their ids (`ConsumedComponent.resplit`) and sets each row's 1× estimate to what the split gives it **without the user's own pin** — its consumed grams when unpinned, and for a pinned row the share it would get if released under every other row's current pins — so the "App estimate" caption, the 1× stop and *Reset* always name the grams a release produces, and only rows the user set read as *Portion adjusted*. Comparisons against the total tolerate floating-point rounding (1e-9 × C), so a slider clamped to exactly what the label rows leave never reads as over the total. Served follows the split's own rule (consumed on a finished plate, else labelServed ?? V × ρ); leftover clamps at zero.

**Serving text** (`ServingSize`, Models/ServingSize.swift:30-63, :200-220): `servings = grams / serving_g`; pieces round to the nearest half ("2½ cookies", "<½"), measures snap to ¼/⅓/½/⅔/¾ within 0.04 else one decimal. The slider reads the *permissive* `resolution.serving`, so even a losing scan's serving line is shown.

**NEW — pieces stepper** (`ConsumedFoodRow.piecesStepper`, Views/Consumed/ConsumedResultsView.swift:390-424), shown whenever the row's `servingAnchor` is `.pieces` — on a weighted row also for a countable serving the photo count missed, which `compute()` offers as a post-compute anchor (ViewModels/ConsumedViewModel.swift:1099-1103):

```
current = round((g / perPiece) * 2) / 2      g = the row's grams ; on a weighted row the grams of its label pin (its count, even when the split scaled the row)
upper   = ceil_half( max( served * 2,  current + 2,  10 * max(estimate, 50) / perPiece ) )
step ±0.5 piece → setPiecesEaten, n = max(0, round(pieces*2)/2):
    no scale : grams = n * perPiece                     (same write path as the slider)
    weighted : pin the row at n pieces (UserPin.pieces) and re-split ; stepping back to the count the stepper
               showed — the photo count to the half piece, or the split share when the count failed — unpins it
```

$$
n_{\text{cur}} = \tfrac{1}{2}\operatorname{round}(2g/p),\qquad
n_{\max} = \left\lceil 2\max\!\big(2 n_{\text{served}},\ n_{\text{cur}} + 2,\ \tfrac{10\max(\hat g, 50)}{p}\big)\right\rceil / 2,\qquad
g' = \tfrac{1}{2}\operatorname{round}(2n)\,p
$$

(`snappedPieces` :447-450, `stepperUpperBound` :456-461, `setPiecesEaten` ViewModels/ConsumedViewModel.swift:1998-2026). The no-scale caption says what the photo counted: "Counted 3 cookies on the plate from the photo, none left" / "2 left" / "leftovers not counted" (`piecesCaption`, :466-484). A weighted row's caption (`weightedPiecesCaption`, :488-508) is that photo-count line — or "…; leftovers estimated from the scan volume" for a volume-fraction count — or "Counting pieces in your photos…" beside a spinner while a results-screen count runs, "Pieces set by you — the other foods share the rest of the scale total", "Grams set by you — the other foods share the rest of the scale total" after a slider move ("Pieces set by you — scaled to match the scale total" when the split had to scale it), "Counted 3 cookies on the plate from the photo; what was left couldn't be measured — set how many you ate" for a counted row whose pieces eaten are unknown, or "Pieces not counted — set how many you ate"; any other `labelScaled` row appends " — scaled to match the scale total".

Badges (`anchorBadge`, :535-543, over `servingAnchorBadge`, :555-573): `.pieces` applied → green "Grams from the label serving: 3 cookies = 34 g" — on a weighted row "applied" means the split held it at exactly its pieces (`labelFixed`), re-evaluated after every re-split (`applyingWeightedSplit`, ViewModels/ConsumedViewModel.swift:1878-1895); `.density` applied → "Density 0.46 g/cm³ from the label serving (½ cup = 55 g)"; `.density` *not* applied → amber "Label serving implies 0.46 g/cm³ — rescan the plate to apply". NEW, shown in their place on a weighted row (`weightedBadgeText`, :521-530): a label row the split rescaled → amber "Label count scaled to the scale total: 3 cookies = 34 g → 30.0 g"; a free row the label rows left with nothing → "The counted label foods used the whole scale total". The count's "Piece count looks off — check the pieces stepper" flag and the split's over-total or nothing-eaten warning ride on the weighted row (`weightedWarnings`, :513-516); the first is dropped once the user sets the row.

**NEW — a scan after compute** (`applyNutritionOverride`, ViewModels/ConsumedViewModel.swift:1764-1818).

*No scale* (`anchorAfterRescan`, :1966-1974): the masses never change here, so an anchor `compute()` applied survives a grams-only rescan (nothing anchorable) and a rescan that restates the same serving (`describesSameServing`, ServingSize.swift:419-428); a genuinely different serving installs a **non-applied** anchor (`postComputeAnchor`, :1980-1990) that only shows the stepper or the "rescan to apply" badge — `appliedAtCompute == false`, masses unchanged, and the persisted row records no anchor (step 13).

*Weighted* (`weightedRescan`, :1835-1843): the scale total is known, so a label *can* set the grams.

| The scan on a weighted row | Effect |
|---|---|
| The row has a count — holding it, or kept under a slider value — and the scan restates its serving or has nothing anchorable (a grams-only panel) | keep the count and the grams; no new count; only the macros change |
| A new countable serving, key not duplicated on the plate | the old count goes first (`dropLabelPin`, :1822-1827, and the stored counts — a count of cookies is never multiplied by slice grams); the row is free while Gemini counts that food's pieces on the stored before/after photos (`launchLabelCount`, :1900-1923), and **Save is disabled** meanwhile. When the count lands (`finishLabelCount`, :1930-1956) the row gets the pin `compute()` would have given the same count — same `labelPin`, served grams and plausibility flag — and the plate re-splits. A count superseded by a newer scan or a stepper move is ignored by token; a failed count leaves the row free with its stepper |
| Anything else — a volume-type serving, or a duplicated key | the row joins (or stays in) the free pool, showing the scan's anchor (on an unheld row, `anchorAfterRescan`'s). A volume-type serving does not re-weight: ρ was frozen at compute, so its amber "rescan the plate to apply" badge stays |

A slider value survives any rescan — it is grams, not pieces. **Parity:** the confirm-card path and the results-screen scan call `weightedSplit` on the same frozen `WeightedPlateContext` (:517-526; stored at the end of a weighted `compute()`, :1168-1172, cleared by a new compute and by `reset()`), so the same count gives bit-identical grams (`testResplitParityAndMismatch`, `testResultsScanOfACountableServingCountsThenResplits`).

*Worked plate, NEW no-scale Oreo:* current = 34.0/11.333 = 3.0 pieces; upper = max(6, 5, 10 × max(34, 50)/11.333 = 44.12) → 44.5; each tap moves the grams by 5.67. Slider text "≈ 1.0 serving · 3 cookies (34 g)" over "1 serving = 3 cookies (34 g)". Granola: "≈ 0.3 servings · 0.2 cup (18 g)" (0.161 cup is not within 0.04 of a glyph fraction) and the density badge.

*Worked plate, NEW weighted:* the Oreo row's stepper reads 3, its pin. One tap up holds it at 4 × 11.333 = 45.33 g and re-splits apple and granola to **68.05 / 44.62** — the headline stays 158 g; stepping back to 3 restores 74.90 / 34.00 / 49.10 bit for bit. The apple's slider moves freely (the granola absorbs the change); on a plate of the Oreo and the apple alone the apple's slider would be locked.

#### Step 13 — What is saved, the diagnostics, and the audit

**Persisted rows** (`ConsumedResultsView.makeFoodComponent`, Views/Consumed/ConsumedResultsView.swift:247-286 → `FoodComponent`, Models/FoodComponent.swift). Per food: name, `resolvedMassGrams` = consumed, `volumeCM3` = the before volume the branch read (pvol on no-scale, V_raw on weighted), the consumed macros, `nutritionSource` / `matchedDescription` / `sourceDetail` for the Source caption, `portionAdjusted`, and NEW `servingAnchor` ("pieces" / "density" / "") with `pieceUnit`, `perPieceGrams` and `piecesEaten = consumed ÷ perPiece` — recorded **only for an applied anchor**: on a no-scale plate one `compute()` used; on a weighted plate a `.pieces` anchor only when the row's grams ARE its pieces × grams per piece (`labelFixed`, from the photo count, a results-screen count or the stepper). A label row the split rescaled to the scale total, or a row the slider set, stores "" and makes no pieces claim. Save waits while a results-screen piece count is running (ConsumedResultsView.swift:198-199). The density column:

```
densityGPerCM3 = diagnostics.densityPrior             if servingAnchor == "pieces"   (served ÷ volume is not a density there)
               = served / volumeBefore                otherwise (1.0 when the volume is 0)
```

$$
\rho_{\text{saved}} = \begin{cases}\rho_{\text{prior}} & \text{pieces anchor}\\ s_i / V_i & \text{otherwise}\end{cases}
$$

`MealEntry` (Models/MealEntry.swift) stores the totals, the two photos, both gross weights and the consumed grams. History (`MealDetailView.massLine`, Views/History/MealDetailView.swift:256-269, inside `DetailIngredientRow` :198) prints "34g · 3 cookies eaten · 11.3 g each (label serving)" for a pieces anchor; every other row is "<consumed>g · <V> cm³ · <density | ratio> <served ÷ V> g/cm³", and the word switches on `servedFromVolume` (:267 — see the D2 bullet below): "density" only when served was volume × prior bit for bit, "ratio" when the scale, the fusion or a serving produced served. The worked apple is therefore "84g · 206 cm³ · **ratio** 0.79 g/cm³" on the no-scale plate (served 163.59 came from the fusion) and "75g · 206 cm³ · **density** 0.82 g/cm³" on the weighted plate (consumed 74.90; served 169.00 = 206.1 × 0.82; OLD's 75.54 printed "76g"). The weighted NEW Oreo is held at exactly its count, so it prints "34g · 3 cookies eaten · 11.3 g each (label serving)" on both plates. OLD printed "density" unconditionally (git `38294d3`, MealDetailView.swift:196).

*Worked plate, saved density column:* no-scale OLD apple 163.59/206.1 = 0.794, Oreo 36/45 = 0.800, granola 35.22/138 = 0.255; weighted OLD 0.820 / 0.900 / 0.450; NEW Oreo = prior 0.900 (pieces), granola 0.257 (no-scale) or 0.465 (weighted).

**`MassDiagnostics`** (ViewModels/ConsumedViewModel.swift:9-45), assembled per row by `massDiagnostics` (:1649-1684, called from the per-item loop at :1110-1115): `volumeDebug` (the estimator's line, with the `pbase/slab/pvol`, `ρ (serving)` and fusion suffixes), `volumeCM3PhotoOnly`, `volumeMeasured`, `densityPrior` (after any swap), `servingSource` ("brandRow: 3 COOKIES (34g)"), `llmGrams`, `lowConfidence` (the count's plausibility warning or, on a weighted row, the split's over-total / nothing-eaten warning), `anchor` ("serving" for an applied pieces anchor — on a weighted plate a `labelFixed` row only — else "scale" / "llm" / "none"), `anchored`, and on a weighted plate the row's own `splitBranch`. Device logs on anchored plates only: `[Anchor] <name>: ρ … replaces …`, `[Anchor] <name>: before n × p g <unit>, after m → consumed g (fused was g)` — `(split was g)` on a weighted plate, against the standard split with no label row — and the weighted `[Split]` line (8b); `[PieceCount]` failures inside the service. A results-screen re-split prints a fresh `[Split]` line (not for a slider move) and refreshes each row's `splitBranch`, but reprints no `[Mass]` / `[Plate]` line.

**Instrumentation (Track D2, landed in this tree).** The instrumentation pass adds, without touching any number:

- `FoodComponentResult.volumeMethod` / `.densitySource` (ViewModels/ResultsViewModel.swift:385, :389, right after `volumeCM3PhotoOnly`), filled by `MealAnalyzer.computeVolumes` from the estimator that ran ("topside", "mesh", "hull", "heightmap") and the density-chain branch that answered ("curated:<name>", "fao:<name>", "aquacalc", "usda", "fallback"). The serving swap leaves the frame's tag alone; it is `massDiagnostics` (ViewModels/ConsumedViewModel.swift:1666-1670) that reports `densitySource = "serving"`, and only when a `.density` anchor was applied at compute — otherwise the chain's tag is carried as recorded.
- `MassDiagnostics` (:9-45) gains `method`, `densitySource`, `fusedGrams`, `usedLLM` and `splitBranch: SplitBranch?` — typed, not a string, so `MassLog.impliedText` switches over it exhaustively; nil on a no-scale plate, where no split ran — all filled by `massDiagnostics` (:1649-1684, called from the per-item loop at :1110-1115). `enum SplitBranch: String` (:52-72) has eight cases: the standard split's `fusedProportional`, `volumeProportional`, `leftoversHybrid`, `equalSplit` (now "the total being split divided evenly" — on a plate with label rows, the remainder), and NEW `labelFixed` (a label row held at exactly its pieces), `labelScaled` (a label row rescaled to the total: every row a label row, or the label grams over the total), `noRemainder` (a free row the label rows left with nothing) and `userSet` (slider grams, never rescaled). On a weighted plate the branch is **per row** (`WeightedSplitResult.rowBranch`); the `[Plate]` line carries `plateBranch`, the free rows' arm, or the label arm when no free row got any of the total. `ConsumedViewModel.attributeDetailed` (:1208-1260) returns the branch that *actually* ran — a leftovers request whose weights all came out zero reports the proportional branch it fell back to, and a zero-sum weight vector reports `equalSplit` — with `attribute` (:1189-1200) kept as a thin wrapper returning the two-field tuple the older callers and tests read.
- `enum MassLog` (:215-357): one `[Mass]` line per component (`massLine`, :220-252, printed at :1116-1119) and one `[Plate]` line per plate (`plateLine`, :292-324, printed at :1144-1164), on **every** plate; NEW, one `[Split]` line per weighted plate with an anchor and per results-screen re-split (`splitLine`, :329-342: `[Split] C <g> · user <g> ×<n> · label <g> ×<n> · remainder <g> over <n> · hybrid Y|N · split <plateBranch>`, a negative remainder being an over-total plate). Field order, with missing values as `-`:
  `[Mass] <name> · <method|-> · V <cm³> · pvol <cm³|-> · Vafter <cm³> · ρ <prior> <source|-> · llm <g|-> · fused <g|-> · served <g> · final <g> · flags <LLM,LOW,NOVOL,FIN,ANCH|-> · anchor <scale|llm|none|serving> · split <branch|-> · implied <…>` and
  `[Plate] mode <name> · scale <b>→<a> g | scale - · ate <g> · items <n> · ΣV · Σpvol · ΣΔV · Σserved · hybrid Y|N · split <branch|-> · fusion <state> · implied <ate/ΣΔV | - (ΣΔV 0)>`.
  The implied-density rule (`MassLog.impliedText`, :271-288; F49) states its denominator: an anchored item, an `llm`/`serving` anchor, or a `fusedProportional` / `equalSplit` / `labelFixed` / `labelScaled` / `noRemainder` / `userSet` split → `final/V` is a real ratio (`- (V 0)` without a volume); `volumeProportional` → `=prior×k (over V)`; `leftoversHybrid` → `=prior×k (over ΔV)` (mass_i/ΔV_i = ρ_i·k, **k = R/Σ_𝓝 w** — one k shared by the free rows, where R is what the label and slider rows left of the scale total, so k = C/Σw on a plate without them; the worked apple's k is 124/146.760 = 0.845, implied 0.82 × 0.845 = 0.693 over ΔV); **split nil** (a no-scale item the LLM never touched — no split ran at all) → `=prior×(1−Vafter/V)`, because its grams are V × prior minus the after frame's V × prior, so final ÷ V is prior × (1 − V_after/V): a factor that differs per item and must not be read as the plate-wide k. The `[Plate]` `fusion` field is `MassLog.fusionName` (:346-353, a switch — `PhotoOnlyFusionState` has no raw value): a no-scale plate passes `photoOnlyFusionState`; a weighted plate, where that property stays `.none`, derives it from the before-frame fusion outputs through `ConsumedViewModel.fusionState(of:)` (:1632-1636), or `.geometryOnly` when the portion call failed and no fusion ran (:1162-1164).
- Persisted: `FoodComponent.volumeMethod`, `.volumeCM3PhotoOnly`, `.densityPriorGPerCM3`, `.densitySource`, `.servedFromVolume` (Models/FoodComponent.swift:60-64; `servedFromVolume` is false when served came from the scale, the fusion or a counted serving — then `densityGPerCM3` is a ratio, not a density; `ConsumedResultsView.servedFromVolume`, :296-298, compares served with V × prior exactly); `MealEntry.volumeEatenCM3` (Models/MealEntry.swift:30) = Σ over canonical keys of max(0, ΣV_before − V_after), netted **once per key** (`ConsumedViewModel.volumeEatenCM3(of:)`, :1615-1625: before volumes are summed per key, the after volume — equal across a key by construction — is taken once, so a duplicated key is never subtracted twice, and a key that grew between scans contributes 0); `makeFoodComponent` (Views/Consumed/ConsumedResultsView.swift:247-286) also stores `volumeDebug`, and `save()` passes `volumeEatenCM3` into `MealEntry` (:223). `MealDetailView` prints `priorLine` (Views/History/MealDetailView.swift:274-278) — "prior 0.45 g/cm³ · curated:granola · photo-vol 138 cm³ · topside" — under every row whose `densityPriorGPerCM3 > 0` (:212-216), and the header row "Implied ρ (eaten ÷ ΔV)" = consumed ÷ `volumeEatenCM3` **only when `grossWeightBefore > 0` and `volumeEatenCM3 > 0`** (:91-95): on a no-scale meal the grams came from these same volumes × the priors, so the ratio would be the prior echoed back and read as a measurement.
  *Worked weighted plate:* ΣΔV = 108.1 + 45 + 125 = 278.1 cm³ → implied 158/278.1 = **0.568 g/cm³**, against priors of 0.82/0.90/0.45 — the kind of number the audit below is about. The no-scale run stores its own ΣΔV (pvol-based: 108.1 + 45 + 98 = 251.1 cm³), but History hides the header row for it.

**The volume-bias audit, as measured** (`scripts/audit_volume_bias.py` is tracked; its workbook inputs and the three archives under `validation_data/` stay untracked, like every other workbook). The script replays the app's density matcher over the validation workbooks, computes `ratio = Actual ÷ (V × ρ_prior)` per row, and scores it. Its pass rule (docstring :126-138) is scored on the **per-row** geometric mean; the per-item value (each item's log-ratios averaged first, so one much-photographed food cannot drive the headline) is printed beside every scored number only as a companion, and the report says when the two would call differently. *Fine* only if the per-row geometric-mean ratio is within [0.85, 1.15] overall **and** for every date × arm, median |ratio − 1| < 25%, physically impossible implied densities (> 1.4 or < 0.1 g/cm³) < 5%, and every size bucket with n ≥ 3 also within the band; *biased* otherwise. Only rows whose prior is credible (a head-noun-hit curated/FAO match naming the same food, literature, or a same-date app-implied value) enter the verdict table.

| Archive | Rows scored | Table 2 verdict | Direction | Size buckets (geo-mean, n) |
|---|---|---|---|---|
| `audit_volume_bias_091826.md` (default: `082126_newest_build…`, 80 usable rows, 52 distinct after de-duplication) | **20 of 52 distinct rows, 13 items** | **BIASED** — geo-mean **0.707** (per-item 0.776), median \|ratio−1\| 0.460, impossible 3/20 (15%) | V × ρ **over-estimates mass by 41%** | small < 50 cm³: **1.557** (n=3, 2 of 3 impossible); medium 50–200: **0.596** (n=7); large ≥ 200: **0.629** (n=10) |
| `…_all_sessions.md` (`081426_combined…`, 152 rows, 5 sessions) | 55 of 152, 27 items | **BIASED** — geo-mean **0.544** (per-item 0.562), impossible 7/55 (13%) | over-estimates by 84%; the 07/17 top + side kind is far worse (0.324, n=11) than the top + 45° kinds (0.558–0.730) | small 1.058 (n=7, passes); medium 0.607 (n=25); large 0.395 (n=23) |
| `…_head_noun_gate.md` (default workbook with a head-noun gate on the curated tier) | 21 of 52, 14 items | **BIASED** — geo-mean **0.746** (per-item 0.835) | over-estimates by 34% | small 1.557 (n=3); medium 0.700 (n=8); large 0.629 (n=10) |

Table 1 of the default archive is a different finding: **27 of the 52 distinct rows got their prior from a modifier-only curated match, 21 of them `raw kiwi fruit` (0.97) through the bare token "raw"** ("Raw Peach", "Raw Egg In Shell", "Raw Cherries", …); 5 more fell to the 0.90 fallback. Those rows are excluded from the verdict because their prior is not a credible density for the food — but on the device they *were* multiplied by that prior. Both findings are carried into §2.6. Nothing in this document pre-commits to a correction factor; the numbers above are what the script printed on 2026-09-18.

### 1.5 New in this version

| Change | Where | Gate | Step | What stays byte-identical |
|---|---|---|---|---|
| Serving-anchored mass (pieces × grams per piece) | `ServingAnchoredMass.pieceAnchor` / `piecesEaten`, `ConsumedViewModel.compute` anchor vectors, `anchoredConsumedMasses` (no scale), `labelPin` (weighted) | winner's `anchorServing` is countable **and** the before count > 0; duplicate keys never anchor | 6, 8 | every plate with no branded/label winner (all-nil vectors assign nothing); on a mixed no-scale plate unanchored items do not move |
| Weighted label split | `ConsumedViewModel.weightedSplit` / `labelPin` / `wantsHybrid`, `WeightedSplitInputs`, `SplitBranch` `.labelFixed` / `.labelScaled` / `.noRemainder` / `.userSet`, `MassLog.splitLine` | a weighted plate with at least one label row (countable serving, counted, pieces eaten known); volume-type and grams-only servings never hold a row | 8b | a weighted plate with no label row: the previous build's `attributeDetailed` call with its arguments, byte-identical, no extra call (`AnchorGateNeutralityTests`); on a mixed plate the free rows keep their mutual ratios and share C − ΣU − Σ_F |
| Results-screen re-split | `WeightedPlateContext`, `resplitWeightedPlate`, `weightedRescan`, `launchLabelCount` / `finishLabelCount`, `setPiecesEaten`, `setConsumedMass`, `portionLockReason`, `ConsumedComponent.resplit`, `PortionSlider.lockedReason` | a weighted plate after `compute()`; a scan of a countable serving, a stepper or a slider move | 12 | no-scale results rows (every hook keeps its old behaviour without a weighted plate); the headline stays C after every event |
| Serving-derived density | `ServingSize.derivedDensity`, `ServingAnchoredMass.applyDensityOverrides` | winner's serving is a volume measure, not ml-declared, 0.1–1.4 | 5, 7 | the density chain's selection in `MealAnalyzer`; every other item's fused mass (`fuseIsolatingDensitySwaps`) |
| Two-fuse isolation | `ConsumedViewModel.fuseIsolatingDensitySwaps` | a swap actually changed a prior; else one `fuse` call | 7 | `PhotoOnlyFusion.swift` itself (golden vectors untouched) |
| Piece count | `PieceCountService`, `ConsumedViewModel.pieceCounts` / `pieceCountsByKey` | anchored plate with a countable winner; NEW, a countable serving scanned on a weighted results row (that food only) | 6, 12 | zero extra network calls on unanchored plates; the portion prompt and identify prompt |
| Plausibility flag | `ServingAnchoredMass.anchorPlausible` | two references present, both > 2.5× off | 8 | grams — it only adds a warning |
| Pieces stepper, provenance badges, post-compute anchors | `ConsumedFoodRow.piecesStepper` / `anchorBadge` / `weightedPiecesCaption` / `weightedBadgeText`, `setPiecesEaten`, `anchorAfterRescan`, `postComputeAnchor` | row has a `ServingAnchor` | 12 | the no-scale slider and its write path |
| Barcode mode | `LabelScanView(mode: .barcode)`, `LabelScanCoordinator.handleBarcode`, `NutritionLabelService.barcodeOutcome` | user taps *Scan barcode* | 2 | label mode's passive barcode behaviour |
| Label clarity | `legibility` field, `readingClarity`, `merge(clarity:)`, review banner | `.unclear` only | 2 | the normalise/merge numbers; `.partial` UI |
| Last-write-wins overrides | `ItemState.lastOverride`, `effectiveOverride`, `resolve`, `FoodResolution.overrideSource`, `mergeResolution` | any of brand pick / suggestion / scan | 2 | a card with a single payload resolves as before |
| `serving` vs `anchorServing` | `FoodResolution` | — | 2, 8, 12 | slider text (permissive accessor unchanged) |
| Persisted anchor fields | `FoodComponent.servingAnchor` / `pieceUnit` / `perPieceGrams` / `piecesEaten`, `makeFoodComponent` | applied anchors only (weighted: `labelFixed` rows) | 13 | rows without an anchor (defaults ""/0; lightweight migration) |
| Diagnostics + logs | `MassDiagnostics`, `[Anchor]` lines; `MassLog`'s `[Mass]`/`[Plate]`/`[Split]`, `volumeMethod`, `densitySource`, `splitBranch` (per row on a weighted plate), `volumeEatenCM3` | `[Anchor]` and `[Split]` inside the gate; `[Mass]`/`[Plate]` and the persisted fields on every plate | 13 | every number |
| Volume-bias audit | `scripts/audit_volume_bias.py` + three archives | offline | 13, §2.6 | the app (no estimator change was made from it) |

---

## Part 2 — Appendix

### 2.1 Symbols

| Symbol | Meaning | Units |
|---|---|---|
| V, V_raw | per-food volume from the estimator chain, integrated to the global base (weighted flows read this) | cm³ |
| pvol | the same, re-integrated from the item's local support and slab-clamped (no-scale flows and all fusion read this) | cm³ |
| V_after, ΔV | after-scan volume summed per canonical key; V − V_after | cm³ |
| ρ, ρ_min, ρ_max, σ_ρ | density prior mean, band and standard deviation (`DensityEntry`; `variance` holds σ, not σ²) | g/cm³ |
| ρ_serving | density implied by a volume-type label serving | g/cm³ |
| ℓ, llm | Gemini portion estimate for one item | g |
| b, bias | shared base-plane bias, the plate-wide minimum of V − ℓ/ρ | cm³ |
| V′, g, r | bias-corrected volume, geometric mass V′ρ, ratio g/ℓ | cm³, g, — |
| m, m^before, m^after | fused mass of one item on one frame | g |
| C, W_before, W_after | scale consumed total and the two gross weights | g |
| w_i | split weight of a row in the standard split (`attribute`); on a weighted plate with held rows, of a free row only | g |
| s_i, c_i | served and consumed grams of item i | g |
| p, n_before, n_after, e | grams per piece, before/after piece counts, grams eaten by count | g, pieces, g |
| 𝓑, 𝓝 | label rows (a countable label serving with a known pieces-eaten count, held fixed) and free rows (every other row) of a weighted plate | — |
| F_i, Σ_F | fixed grams of label row i, pieces eaten × p (`LabelPin.grams`), and their sum over 𝓑 | g |
| U | grams the user set with the portion slider on a weighted row; never rescaled | g |
| T | C − ΣU, the total the label and free rows share (C until the user sets a slider) | g |
| R | T − Σ_F, the remainder the free rows share (`WeightedSplitResult.remainder`; negative on an over-total plate) | g |
| η | edible fraction (1 − refuse) | — |
| n̂ | per-100 g nutrition vector (kcal, P, C, F, fiber) | per 100 g |
| k(i) | canonical key of item i (`canonicalKey`: density-DB name, else the lowercased food name) | — |
| tableY, baseY | global table plane and the per-segment integration base | m |

### 2.2 Formulas

Each entry: plain-ASCII line, rendered block, owning symbol and `file:line`.

**F1 — depth unprojection.** `LiDARCaptureService.buildPointCloud`, Services/LiDARCaptureService.swift:279-285.

```
x = (col - cx/sx)/(fx/sx) * d ; y = (row - cy/sy)/(fy/sy) * d ; p_world = camToWorld * [x, -y, -d, 1]
```

$$ \mathbf p_{\text{world}} = T\,[\,x,\,-y,\,-d,\,1\,]^{\mathsf T},\quad x = \tfrac{\mathrm{col}-c_x/s_x}{f_x/s_x}d,\ y = \tfrac{\mathrm{row}-c_y/s_y}{f_y/s_y}d $$

**F2 — voxel accumulation.** `VoxelKey`, `accumulate`, :392-402, :213-220.

```
key = (round(x/0.004), round(y/0.004), round(z/0.004)) ; last write wins ; stop admitting new keys at 300000
```

$$ \kappa(\mathbf p) = \operatorname{round}(\mathbf p / 0.004) $$

**F3 — table plane.** Capture-time guess `estimatePlaneY` :324-330 (15th-percentile Y, points within ±5 mm dropped at :316); analysis plane `PointCloudProcessor.detectTablePlaneY`, Services/PointCloudProcessor.swift:83-98.

```
tableY = centre of the most-populated 3 mm Y bin among points with y >= p99(y) - 0.40
```

$$ y_T = \left(\arg\max_b \#\{p : \lfloor y_p/0.003\rfloor = b,\ y_p \ge y_{99} - 0.4\} + \tfrac12\right)\cdot 0.003 $$

**F4 — segment subset and depth band.** `PointCloud.subset`, Models/PointCloud.swift:31-90.

```
keep p if mask(nx, ny) (or bbox contains) and dist(p, cam) <= p05(dist) + 0.20
```

$$ \mathcal S = \{p : \text{inside}(p) \wedge d_p \le d_{5\%} + 0.20\} $$

**F5 — sheet detection.** `detectSegmentSheetY`, :42-74.

```
for bins b in [0, 9mm/3mm]: if count(b) + count(b+1) >= 0.2 * n  → sheet at minY + (b+2)*3mm ; requires height > 30 mm, n >= 50
```

$$ y_{\text{sheet}} = y_{\min} + (b^\ast + 2)\cdot 0.003,\quad b^\ast = \min\{b \le 3 : N_b + N_{b+1} \ge 0.2\,n\} $$

**F6 — shed guards.** `MealAnalyzer.computeVolumes`, Services/MealAnalyzer.swift:189, :214-215, :225.

```
accept cut iff n_after >= max(30, n/4) and extent_after <= 0.85 extent_before and cut <= initialMinY + 0.022
plate (base rises) iff fromDetector and cut - tableY > 0.015
```

$$ \text{accept} \iff n' \ge \max(30, n/4)\wedge e' \le 0.85e \wedge y_c \le y^{(0)}_{\min} + 0.022;\quad \text{plate} \iff \text{detector} \wedge y_c - y_T > 0.015 $$

**F7 — top-outlier trim.** `PointCloud.trimmingTopOutliers`, Models/PointCloud.swift:145-153.

```
keep p if y_p <= baseY + p90(h) + 0.02
```

$$ \mathcal S' = \{p : y_p \le y_B + h_{90\%} + 0.02\} $$

**F8 — top + side slice integral.** `TopSideVolume.computeVolume`, Algorithms/TopSideVolume.swift:118-123 (width + median gap), :127 (peak = 90th-percentile h), :161-167 (midpoint integration), 60 slices (:31), MAD outlier rejection ±4·MAD, never tighter than 5 mm (:81-92).

```
w_i = (v_max - v_min) + median_gap ; h_i = p90(h) ; V = sum_i fill * w_i * h_i * (u_hi - u_lo)_i
```

$$ V = \sum_i \text{fill}\, w_i\, h_i\,\Delta u_i $$

**F9 — fill factor.** :148-152, over slabs with ≥ 6 points (all slabs if none); when the point-weighted peak sum is zero (every slab flat at the base) the fill degenerates to π/4, the dome value (:152).

```
fill = clamp( sum(meanH_i * n_i) / sum(peak_i * n_i), 0.5, 1.0 )   if sum(peak_i * n_i) > 0 ;  else fill = pi/4
```

$$ \text{fill} = \begin{cases}\operatorname{clamp}\!\left(\dfrac{\sum_i \bar h_i n_i}{\sum_i h^{\text{pk}}_i n_i}, 0.5, 1\right) & \sum_i h^{\text{pk}}_i n_i > 0\\[1.2ex] \pi/4 & \text{otherwise}\end{cases} $$

**F10 — overhang triggers and spheroid.** :182-231.

```
baseNarrowing = widestLayerFrac > 0.3 and baseLayerW < 0.75 maxLayerW      (12 height layers, support >= max(3, n/100))
roundedSolid  = peak >= 0.6 min(L, W) and 0.64 <= fill <= 0.90 and 0.7 <= W/L <= 1/0.7
if either: V = pi/6 * L * W * H
```

$$ V = \frac{\pi}{6} L\,W\,H \quad\text{when } \text{baseNarrowing} \vee \text{roundedSolid} $$

**F11 — mesh signed prism.** `MeshVolume.signedPrism`, Algorithms/MeshVolume.swift:101-110; centroid must sit in a dilated footprint cell, above base + 2 mm and below the 98th-percentile top + 1 cm (:59-61, :76); duplicates removed on a (½ cm, 5 mm, ½ cm) voxel (:69-80); needs ≥ 8 triangles (:87) and the chain needs ≥ 150 (MealAnalyzer.swift:292).

```
V = | sum_tri 0.5 * ((bx-ax)(cz-az) - (cx-ax)(bz-az)) * mean(clamp(y - baseY, 0, maxH)) |
```

$$ V = \Big|\sum_{t} \tfrac12\big((b_x-a_x)(c_z-a_z)-(c_x-a_x)(b_z-a_z)\big)\cdot \overline{\operatorname{clamp}(y - y_B, 0, h_{\max})}\Big| $$

**F12 — height map and ellipsoid.** `HeightMapVolume.computeVolume`, Algorithms/HeightMapVolume.swift:48-66 (6 mm cells, :34; interior holes filled from ≥ 3 neighbours over 8 passes, :211-246), `ellipsoidFit` :110-141.

```
V_hm = sum_cells cell^2 * max(top_cell - baseY, 0)
V_el = pi/6 * major * minor * minor   (thickness := minor) ; used iff minor > 0.5 cm and apex97 >= 0.25 minor
```

$$ V_{\text{hm}} = \sum_c a^2 \max(y^{\text{top}}_c - y_B, 0),\qquad V_{\text{el}} = \frac{\pi}{6}\,a_{\text{maj}}\,a_{\text{min}}^2 $$

**F13 — convex hull by slices.** `ConvexHullBySlices.computeVolume`, Algorithms/ConvexHullBySlices.swift:22-44, 100 slices (:7); base-free (slices from the cloud's own minimum Y).

```
V = sum_slices area(convexHull_XZ(slice)) * sliceHeight
```

$$ V = \sum_{s} A_{\text{hull}}(s)\,\Delta y $$

**F14 — estimator selection, floor, measured flag, stand-in.** MealAnalyzer.swift:287-309, :360-380.

```
V = topside if useTopSide && topside > 0.5 ; else mesh if mesh > 0.5 && tris >= 150 ; else hull if chbs||granular ; else heightmap
V_raw = max(V, 0.1) ; measured = n >= 20 && V > 0.5 ; unmeasured items ← mean of measured V (and of measured pvol)
```

$$ V_{\text{raw}} = \max(V, 0.1),\qquad V_i \leftarrow \overline{V_{\text{measured}}}\ \text{if } \neg\text{measured}_i $$

**F15 — local support.** `PointCloudProcessor.detectLocalSupportY`, :124-215.

```
floor = p05(y_item) ; ring = scene points in the annulus (2..5 cells out) with globalY - 5mm <= y <= min(floor + 10mm, globalY + 50mm)
ringY = centre of the best 2-bin 3mm window if >= 40 ring points and the window holds >= 20% ; else floor - 8mm
baseY = min(candidate, floor + 3mm, globalY + 40mm) ; no-op unless baseY - globalY > 6mm
```

$$ y_B = \min(y_{\text{cand}},\ y_{\text{floor}} + 0.003,\ y_G + 0.04),\qquad \text{raise} = y_B - y_G > 0.006 $$

**F16 — slab clamp and footprint.** `MealAnalyzer.slabBoundedPhotoVolume`, :458-468; `footprintAreaCM2`, :471-479.

```
slab = A_fp * raised_m * 100 * 1.2 ; pvol = min(max(V_photo, max(V_raw - slab, 0.1)), V_raw) ; A_fp = #occupied 1cm cells
```

$$ \text{pvol} = \min\!\big(\max(V_{\text{photo}},\ \max(V_{\text{raw}} - 1.2\,A_{\text{fp}} h\cdot 100,\ 0.1)),\ V_{\text{raw}}\big) $$

**F17 — volume selector.** `ConsumedViewModel.volumeSelector`, ViewModels/ConsumedViewModel.swift:738-742.

```
V_used = volumeCM3 if usesScale else (volumeCM3PhotoOnly > 0 ? volumeCM3PhotoOnly : volumeCM3)
```

$$ V = \begin{cases}V_{\text{raw}} & \text{scale}\\ \text{pvol} > 0\ ?\ \text{pvol} : V_{\text{raw}} & \text{no scale}\end{cases} $$

**F18 — density match score.** `DensityDatabaseService.match`, Services/DensityDatabaseService.swift:127-162 (head noun = last non-state token, :135; state words :96-99).

```
score(term) = 100 * [head in tokens(term)] + |tokens(query) ∩ tokens(term)| ; best by score, tie → longer term ; FAO tier requires head hit
```

$$ \text{score} = 100\,[h \in T] + |Q \cap T| $$

**F19 — derived density from a portion, plausibility band, entry band.** :341-342, :167-169, :173-182.

```
rho = gramWeight / (ml_unit * amount) ; accept 0.1 <= rho <= 1.4 ; entry: min 0.85 rho, max 1.15 rho, sigma 0.08 rho, algorithm chbs iff rho < 0.6
```

$$ \rho = \frac{g}{\mathrm{ml}\cdot a},\quad [\rho_{\min}, \rho_{\max}] = [0.85\rho, 1.15\rho],\ \sigma = 0.08\rho $$

**F20 — NEW serving-derived density.** `ServingSize.derivedDensity`, Models/ServingSize.swift:131-136; `volumeMillilitres`, :71-83; `ServingAnchoredMass.densityEntry`, :339-343.

```
rho_serving = grams / (count * ml(unit))  if !isVolumeDeclared and unit is exactly one volume token ; nil unless 0.1..1.4
```

$$ \rho_{\text{serving}} = \frac{g}{n\cdot \mathrm{ml}(u)} $$

**F21 — fusion bias.** `PhotoOnlyFusion.fuse`, Algorithms/PhotoOnlyFusion.swift:85-91.

```
bias = max(0, min_i (V_i - llm_i / rho_i)) over measured items with llm > 0, only if >= 2 such items
```

$$ b = \max\!\big(0, \min_i (V_i - \ell_i/\rho_i)\big) $$

**F22 — fusion per item.** :113-143.

```
V' = max(V - bias, 0.2 V) ; g = V' rho ; r = g/llm ; gate = 0.6 <= r <= 1.6 ; implausible = llm/V' > rho_max
sigma_g = 0.60 if !gate || implausible else 0.10 ; m = exp((ln g / sigma_g^2 + ln llm / 0.33^2) / (1/sigma_g^2 + 1/0.33^2))
no llm → m = V rho ; unmeasured with llm → m = llm (flagged)
```

$$ m = \exp\!\left(\frac{\sigma_g^{-2}\ln(V'\rho) + \sigma_\ell^{-2}\ln \ell}{\sigma_g^{-2}+\sigma_\ell^{-2}}\right),\quad V' = \max(V - b, 0.2V) $$

**F23 — H2 allocation (legacy path only).** `PhotoOnlyFusion.allocate`, :63-77; called only by `ResultsViewModel.calculateWithWeight` (§2.5).

```
m_i' = m_i * W / sum_j m_j   (nil without a weight, without any LLM signal, or with a zero fused total)
```

$$ m'_i = m_i \frac{W}{\sum_j m_j} $$

**F24 — NEW two-fuse isolation.** `ConsumedViewModel.fuseIsolatingDensitySwaps`, ViewModels/ConsumedViewModel.swift:1564-1576.

```
out_i = fuse(swapped)_i if (rho_i or rho_max_i changed) else fuse(legacy)_i ; legacy nil or no change → fuse(items) once
```

$$ m_i = \begin{cases} \text{fuse}(\text{swapped})_i & \rho_i \ne \rho^{\text{legacy}}_i\\ \text{fuse}(\text{legacy})_i & \text{otherwise}\end{cases} $$

**F25 — weighted split.** `ConsumedViewModel.weightedSplit`, :1340-1477 (three cases, over the label rows' F_i from F28); the standard split is `attributeDetailed`, :1208-1260 (`attribute`, :1189-1200, is a thin wrapper that drops the branch); `wantsHybrid`, :1266-1270; the cases are walked through in §1.4 step 8b.

```
C   = W_before − W_after                 scale total (> 0)
F_i = piecesEaten_i × gramsPerPiece_i    countable label serving ("3 cookies (34g)") with a photo/stepper count
B   = rows with F_i ;  N = every other row (generic foods, volume-type or grams-only servings, uncounted, after scan failed, duplicate key) ;  SF = Σ_{i∈B} F_i
standard(S, T): the pre-existing split, run on rows S only
    hybrid = (≥ 50% of S's keys appear in the after scan) and the after scan is non-empty
    w_i = hybrid ? max(0, V_i − min(Vafter_i, 1.2·V_i))·ρ_i   (all zero → proportional)
                 : fused_i (Σ_S fused > 0) else V_i·ρ_i
    c_i = T·w_i / Σ_S w        (Σ_S w = 0 → T/|S| each)
NO BRANDED    B = ∅          : c = standard(all, C)                          byte-identical to the previous build
SOME BRANDED  B ≠ ∅, N ≠ ∅
              SF ≤ C         : c_i = F_i (i∈B) ;  c_N = standard(N, C − SF)
              SF > C         : c_i = C·F_i/SF (i∈B) ; c_i = 0 (i∈N) ; warn → "check the pieces stepper"
ALL BRANDED   N = ∅
              SF > 0         : c_i = C·F_i/SF        (SF = C → F_i exactly ; SF > C → warn)
              SF = 0         : c_i = C·s_i/Σs,  s_i = n_before·gramsPerPiece  (Σs = 0 → C/|B|) ; warn
Results screen: slider grams U are taken off the top — T = C − ΣU replaces C above; U rows never rescale.
```

$$
c_i=\begin{cases}
C\,\dfrac{w_i}{\sum_{j} w_j} & \mathcal B=\varnothing\\[4pt]
F_i & i\in\mathcal B,\ \mathcal N\neq\varnothing,\ \Sigma_F\le C\\[4pt]
(C-\Sigma_F)\,\dfrac{w_i}{\sum_{j\in\mathcal N} w_j} & i\in\mathcal N,\ \Sigma_F\le C\\[4pt]
C\,\dfrac{F_i}{\Sigma_F} & i\in\mathcal B,\ (\mathcal N=\varnothing\ \lor\ \Sigma_F>C),\ \Sigma_F>0\\[4pt]
0 & i\in\mathcal N,\ \Sigma_F>C
\end{cases}\qquad \Sigma_F=\sum_{i\in\mathcal B}F_i,\quad w \text{ from } \mathrm{standard}(\mathcal N)
$$

**F26 — no-scale consumed.** `fusedConsumedMasses`, :1500-1509.

```
c_i = max(0, m_before_i - afterMassByKey[k(i)])   (missing key → 0)
```

$$ c_i = \max\!\big(0, m^{b}_i - \textstyle\sum_{k(j) = k(i)} m^{a}_j\big) $$

**F27 — NEW no-scale anchor overlay.** `anchoredConsumedMasses`, :1517-1537.

```
served_i = anchoredServed_i ?? fusedServed_i
consumed_i = anchoredEaten_i ?? anchoredServed_i * clamp(fusedConsumed_i / fusedServed_i, 0, 1) (1 if fusedServed <= 0 or non-finite) ?? fusedConsumed_i
```

$$ c_i = e_i \ \text{or}\ s_i\operatorname{clamp}\!\big(c^{f}_i / m^{b}_i, 0, 1\big)\ \text{or}\ c^{f}_i $$

**F28 — NEW pieces.** `ServingSize.perPieceGrams` :122-125, `ServingAnchoredMass.pieceAnchor` :368-374, `piecesEaten` :380-384; served/eaten vectors at ViewModels/ConsumedViewModel.swift:890-894; NEW weighted pieces eaten `ConsumedViewModel.labelPin`, :1281-1308 (called at :961-967, and by `finishLabelCount` :1930-1956 for a results-screen count).

```
p = grams / count (countable only) ; served = n_before p ; eaten = (presentAfter ? (n_after counted ? max(0, n_before - n_after) : nil) : n_before) * p      (no scale; nil → F27's fused fraction)
weighted : F = pieces * p, pieces = n_before                               declared finished, or scanned and the key absent
                                  = nil (row not fixed, stays free)        after scan taken but its volumes not computed
                                  = max(0, n_before - n_after)             scanned, present, every segment counted
                                  = n_before * clamp((V - Vafter)/V, 0, 1) scanned, present, uncounted ; V <= 0 or non-finite → nil
```

$$ p = g/n,\quad s = n_b p,\quad e = \big(\text{present} ? (\text{counted} ? \max(0, n_b - n_a) : \varnothing) : n_b\big)\,p,\qquad F = p\begin{cases} n_b & \text{finished} \lor \neg\text{present}\\ \max(0, n_b - n_a) & \text{counted}\\ n_b\operatorname{clamp}\!\big((V - V^{a})/V, 0, 1\big) & \text{uncounted}\\ \varnothing & \text{after scan failed}\end{cases} $$

**F29 — NEW anchor plausibility.** `ServingAnchoredMass.anchorPlausible`, :393-402.

```
plausible = !( (a/geom > 2.5 || a/geom < 0.4) && (a/llm > 2.5 || a/llm < 0.4) ) ; true when any input is missing or non-positive
```

$$ \text{plausible} \iff \neg\big(\text{off}(a/(V\rho)) \wedge \text{off}(a/\ell)\big),\quad \text{off}(x) \iff x > 2.5 \vee x < 0.4 $$

**F30 — served masses.** `weightedSplit`, ViewModels/ConsumedViewModel.swift:1467-1472, with `WeightedSplitInputs.plateFinished` :144-146 (scale); :1035 (no scale).

```
scale : served_i = consumed_i if plateFinished else (labelServed_i ?? V_raw_i rho_i) ; plateFinished = declared || (after scan ran && afterVolByKey empty) ; labelServed = n_before p
no scale : served_i = anchoredServed_i ?? m_before_i
```

$$ s_i = \begin{cases} c_i & \text{plate finished}\\ s^{\text{anchor}}_i \ \text{or}\ V_i\rho_i & \text{scale}\\ s^{\text{anchor}}_i \ \text{or}\ m^{b}_i & \text{no scale}\end{cases} $$

**F31 — finished / present.** :1082-1083, `afterScanShows` :1601-1603.

```
presentAfter(k) = !((afterVolByKey[k] ?? 0) <= 0) ; itemFinished = declaredFinished || (afterResult != nil && !presentAfter(k))
```

$$ \text{finished}_i \iff \text{declared} \vee (\exists\,\text{after} \wedge \neg\text{present}(k(i))) $$

**F32 — edible fraction.** `RefuseAdjustment.edibleFraction(for:name:)`, Algorithms/RefuseAdjustment.swift:152-157, :123-144.

```
eta = 1 if edible-basis (brandDB, nutritionLabel) or "weighed with" ; else 1 - srRefuse[fdcId] ; else 1 - keywordRow ; else 1
```

$$ \eta = 1 - r $$

**F33 — macros with the refuse rule.** `ConsumedComponent.macros`, ViewModels/ConsumedViewModel.swift:439-444; `NutritionPer100g.scaled`, Models/NutritionData.swift:99-108.

```
consumed = per100 * consumed_g * (finished ? eta : 1) / 100 ; served = per100 * served_g * eta / 100
```

$$ M^{c} = \tfrac{c\,(\text{fin}?\eta:1)}{100}\,\hat{\mathbf n},\qquad M^{s} = \tfrac{s\,\eta}{100}\,\hat{\mathbf n} $$

**F34 — tenths grid, sums, leftovers.** `Double.roundedToTenth` :168, `MealMacros.init` :144-150, `+` :155-163; `recomputeTotals` ViewModels/ConsumedViewModel.swift:2091-2107.

```
x -> round(10 x)/10 at construction and after every + ; leftover = max(served_total - consumed_total, 0) per macro
```

$$ \tilde x = \operatorname{round}(10x)/10,\qquad M^{\ell} = \max(M^{s}_{\Sigma} - M^{c}_{\Sigma}, 0) $$

**F35 — label normalisation.** `NutritionLabelService.normalize`, Services/NutritionLabelService.swift:157-195.

```
per100 printed → as is (per-100 ml warned) ; else perServing * 100 / serving_g ; else perServing * 100 / serving_ml (warned) ; else nil
```

$$ \hat{\mathbf n} = \mathbf n_{\text{serving}} \cdot \frac{100}{g_{\text{serving}}} $$

**F36 — label ⊕ barcode merge (with NEW clarity).** `merge`, :210-258.

```
label plausible → label (.label, clarity as read; barcode fills brand/product; warn if |kcal_label - kcal_row|/kcal_row > 0.15)
label implausible & row → row (.barcode, .unclear) ; implausible & no row → label (.label, max(clarity, .unclear))
no label & row → row (.barcode, .unclear) ; neither → nil
```

$$ \text{clarity}_{\text{out}} = \max(\text{clarity}_{\text{read}},\ \text{rescued}\ ?\ \text{unclear} : \text{clear}) $$

**F37 — Atwater plausibility.** `NutritionPer100g.atwaterPlausible`, Models/NutritionData.swift:116-123.

```
computed = 4P + 4C + 9F ; kcal < 5 → P + C + F < 2 ; else |kcal - computed| <= 0.25 kcal or <= 15
```

$$ |k - (4P + 4C + 9F)| \le \max(0.25k, 15) $$

**F38 — serving parse and text.** `ServingSize.parseHousehold` :146-165, `servings(forGrams:)` :30-32, `portionText` :36-44, `formatQuantity` :200-220.

```
(count, unit) from the household line with the parenthetical stripped ("about", "1 1/2", "½" handled) ; servings = grams / serving_g
pieces → nearest 0.5 ("<½" below 0.5) ; measures → ¼ ⅓ ½ ⅔ ¾ within 0.04, else %.1f
```

$$ n_{\text{serv}} = g/g_{\text{serving}},\qquad q_{\text{pieces}} = \tfrac12\operatorname{round}(2\,n_{\text{serv}}\,n) $$

**F39 — NEW countable serving.** `isCountable`, :103-115, pattern :119.

```
countable iff count whole >= 1, no unit token in measures, and the ORIGINAL text's "(...)" body (lowercased) has no \d+(\.\d+)?\s*(?!g\b|gram|grams|ml\b|mlt\b|oz\b|ounce)[a-z]+
```

$$ \text{countable} \iff n \in \mathbb N_{\ge 1} \wedge U \cap \text{measures} = \varnothing \wedge \neg\text{nonMetricCount}(\text{paren}) $$

**F40 — NEW volume units.** `volumeMillilitres`, :71-83, table :85-94.

```
cup 236.588 | tbsp, tablespoon 14.787 | tsp, teaspoon 4.929 | ml 1 | l, liter, litre 1000 | pint 473.176 | quart 946.353 | "fl oz" 29.5735 ; exactly one token (two for fl oz), singularised
```

$$ \mathrm{ml}(u) \in \{236.588, 14.787, 4.929, 1, 1000, 473.176, 946.353, 29.5735\} $$

**F41 — NEW last-write-wins.** `FoodConfirmView.effectiveOverride`, Views/Results/FoodConfirmView.swift:594-608; `resolve` :622-693; `ConsumedViewModel.mergeResolution` ViewModels/ConsumedViewModel.swift:660 (static; instance caller :648); `applyNutritionOverride` :1764-1818.

```
winner = lastOverride if present(lastOverride) else first present of [scan, suggestion, brandRow] ; override := winner's profile ; labelScan always carried
merge(existing, new) = new, except a generic suggestion carried when new.overrideSource == nil && existing was .suggestion with no brandRow, a USDA override and the same chosenName
```

$$ \omega = \ell\,[\text{present}(\ell)] \ \text{or}\ \min_{\prec}\{\text{scan}, \text{suggestion}, \text{brandRow}\} \cap \text{present} $$

**F42 — NEW serving accessors.** `FoodResolution.serving` / `anchorServing`, Models/FoodResolution.swift:78-101.

```
serving = anchorServing ?? brandRow.serving ?? labelScan.servingSize ?? labelScan.barcodeProduct.serving
anchorServing = scan → labelScan.servingSize ?? barcodeProduct.serving | brandRow → brandRow.serving | suggestion → brandRow?.serving | nil → nil
```

$$ S_{\text{anchor}} = S(\omega),\qquad S_{\text{display}} = S_{\text{anchor}} \ \text{or}\ S(\text{any carried payload}) $$

**F43 — USDA generic rank tuple.** `NutritionService.selectBestFood`, Services/NutritionService.swift:565-600.

```
rank = (headPenalty + min(noise,1), prepMismatch, -specificity, dataTypePriority, index) ; min wins ; headPenalty 2 → nil
```

$$ \text{pick} = \arg\min_d\,(h_d + \min(\nu_d,1),\ \pi_d,\ -\sigma_d,\ \tau_d,\ i_d) $$

**F44 — CoFID score.** `lookupCoFID`, :112-148.

```
score = 10 * overlap - 15 * prepMismatch - 5 * weighedWith ; head noun required
```

$$ \text{score} = 10\,o - 15\,\pi - 5\,\omega_w $$

**F45 — slider stops.** `PortionScale`, Views/Consumed/PortionSliderView.swift:8-25; write :159-166 (on a weighted plate the write pins the row, step 12).

```
stops = [0, .25, .5, .75, 1, 1.25, 1.5, 1.75, 2, 3, 4, 5, 6, 8, 10] ; base = estimate > 0 ? estimate : 50 ; grams = (stop == 1) ? estimate : round(base * stop)
```

$$ g = \begin{cases}\hat g & \text{stop} = 1\\ \operatorname{round}(\text{base}\cdot\text{stop}) & \text{otherwise}\end{cases} $$

**F46 — NEW pieces stepper.** `ConsumedFoodRow.snappedPieces` Views/Consumed/ConsumedResultsView.swift:447-450, `stepperUpperBound` :456-461, `ConsumedViewModel.setPiecesEaten` ViewModels/ConsumedViewModel.swift:1998-2026 (on a weighted plate a step pins the row at n pieces and re-splits instead of writing grams; `current` counts the row's label pin, `pinnedGrams` :429-431).

```
current = round(2 grams/p)/2 ; upper = ceil(2 max(2 served, current + 2, 10 max(estimate, 50)/p))/2 ; write grams = max(0, round(2n)/2) p
```

$$ n_{\max} = \tfrac12\left\lceil 2\max\!\big(2n_s,\ n_{\text{cur}}+2,\ 10\max(\hat g,50)/p\big)\right\rceil $$

**F47 — persisted density.** `ConsumedResultsView.makeFoodComponent`, Views/Consumed/ConsumedResultsView.swift:263-265, :279.

```
densityGPerCM3 = pieces anchor ? diagnostics.densityPrior : (V > 0 ? served / V : 1.0) ; piecesEaten = p > 0 ? consumed / p : 0
```

$$ \rho_{\text{saved}} = \text{pieces} ? \rho_{\text{prior}} : s/V $$

**F48 — NEW post-compute anchor rules.** `anchorAfterRescan` ViewModels/ConsumedViewModel.swift:1966-1974, `postComputeAnchor` :1980-1990, `describesSameServing` Models/ServingSize.swift:419-428; NEW weighted rescan `weightedRescan` :1835-1843, applied in `applyNutritionOverride` :1764-1818, count landed by `finishLabelCount` :1930-1956.

```
candidate nil → keep existing only if appliedAtCompute ; existing applied && same serving (|p - p'| < 1e-6 && same unit, or |rho - rho'| < 1e-6) → keep existing ; else candidate (never applied)
candidate: countable → .pieces(p, unit, served = round(2 consumed/p)/2, left nil, applied false) ; volume-type → .density(rho_serving, text, applied false)
weighted row (held = the row has a label pin, from compute, a results-screen count or the stepper):
    held && (candidate nil || existing ≡ candidate)  → keep            (count and grams unchanged; macros re-derived)
    candidate countable && key not duplicated        → count           (drop the old count; count that food on the stored photos; hold at labelPin(count); re-split)
    otherwise                                        → free(held ? candidate : anchorAfterRescan(existing, candidate))   (re-split with the row in 𝓝)
```

$$ A' = \begin{cases} A & \text{cand} = \varnothing \wedge A.\text{applied}\\ A & A.\text{applied} \wedge A \equiv \text{cand}\\ \text{cand} & \text{otherwise}\end{cases},\qquad
\text{weighted: } \begin{cases} \text{keep} & \text{held} \wedge (\text{cand} = \varnothing \lor A \equiv \text{cand})\\ \text{count} & \text{cand countable} \wedge \neg\text{dup}\\ \text{free} & \text{otherwise}\end{cases} $$

**F49 — `[Mass]` / `[Plate]` implied-density rule.** `MassLog.impliedText`, ViewModels/ConsumedViewModel.swift:271-288 (an exhaustive switch over `MassDiagnostics.splitBranch: SplitBranch?`); `plateLine`, :292-324; ΣΔV from `ConsumedViewModel.volumeEatenCM3(of:)`, :1615-1625.

```
anchored, or anchor in {llm, serving}, or split in {fusedProportional, equalSplit, labelFixed, labelScaled, noRemainder, userSet} → implied = final / V (a real ratio ; "- (V 0)" when V == 0)
split == volumeProportional → "=prior×k (over V)" ; split == leftoversHybrid → "=prior×k (over ΔV)" since mass_i/ΔV_i = rho_i k
k = R / sum_{j in N} w_j , R = C − ΣU − Σ_F  (one k shared by the free rows ; k = C / sum w on a plate with no held row)
split == nil (no-scale item the LLM never touched; no split ran) → "=prior×(1−Vafter/V)"  since final = V rho − Vafter rho, a per-item factor, not the plate-wide k
plate: implied = ate / ΣΔV , ΣΔV = sum over keys of max(0, ΣV_before − V_after), netted once per key ; "- (ΣΔV 0)" when ΣΔV == 0
```

$$ \text{implied}_i = \begin{cases} c_i / V_i & \text{real}\\ \rho_i\,R/\textstyle\sum_{j\in\mathcal N} w_j & \text{proportional (over } V \text{ or } \Delta V)\\ \rho_i\,(1 - V^{\text{after}}_i / V_i) & \text{no split (no scale, no LLM)}\end{cases},\qquad \text{implied}_{\text{plate}} = C / \textstyle\sum_{k} \max\!\big(0,\ \textstyle\sum_{i:k(i)=k} V_i - V^{\text{after}}_k\big)$$

### 2.3 Constants

| Constant | Value | Symbol | File:line |
|---|---|---|---|
| Accumulation voxel | 4 mm | `accumulationVoxelSize` | Services/LiDARCaptureService.swift:46 |
| Point cap | 300 000 | `maxAccumulatedPoints` | :47 |
| Depth clip | 0.05 < d < 0.8 m | literal in `buildPointCloud` | :274 |
| Frame stride | every 3rd frame | `frameCounter % 3` | :418 |
| Keyframe refresh | 20 processed frames | `keyframeRefreshInterval` | :68 |
| Capture-time plane percentile / removal | 15th pct, ±5 mm | `estimatePlaneY`, filter | :329, :316 |
| Table-plane bin / window | 3 mm, 0.40 m below p99 | `detectTablePlaneY` | Services/PointCloudProcessor.swift:83-98 |
| Food band above table | 0.30 m | `maxFoodHeight` | Services/MealAnalyzer.swift:49 |
| Sheet window / search top / share | 2 bins × 3 mm, 9 mm, ≥ 20% | `detectSegmentSheetY` | PointCloudProcessor.swift:42-74 |
| Shed guards | ≥ max(30, n/4) pts, ≤ 0.85 extent, ≤ 22 mm, plate > 15 mm, blind +10/15/20 mm, 4 passes, needs height > 45 mm | shed loop | MealAnalyzer.swift:189-234 |
| Top-outlier trim | p90 + 2 cm | `trimmingTopOutliers` | Models/PointCloud.swift:145 |
| Cluster grid | 1 cm | `largestCluster` | :158 |
| Subset depth band / near pct | 0.20 m, 5% | `subset` | :77-80 |
| Mask instance share / bbox pad / min px | ≥ 8%, 0.03, > 50 | `masks` | Services/FoodMaskService.swift:88, :98, :129 |
| Instance vote | ≥ 20 visible, ≥ 30% | `dominantLabel` | MealAnalyzer.swift:419-421 |
| Mesh gates | > 0.5 cm³, ≥ 150 tris (chain), ≥ 8 tris (estimator), p98 top + 1 cm, base + 2 mm | selection, `MeshVolume` | MealAnalyzer.swift:292; Algorithms/MeshVolume.swift:87, :59-61, :76 |
| Mesh cell / dedup voxel | 1 cm; ½ cm × 5 mm × ½ cm | `cellSize`, `voxelKey` | MeshVolume.swift:24, :140-147 |
| Height-map cell / fill | 6 mm; ≥ 3 neighbours, 8 passes | `cellSize`, `fillInteriorHoles` | Algorithms/HeightMapVolume.swift:34, :221, :239 |
| Ellipsoid gate | minor > 0.5 cm, apex97 ≥ 0.25 minor | `isRoundedSolid` | :127, :138 |
| CHBS slices | 100 | `sliceCount` | Algorithms/ConvexHullBySlices.swift:7 |
| TopSide slices / MAD / min tol | 60; ±4·MAD; 5 mm | `sliceCount`, `uTol` | Algorithms/TopSideVolume.swift:31, :89-90 |
| TopSide peak pct / dense slab / fill clamp (π/4 when the peak sum is 0) | 90th; ≥ 6 pts; [0.5, 1] | `computeVolume` slab loop (`peak`), `dense`, `fill` | Algorithms/TopSideVolume.swift:127, :148, :152 |
| Overhang: layers, support, widest frac, base ratio | 12; max(3, n/100); > 0.3; < 0.75 | `layerCount`, `minLayerSupport`, `baseNarrowing` (layer scan in `computeVolume`) | Algorithms/TopSideVolume.swift:182, :196, :205 |
| Overhang: tall, dome band, round | ≥ 0.6; [0.64, 0.90]; [0.7, 1/0.7] | `tall`, `domeTop`, `roundFootprint` | Algorithms/TopSideVolume.swift:216, :219, :221 |
| Volume floor / measured | 0.1 cm³; ≥ 20 pts and > 0.5 cm³ | `volumes`, `measured` | MealAnalyzer.swift:305, :309 |
| Local support | deadZone 6 mm, cell 1 cm, ring 2..5, maxRaise 40 mm, band −5 mm / +10 mm, ≥ 40 pts, ≥ 20%, floor − 8 mm, floor + 3 mm | `detectLocalSupportY` params | PointCloudProcessor.swift:128-132, :165-166, :177, :193, :205, :212 |
| Slab slack / floor | 1.2; 0.1 cm³ | `slabBoundedPhotoVolume` | MealAnalyzer.swift:465-466 |
| Density plausibility | 0.1 ≤ ρ ≤ 1.4 | `isPlausibleFoodDensity` | Services/DensityDatabaseService.swift:167-169 |
| Entry band | 0.85 / 1.15 / σ 0.08 / chbs < 0.6 | `makeEntry` | :173-182 |
| Cup / tbsp / tsp | 236.588 / 14.787 / 4.929 ml | `cupML` … | :63-65; Models/ServingSize.swift:86-94 |
| Fallback densities | 0.25 / 1.02 / 1.02 / 0.75 / 0.90 | `fallbackEntry` | DensityDatabaseService.swift:351-366 |
| Curated head-noun score | 100 + overlap | `match` | :151 |
| Fusion σ_LLM / σ_good / σ_bad | 0.33 / 0.10 / 0.60 | `sigmaLLM`, `sigmaGeomGood`, `sigmaGeomBad` | Algorithms/PhotoOnlyFusion.swift:41-43 |
| Fusion gate / floor | [0.6, 1.6]; 0.2 V | `gateLow`, `gateHigh`, `biasVolumeFloor` | :44-46 |
| Bias needs | ≥ 2 dual-signal items | `deltas.count >= 2` | :91 |
| Hybrid gates | ≥ 50% of the keys being split matched (every key with no label row; the free rows' keys otherwise); V_after ≤ 1.2 V | `wantsHybrid`, `attributeDetailed` | ViewModels/ConsumedViewModel.swift:1266-1270, :1235 |
| Weighted label split tolerance | none: label grams over what the scale leaves (Σ_F > T) by any amount rescale the label rows and zero the free rows | `weightedSplit` | ViewModels/ConsumedViewModel.swift:1413 |
| Weighted slider release / clamp | within 0.5 g of the row's estimate releases the pin; clamp [0, C − Σ other held rows] | `setConsumedMass` | ViewModels/ConsumedViewModel.swift:2060, :2075-2075 |
| Anchor plausibility | 2.5× either way, two references | `anchorPlausible` | Models/ServingSize.swift:398-399 |
| Piece count accept / round | 0…500; nearest 0.5 | `parseResponse` | Services/PieceCountService.swift:78-79 |
| Piece count call | temp 0, 1024 tokens, 15 s, 1 attempt | `count` | :110-114 |
| Portion accept / mock | 1–3000 g; 120 g | `parsePortionResponse`, `mockEstimates` | Services/PortionEstimationService.swift:166, :190 |
| Portion / identify generation | temp 0.1, 4096 tokens, thinking low, 2 attempts | | PortionEstimationService.swift:96-102, :112; FoodIdentificationService.swift:60-71, :87 |
| Label energy disagreement | > 15% | `merge` | Services/NutritionLabelService.swift:236 |
| Atwater tolerance | 25% or 15 kcal; < 5 kcal → macros < 2 g | `atwaterPlausible` | Models/NutritionData.swift:116-123 |
| Label upload | ≤ 1600 px, JPEG 0.8 | `jpegForUpload` | NutritionLabelService.swift:289-304 |
| Barcode symbologies | EAN-13, EAN-8, UPC-E | `symbologies` | Views/LabelScan/LabelCameraController.swift:26, :137 |
| GTIN min digits / variants | ≥ 8; as scanned, 12, 14 | `lookup(gtin:)`, `gtinQueryVariants` | Services/BrandedFoodService.swift:87, :132-141 |
| Passive barcode wait | 15 × 200 ms | `read` | LabelScanView.swift:516-520 |
| Slider stops / default / min window | see F45; 2×; 1¼× | `PortionScale` | Views/Consumed/PortionSliderView.swift:8-14 |
| Slider zero-estimate base | 50 g | `base(for:)` | :72-74 |
| Stepper step / bound | 0.5 piece; F46 | `piecesStepper`, `stepperUpperBound` | Views/Consumed/ConsumedResultsView.swift:406, :456-461 |
| Tenths grid | 0.1 | `roundedToTenth` | Models/NutritionData.swift:168 |
| Resolver keyword estimates | chicken/turkey 165; salmon/fish 208; beef/steak 250; rice 130; pasta/noodle 158; salad/lettuce/green 20; potato 93; bread 265; egg 155; else 150 kcal / 8 P / 18 C / 5 F / 2 fiber | `NutritionService.fallbackNutrition` | Services/NutritionService.swift:699-730 |
| Throw-path estimate profile | 150 kcal / 8 P / 18 C / 5 F / 2 fiber (only if `fetchNutrition` throws) | `ConsumedViewModel.nutrition(for:)` | ViewModels/ConsumedViewModel.swift:1756 |
| Viewpoint bands (shipping modes) | top ≤ −0.90; oblique (−0.82, −0.60]; pose gate top ≤ −0.75, oblique (−0.88, −0.45] | `keyframeBands`, `stepwisePoseBands` | Models/ScanQuality.swift:93, :224 |

### 2.4 Data sources

| Source | Used for | Where | Notes |
|---|---|---|---|
| ARKit smoothed scene depth, intrinsics, world tracking, scene-reconstruction mesh, horizontal plane anchors | capture | `LiDARCaptureService` | plane anchor Y becomes the capture-time table plane when it arrives first (:428-443) |
| Vision `VNGenerateForegroundInstanceMaskRequest` | per-food pixel masks, carve silhouettes | `FoodMaskService` | iOS 17+; bbox fallback below |
| Vision `VNDetectBarcodesRequest` | GTIN | `LabelCameraController` | EAN-13/8, UPC-E |
| Gemini (`FoodIdentificationService`, hand-rolled client) | names, bboxes, flags, brand candidates | step 2 | prompt validation-pinned; sentinel key → mock foods |
| Gemini (`PortionEstimationService`, hand-rolled) | grams per item | step 6 | validation-pinned; sentinel → 120 g |
| Gemini via `GeminiClient` (`NutritionLabelService`, `PieceCountService`, `WebNutritionSearchService`, adjudication in `NutritionService`) | label reading, piece counts, grounded web nutrition, row adjudication | steps 2, 6, 9 | sentinel key → "not configured" / mocks |
| `FoodDensityDatabase.json` (54 curated entries + aliases) | density tier 1 | `DensityDatabaseService.lookup` | no head-noun requirement (§2.6) |
| `FAODensityDatabase.json` (622 FAO/INFOODS rows) | density tier 2 | `lookupFAO` | head noun required; filtered 0.1–1.4 at load |
| Aqua-Calc API | density tier 3 | `lookupFromAquaCalc` | head-noun gate on candidates |
| USDA FoodData Central `/foods/search`, `/food/{id}` | density tier 4 (cup/tbsp/tsp portions of generic rows), generic nutrition, Branded nutrition, GTIN lookup, product picker, suggestions | `DensityDatabaseService`, `NutritionService`, `BrandedFoodService` | Branded rows carry serving grams + household text but **no volume**, which is why density is not brand-aware except through a volume-type serving (F20) |
| Google-grounded Gemini web search | nutrition when the databases do not line up | `WebNutritionSearchService` | accepted only if Atwater-plausible |
| `CoFIDNutrition.json` (McCance & Widdowson 2021) | nutrition fallback | `NutritionService.lookupCoFID` | "weighed with" rows are whole-object basis |
| `SRRefuse.json` (1 943 SR-28 refuse fractions by fdcId) + 33-row keyword table | refuse | `RefuseAdjustment` | tier 1 keyed on the row actually used |
| Scanned Nutrition Facts panel | nutrition + serving for the scanned food | `NutritionLabelService` | per-100 ml and ml servings are taken at 1 g/ml with a warning; ml servings never derive a density |
| Kitchen scale (typed grams) | consumed total | `ConsumedViewModel.setBeforeWeight` / `setAfterWeight` | same plate both times |
| Validation workbooks under `validation_data/` (untracked) and the audit archives (untracked) | offline scoring | `scripts/audit_volume_bias.py` (tracked) | §1.4 step 13, §2.6 |

### 2.5 Validation-only and legacy code

These compile, some are unit-tested, none is reachable from the shipping UI.

- **`ResultsViewModel`** (ViewModels/ResultsViewModel.swift), the single-meal flow: `calculateWithWeight` (:97-242) and `calculateWithoutWeight` (:251-324). `HomeView` opens only `ConsumedFlowView`. It is the only caller of `PhotoOnlyFusion.allocate` (F23) and of the Bayesian optimizer, and the only place hidden-fat attribution exists (:195-217, `addedFatProfile` :87-95: mass the scale forces above V·ρ_prior is counted at 600 kcal/100 g). None of that runs in `ConsumedViewModel`, which has no Bayesian branch and no hidden-fat term.
- **`BayesianOptimizer.optimize`** (Algorithms/BayesianOptimizer.swift:28-152) — **dead on the shipping path.** Kept here because the README and older notes refer to it. MAP densities under a hard scale constraint, closed form by Lagrange multiplier (:54-66, :106, :113), with box constraints enforced by iteratively pinning the worst violator (:126-129) and a final proportional rescale (:132-139):

```
lambda = (sum_i V_i mu_i - W) / sum_i sigma_i^2 V_i^2 ;  rho_i = mu_i - lambda sigma_i^2 V_i ;  m_i = rho_i V_i
```

$$ \lambda = \frac{\sum_i V_i\mu_i - W}{\sum_i \sigma_i^2 V_i^2},\qquad \rho_i = \mu_i - \lambda\,\sigma_i^2 V_i,\qquad m_i = \rho_i V_i $$

  A single item takes the weight directly with its implied density clamped to the band (:35-52).
- **`ConsumedViewModel.volumeConsumedMasses`** (ViewModels/ConsumedViewModel.swift:1483-1493), the pre-fusion no-scale rule `max(0, V − V_after) × ρ`; called only from tests.
- **`.quick` and `.topSide`** `ScanQuality` cases, `ResultsView`, `WeightInputView` — retained for the validation corpus, not offered.
- **`scripts/simulate_photoonly_fusion.py`** — the offline reference implementation of the fusion whose output is the golden vectors in `PhotoOnlyFusionTests`. The script itself is untracked; the golden vectors are in the tracked test. Its per-session density constants (`SESSION_0731` and friends) equal *Predicted ÷ Volume* of the workbook rows and are not independent priors — the audit uses them only as a diagnostic column.
- **Validation workbooks** (`validation_data/*.xlsx`, `*.md` archives) are untracked. Under `validation_data/` git tracks only `071726_viznutrition_data.csv`; under `scripts/` it tracks the three `convert_*.py` converters and `audit_volume_bias.py`.

### 2.6 Known limitations

1. **No volume ground truth exists.** Every validation session weighed food; none measured volume. The only handle on the volume estimator is *implied density = actual grams ÷ estimated volume* compared with the prior the app used.
2. **The audit says the volume path is biased, and by how much (Table 2, as measured).** On the current-build workbook the credible-prior rows (n = 20 of 52 distinct, 13 items) have a geometric-mean ratio of 0.707 (per-item 0.776): V × ρ over-estimates mass by 41%; median |ratio − 1| is 0.46, 3 of 20 rows imply a physically impossible density. Medium (50–200 cm³) and large (≥ 200 cm³) items over-read (geo-mean 0.596 and 0.629); the three small (< 50 cm³) rows under-read (1.557, two of them impossible). Across all five sessions (n = 55 of 152) the geo-mean is 0.544, and the 07/17 top + side capture (0.324, n = 11) is far worse than the top + 45° captures. Gating the curated tier by head noun changes the verdict only slightly (0.746, n = 21). Every date × arm group with n ≥ 3 fails the [0.85, 1.15] band. **No estimator has been changed on the strength of this; the archives are the record, and the base-plane, slice-width and overhang mechanisms below are hypotheses to test with §2.7, not conclusions.**
3. **The audit's Table 1: the curated density tier collides on modifier words.** `DensityDatabaseService.match` has no head-noun requirement, so "Raw <anything not curated>" scores 1 on the token "raw" and takes `raw kiwi fruit` (0.97, the longest tied term). On the current-build workbook (Table 1 of `validation_data/audit_volume_bias_091826.md`) that was 27 of 52 distinct rows, 21 of them via "raw" (peach, cherries, blackberries, egg in shell, ginger root, …), and among the rest "Triple Cream Brie Wheel" → `ice cream` 0.62 and "Sesame Seed Hamburger Bun" → `burger patty` 1.08 — both measured rows of that archive. The same matcher, read straight from the curated aliases in `Resources/FoodDensityDatabase.json`, also sends any "Steamed X" that is not itself curated to `broccoli cooked` 0.62 via the alias "steamed broccoli" (it beats "steamed rice" on length) and any uncurated "Fried X" to `egg cooked` 1.03 via "fried egg"; those two are matcher behaviour, not rows of the audit (its "Fried Chicken Tender" went to `chicken breast cooked` 1.02, and "Steamed Edamame Beans" was a head-noun hit on `beans cooked` admitted to Table 2). The hit also silences the FAO tier. **Not fixed in this version** — a head-noun requirement on tier 1 changes weighted-plate splits and needs a validation replay first.
4. **Base-plane bias is a hypothesis, not a measurement.** The fusion's shared-bias term (F21), the local-support correction (F15) and the slab clamp (F16) all assume the dominant volume error is a too-low integration base adding footprint × offset. The audit cannot confirm the mechanism, only the magnitude; the candidate causes listed for the calibration protocol (plane band, slice width, overhang switch, bbox pad) are untested.
5. **CHBS is a no-op under the local-support correction.** `ConvexHullBySlices` slices from the cloud's own minimum Y, so re-running it from a raised base returns the identical value (MealAnalyzer.swift:497-500). Granular foods routed to the hull get no photo-only correction — though in both shipping modes the top + side estimator pre-empts the hull whenever it returns > 0.5 cm³.
6. **The height-map estimator replaces, it does not blend.** When the ellipsoid gate fires, the ellipsoid volume replaces the height map outright (HeightMapVolume.swift:75-76); likewise TopSide's overhang branch replaces the slice integral (F10). A wrong gate decision moves the volume by a factor, not a fraction.
7. **Before and after frames are fused independently.** The two fusions share nothing — not the bias, not the gate outcome — so the differencing in F26 can subtract a gated-good after mass from a gated-bad before mass. Mass-space differencing was chosen because base errors do not cancel between captures either; it does not make the difference well-conditioned.
8. **Serving anchoring is unvalidated.** The plan's acceptance target (no-scale bakery mean APE ≤ 20%, weighted ≤ 15% on the 25-plate Google-sheet dataset) has not been replayed on device. The piece count is an LLM estimate and only flagged, never rejected, when it disagrees with both other estimates by > 2.5×; with the portion call failed it is never flagged at all. Weighted plates with a counted label item no longer compute what either the 09/18 build or the previous build computed, so the 09/18 validation numbers do not measure them. A weighted plate with no counted label item computes exactly what the previous build did, and one with no branded/label item at all exactly what the 09/18 build did, so for those the baseline still holds.
9. **Anchoring coverage gaps.** Duplicate keys on a plate never anchor (one resolution cannot be split between copies); a key whose after-plate segments were only partly counted is treated as uncounted; ounce-only servings ("2 oz") derive no density; ml-declared servings derive no density by design; on a no-scale plate a serving learned on the results screen never re-anchors the grams (it only offers the stepper); on a weighted plate a countable one is counted and re-splits the plate, but a volume-type one never re-weights — ρ was frozen at compute, so the "rescan the plate to apply" badge stays. A weighted label item whose after scan failed is not held at all.
10. **Refuse under the uniform keyword policy** inherits fractions into prepared dishes ("banana bread" 0.64, "peanut butter" 0.68); six validation names disagree with the ground-truth column and are pinned by test rather than fixed.
11. **The two-fuse isolation costs one extra `fuse` per frame on anchored plates** and still lets the swapped item's own bias be computed on the swapped plate — which is what one wants, but it means a swapped item's `bias` can differ from its neighbours'.
12. **Mesh, height-map and CHBS estimators have no unit tests.**
13. **On a weighted plate a count error now moves the free foods gram for gram.** A held label row takes exactly its count, so every gram a miscount adds or drops comes out of, or goes to, the free rows (on the worked plate a 4-cookie count moves the apple 74.90 → 68.05 g and the granola 49.10 → 44.62 g). There is no tolerance at Σ_F vs the scale total: label grams 1 g over send every free row to 0 g, with the warning only on the label rows. Anything weighed that is not food — packaging on the plate at the first weigh-in and gone at the second — likewise lands entirely on the free rows. The mitigations are the over-total warning, the plausibility flag and the stepper. Two accepted edge cases: an all-label plate scaled *up* to the total can show consumed above its label served grams (leftover clamps at 0), and a plate whose only food is a label item ignores the count (C wins).
14. **A results-screen re-split refreshes only the rows.** It prints a new `[Split]` line (not for a slider move) and updates each row's `splitBranch`, but reprints no `[Mass]` or `[Plate]` line, and a row's `lowConfidence` and `anchor` keep their compute values; these are log-only. A results-screen count adds one Gemini call per frame on the stored photos and holds Save until it returns; its hang protection is `PieceCountService`'s own 15 s timeout.

### 2.7 Known-object calibration protocol

Purpose: attribute the audit's bias to a mechanism by scanning objects of known volume, where "implied density" is replaced by *estimated ÷ true volume*.

**Objects** (true volume in parentheses):

- A measuring cup filled to 100, 200 and 300 mL with water plus a few drops of milk (so the depth sensor returns from the surface, not the bottom) — 100 / 200 / 300 cm³.
- A 5 cm cube — 125 cm³.
- A 10 × 6 × 4 cm block — 240 cm³.
- A tennis ball — 144–162 cm³ (regulation diameter 6.54–6.86 cm; measure yours by displacement).

**Runs.** Each object on the bare table, then on the plate normally used; each in **both** shipping modes (Photo + Weight and Photo Only); each **three times**. Identify the object under a fixed name so the density prior is constant (the prior is irrelevant to the volume comparison but keeps `canonicalKey` stable). Declare the plate finished so the after scan is skipped.

**Record per run** from the device logs and the History row: `[Mass] … V <cm³> · pvol <cm³>` (the same two numbers as `ConsumedComponent.volumeBeforeCM3` and `diagnostics.volumeCM3PhotoOnly`, and as History's row and `priorLine`), and the `volumeDebug` fields: method, `base`, `top`, `oh`/`fill`/`asp`/`tall`, `pbase (+raise source)`, `slab`, `pvol`, and the point count.

**Interpretation.**

| Pattern in estimated ÷ true | Points at | Where to look |
|---|---|---|
| Constant multiplicative error across sizes and shapes (cube and block off by the same factor as the cup) | slice width or fill: the median-gap width recovery (F8, TopSideVolume.swift:118-123) or the fill clamp (F9) | `fill` and slab widths in the debug line; compare the block's two orientations |
| Error proportional to footprint area (block off by more cm³ than the cube, cup off by more at the same fill level) | base plane: the integration base sits below the true support | `base` vs the true table height; `pbase` raise and its source; the ±5 mm capture-time band (LiDARCaptureService.swift:316) |
| Small objects only (cube fine, tennis ball or 100 mL fine, but a 2–3 cm object wrong) | voxel / sample pitch: the 4 mm accumulation grid and the width-plus-gap term dominate at that scale | point count, `fill`, slab count "n/60 slices" |
| Tennis ball over-read with `oh N`, or under-read with `oh Y` | the overhang decision (F10) | `oh`, `fill`, `asp`, `tall` against the trigger thresholds |
| Bare-table right, plate wrong | the shed loop / plate detection (F5–F6) | "shed plate/junk at …" lines, `base` |
| Photo + Weight and Photo Only differ on the same object | the local-support correction (F15–F16) — only pvol changes between the two | `pbase`, `slab`, `pvol` vs `V` |

A ratio that is stable across the three repeats but wrong is a systematic error worth fixing at the source; one that swings between repeats is capture variance and belongs to the scan guidance.

### 2.8 Glossary

- **Anchor (serving anchor)** — a label serving used to set grams: `.pieces` (count × grams per piece) or `.density` (serving-derived ρ replaced the prior). `appliedAtCompute` says whether the row's grams actually used it — on a weighted plate, for `.pieces`, whether the split held the row at exactly its pieces (`labelFixed`), re-evaluated after every re-split.
- **anchorServing / serving** — the strict (winner-only, for mass) and permissive (any payload, for display) serving accessors on `FoodResolution`.
- **Bias (fusion)** — the plate-wide minimum of V − ℓ/ρ, a conservative estimate of phantom volume shared by every item on the support.
- **Branded row** — a USDA FoodData Central *Branded Foods* product with manufacturer label data, serving grams and household text ("Brand Database" in the UI).
- **Canonical key** — `canonicalKey(name)`: the curated density entry's name if one matches, else the lowercased food name; how before and after items are paired.
- **Carve (visual hull)** — dropping points that fall outside the foreground silhouette of a keyframe that sees them.
- **CHBS** — convex hull by slices, the base-free estimator for granular foods.
- **Clarity** — the label reader's own legibility verdict (`clear` / `partial` / `unclear`); only `unclear` prompts a retake.
- **Countable serving** — a household serving in whole discrete pieces with no non-metric count inside its parenthetical.
- **Edible fraction (η)** — 1 − refuse; 1.0 for edible-basis (Brand Database, Nutrition Label) profiles.
- **Finished (item / plate)** — the item is absent from the after scan or the plate was declared eaten; decides whether the refuse discount hits consumed grams, and pins served to consumed.
- **Free row** — on a weighted plate, any row not held by a label count or the slider: it shares the remainder R by the standard split, run on the free rows alone.
- **Fusion** — `PhotoOnlyFusion.fuse`: inverse-variance blend in log space of V′ρ and the LLM grams, with a trust gate and a plausibility check.
- **Gate (fusion)** — 0.6 ≤ V′ρ/ℓ ≤ 1.6; outside it the geometry's σ is widened to 0.60.
- **H2 hybrid split** — the weighted-mode split that lets fused masses (geometry × LLM) set the ratios while the scale sets the total; in `ConsumedViewModel` the fused masses feed the *proportional* path and the *leftovers hybrid* path splits by ΔV·ρ. On a plate with label rows it runs over the free rows only, on what the label rows leave.
- **Head noun** — the last non-state, non-modifier token of a food name ("grape TOMATO"); required by the FAO, Aqua-Calc, USDA and nutrition matchers, not by the curated density tier.
- **Isolation (two-fuse)** — fusing a frame twice so a density swap on one item cannot move the others.
- **Label row (held row)** — on a weighted plate, a row whose countable label serving has a known pieces-eaten count (`labelPin`): its grams are fixed at pieces × grams per piece, and are rescaled only when every row is a label row or the label grams exceed the scale total.
- **Last-write-wins** — the most recent of brand pick / suggestion / scan sets the nutrition; losers stay carried.
- **Local support** — the plate/table height measured beside an item from a ring of scene points; raise-only.
- **LOW / VOL!** — fusion debug flags: gate failed / volume physically too small for the portion at any plausible density.
- **Mixed-plate criterion** — on a weighted plate the free rows keep their mutual ratios and share C − ΣU − Σ_F, so a label row moves them only through that remainder; on a no-scale plate an anchored item moves the others not at all.
- **pvol** — the photo-only counterfactual volume (local support + slab clamp), read by no-scale paths and by every fusion.
- **Re-split** — re-running `weightedSplit` on a weighted plate's frozen inputs (`WeightedPlateContext`) after a results-screen scan, stepper or slider move; the headline stays C.
- **Refuse** — the inedible fraction of the whole object as purchased (USDA SR-28), keyed on the nutrition row actually used.
- **Remainder (R)** — C − ΣU − Σ_F, what the slider and label rows leave of the scale total for the free rows; negative on an over-total plate.
- **Sentinel key** — the placeholder Gemini key that makes every Gemini service return its deterministic mock (120 g portions, the serving count for pieces).
- **Shed** — cutting a flat table/plate strip off the bottom of a segment, accepted only if the footprint shrinks ≥ 15%.
- **Slab clamp** — the physical bound on how much volume a base raise can remove: footprint × raise × 1.2.
- **Tenths grid** — every macro value rounded to 0.1 at construction and after every sum.
- **Volume-declared serving** — a label serving whose metric size was printed in ml; taken at 1 g/ml for grams, never used to derive a density.
