# VizNutrition3

An iOS app that estimates the calories and macros of a meal by **3D-scanning it with the iPhone's LiDAR sensor**. It measures each food's volume from a guided depth scan, identifies the foods with a vision model, converts volume → mass with a food-density database fused with an LLM portion estimate (optionally anchored by a kitchen-scale weight), and looks up nutrition from USDA/CoFID data with inedible-part (refuse) correction.

Validated against per-food gram-scale ground truth across five weighed sessions (see [Validation](#validation-results)). On the three sessions scored against the current build (17 plates, 40 foods per arm), the scale-anchored mode measures a **median 11.3% per-food gram error and 7.8% per-plate calorie error**; the no-scale photo-only mode **beats a commercial photo-calorie app on grams** (20.0% vs 29.0%, p = 0.009) but **not on plate calories**, where the two are statistically indistinguishable.

## Requirements

- **iPhone with LiDAR** — iPhone 12 Pro or later Pro/Pro Max model. LiDAR is mandatory: `Info.plist` declares `UIRequiredDeviceCapabilities = [arkit, lidar]`, so the app will not install on a non-LiDAR device. The simulator offers only a mock-capture placeholder.
- iOS 17.0+
- Xcode 16+ (Swift 5.9; developed against Xcode 26.x)
- A free [Google AI Studio](https://aistudio.google.com/) API key (Gemini — food identification, portion estimation, and USDA row adjudication) and a free [USDA FoodData Central](https://fdc.nal.usda.gov/api-key-signup.html) API key (nutrition lookup).

## Setup

1. **Clone the repo** and open `VizNutrition3.xcodeproj` in Xcode. The checked-in project file is the source of truth.

   > ⚠️ Do **not** run `xcodegen generate`. `project.yml` only describes the app target; regenerating the project drops the hand-maintained `VizNutrition3Tests` target from the project file.

2. **Create the API config.** The file `VizNutrition3/Config/APIConfig.swift` is gitignored (it holds secrets) and must be created by hand. These are exactly the fields the code reads:

   ```swift
   import Foundation

   enum APIConfig {
       // The literal "YOUR_GEMINI_KEY_HERE" is a sentinel: leaving it verbatim
       // makes the app use a mock food list / mock portion estimates and skip
       // LLM row adjudication. Any other placeholder string fires real requests.
       static let geminiAPIKey = "YOUR_GEMINI_KEY_HERE"
       static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.6-flash:generateContent"

       static let usdaAPIKey = "YOUR_USDA_API_KEY"
       static let usdaBaseURL = "https://api.nal.usda.gov/fdc/v1"

       // Aqua-Calc Foods (RapidAPI) — optional measured-density tier.
       static let aquaCalcHost = "aqua-calc-foods.p.rapidapi.com"
       static let aquaCalcKey = "YOUR_RAPIDAPI_KEY"             // optional
       static let aquaCalcBaseURL = "https://aqua-calc-foods.p.rapidapi.com"
   }
   ```

   With the Gemini key left at the `YOUR_GEMINI_KEY_HERE` sentinel the app falls back to a mock food list and mock portion estimates (useful for UI work); without USDA it falls back to the bundled CoFID nutrition database. Keys are compiled into the binary — fine for a personal dev build, but rotate them and proxy the calls server-side before ever distributing the app.

   There is no Anthropic/Claude fallback wired up. If your local `APIConfig.swift` still declares `FoodIDProvider`, `anthropicAPIKey`, `anthropicBaseURL`, `anthropicModel` or `primaryFoodIDProvider`, they are dead — nothing in the app references them.

3. **Set your signing team.** `CODE_SIGN_STYLE` is `Automatic`, but `project.pbxproj` hardcodes `DEVELOPMENT_TEAM = 6W86YZ8F9A` in both build configurations. Replace it with your own team in the target's Signing & Capabilities tab, or a fresh clone builds against someone else's team ID — which is the usual cause of the launch failure described below.

4. **Build & run on a LiDAR iPhone.** Grant camera access when prompted.

### Running tests

```bash
xcodebuild test -project VizNutrition3.xcodeproj -scheme VizNutrition3 -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

The tests exercise pure geometry/logic only — no networking, no ARKit, no UI — but the bundle is **not** a standalone logic bundle: it sets `TEST_HOST`/`BUNDLE_LOADER` against `VizNutrition3.app`, so the simulator has to launch the host app for the suite to run. It also does `@testable import VizNutrition3`, so a missing `APIConfig.swift` fails the test build too.

If the simulator refuses to launch the app with a "Security policy issue" / `RequestDenied`, the CLI build came out unsigned (no matching signing identity for the project's team) — append `CODE_SIGN_IDENTITY=-` to the command for an ad-hoc signature, and wipe `~/Library/Developer/Xcode/DerivedData/VizNutrition3-*` first if an older unsigned product lingers.

## Using the app

The Home tab offers **two modes**, both of which run the before/after "Track Consumed" flow. Every flow includes a **food-confirmation step** — always check the identified names, since a misidentified food is the single largest error source.

| Mode | Capture | Weight |
|---|---|---|
| **Photo + Weight** (`.topOblique`) | Guided: straight down, then 45° tilt — twice | Scale weigh-in before and after |
| **Photo Only (No Scale)** (`.photoOnly`) | Guided: straight down, then 45° tilt — twice | None |

Flow: scan before → confirm foods → (weigh) → scan after → confirm foods → (weigh) → results → save. At the "after" step there is an **"I ate everything"** button that skips the leftovers scan; weighed modes still take the empty-plate weigh-in, since the scale difference needs it.

- **Photo + Weight**: weigh the plate+food before and after with the same plate — the plate weight cancels, so consumed mass is exact. Per-food attribution splits that total by the before/after volume change per item when leftovers match up, and by the fused per-item masses (H2) when they don't.
- **Photo Only**: no weigh-ins; each scan's per-food masses come from the geometry × LLM-portion fusion, and consumed = before − after in mass space. A food missing from the after scan counts as fully eaten. Zero friction.

Results show consumed calories/macros, plus served and leftover breakdowns. Save the meal to log it in Today/History.

**Capture mechanics.** Both shipping modes use an explicit two-tap capture. The button unlocks for step 1 once the table plane is locked ("Table: Locked" pill) and the phone is pitched steeply enough (pose gate only — coverage keeps accumulating while you find the angle); step 2 unlocks once you have tilted back toward 45° *and* accumulated enough depth. A live tilt readout shows the current pitch in degrees and which way to tilt; it is driven by the same bands that gate the button, so "angle good" never disagrees with the capture button.

Tips for a good scan:
- Put the plate on an uncluttered table; the app needs to lock the table plane.
- Keep the phone 20–60 cm from the food (depth is clipped to 5–80 cm).
- Sweep smoothly; the point cloud accumulates across the whole motion.
- Leave a few cm of bare table visible around each item — the photo-only correction measures each item's true support height from a ring of scene points just outside its footprint.
- With a scale: tare the plate, weigh the plate+food, and type the grams. The weight is a hard constraint: the plate total is exact and only the per-food split is estimated (see the H2 hybrid split below). Hidden-fat detection (absorbed oil/dressing showing up as density above the food's prior) runs only when the split comes from the Bayesian fallback.

> The single-meal ("scan one plate as served") UI — `ResultsView`, `WeightInputView`, `ResultsViewModel` — still compiles and is still where `calculateWithWeight` / `calculateWithoutWeight` live, but **no code path presents it**; `HomeView` only opens `ConsumedFlowView`. The equivalent math for the shipping flow lives in `ConsumedViewModel.compute()`. Likewise `.quick` and `.topSide` remain as `ScanQuality` cases for the validation corpus but are not offered in the UI. Voice/dictated weight entry has been removed.

## How it works (pipeline)

1. **Capture** — ARKit LiDAR depth frames fuse into a world-registered point cloud (4 mm voxel grid, 300k point cap, depth clipped 5–80 cm, frames only accumulated while tracking is `.normal`); top and 45° keyframes are saved for visual-hull carving.
2. **Identify** — Gemini names each food with a bounding box, a granularity flag, and an `inedible_parts` flag (pit/peel/shell/bone present); the user confirms/corrects.
3. **Segment** — Vision subject-lift masks + visual-hull carving isolate each food's points; the table plane is detected as a Y-histogram mode restricted to within 40 cm of the top of the scene, and per-item plate/junk sheets are shed iteratively with geometric guards (a cut is only kept if the footprint shrinks ≥15% and enough points survive, and shedding may never cut more than 22 mm above the item's original base).
4. **Volume** — per-food estimator: `TopSideVolume` elliptical-slice integration (the shipping modes), mesh integration, convex-hull-by-slices (granular foods), or height-map fallback. A photo-only counterfactual volume re-integrates from each item's own support surface, bounded by the physical "slab clamp" (raising the base by *h* can remove at most footprint × *h*). It is computed in **every** mode, so a weighted validation scan carries both the scale ground truth and the photo-only counterfactual for the same item.
5. **Mass** — two independent estimates per item: geometry (volume × density prior) and a Gemini **portion estimate** (grams from the photo, inedible parts included). `PhotoOnlyFusion` blends them by inverse variance in log space, with a shared base-plane bias term, a trust gate (estimate ratio 0.6–1.6) and a physical plausibility check (portion ÷ volume must not exceed the food's density-band ceiling).
   - **With a scale (H2 hybrid)**: the fused masses set the *split*; the scale sets the *total* (`PhotoOnlyFusion.allocate`). Falls back to Bayesian reconciliation (`BayesianOptimizer`, hard Σρ·V = W constraint) when no LLM signal is available.
   - **Without a scale**: the fused masses are the result.
6. **Nutrition** — USDA FoodData Central search with head-noun/preparation-aware ranking, a Gemini **row adjudication** step for hard cases (regional dishes; the model may also veto all candidates, which discards the deterministic pick too), CoFID (McCance & Widdowson 2021) fallback, and a hardcoded flagged-estimate last resort.
7. **Refuse adjustment** — when the plate holds inedible parts, macros are computed on edible mass only (USDA SR-28 refuse fractions: egg shell 12%, avocado skin+seed 26%, bone-in rack 26%, …). Displayed grams stay whole-object — that's what the scale sees.

Bundled data: `FoodDensityDatabase.json` (curated), `FAODensityDatabase.json` (FAO/INFOODS measured densities), `CoFIDNutrition.json`. Regeneration scripts are in `scripts/` with raw sources under `datasets/` (gitignored).

`BayesianOptimizer`, `PhotoOnlyFusion` (fusion + H2 allocation), `TopSideVolume`, `RefuseAdjustment`, the local support-base detector, the slab clamp, and the USDA/CoFID matcher are pure functions with unit tests. The fusion/allocation constants are pinned to golden vectors generated by the offline reference implementation `scripts/simulate_photoonly_fusion.py`, which also replays validation sessions as hard acceptance gates — never edit the Swift constants without regenerating both together. `MeshVolume`, `HeightMapVolume` and `ConvexHullBySlices` currently have **no** tests.

## Validation results

Protocol: every food weighed individually on a gram scale before plating; the same plate measured with each app mode and with SnapCalorie (commercial baseline). Grams scored per food vs the scale; calories per plate vs Σ actual grams × (1 − SR-28 refuse) × hand-verified USDA rows. Raw data, extracted CSVs, and analysis workbooks live in `validation_data/`.

Current canonical workbooks (all dated 08/21):

| Workbook | Question it answers |
|---|---|
| `082126_newest_build_viznutrition_data.xlsx` | **End-to-end product accuracy** — every session rescored on the current build. Quote this one. |
| `082126_combined_viznutrition_data.xlsx` | As-run: each session scored on the build it actually ran. |
| `082126_same_foodcodes_viznutrition_data.xlsx` | Portion estimation in isolation, with nutrition-row choice held fixed. |
| `082126_ALL_paired_tests_mean_median_P10_P90_sign.xlsx` | Paired significance tests over all three of the above. |

Every cell below is **median (P10, P90) of the absolute percentage error** — the 10th-to-90th span is an 80% interval on the *errors*, not a confidence interval on the median. The mean was dropped because plates with sub-gram actuals (one plate has 0.385 g of carbohydrate) let a single row dominate it.

Newest-build scoring, 07/31 + 08/07 + 08/14, 17 plates / 40 foods per arm:

| Mode | grams (per food) | within ±25% | plate calories |
|---|---|---|---|
| **Photo + Weight (H2 hybrid)** | **11.3% (3.6%, 27.6%)** | **87.5%** | **7.8% (3.6%, 16.7%)** |
| Photo Only (no scale) | 20.0% (8.5%, 43.9%) | 62.5% | 26.5% (8.3%, 46.6%) |
| SnapCalorie | 29.0% (10.7%, 68.4%) | 42.5% | 18.3% (4.8%, 73.6%) |

Paired significance (two-sided paired-swap permutation over meals, plus an exact sign test on wins/losses):

| Comparison | median p | wins/losses/ties | sign p |
|---|---|---|---|
| Grams: Photo + Weight vs SnapCalorie | 0.0002 | 32 / 6 / 2 | < 0.001 |
| Grams: Photo Only vs SnapCalorie | 0.0094 | 32 / 8 / 0 | 0.0002 |
| Grams: Photo + Weight vs Photo Only | 0.0108 | 27 / 10 / 3 | 0.0076 |
| Calories: Photo + Weight vs SnapCalorie | 0.0042 | 12 / 5 / 0 | 0.14 |
| Calories: Photo + Weight vs Photo Only | 0.0043 | 15 / 2 / 0 | 0.0023 |
| Calories: Photo Only vs SnapCalorie | 0.29 | 9 / 8 / 0 | 1.00 |

Read plainly: **both app modes beat SnapCalorie on per-food grams, significantly.** On plate calories the scale-anchored mode is clearly ahead of photo-only, and ahead of SnapCalorie on the permutation test but not on the sign test (n = 17); **photo-only and SnapCalorie are indistinguishable on plate calories.**

Do not quote the fat column from these workbooks. 5 of the 17 plates have under 1 g of actual fat and 12 of the 51 fat rows sit at exactly −100% because the app reports whole grams and read 0 g, so the fat median measures how often a method zeroes out a sub-gram plate rather than portion accuracy.

Other known limits:
- Identification wording is the largest uncontrolled error source (a "raw white egg" naming draw once matched the egg-*white* nutrition row, 45 vs 143 kcal/100 g).
- Contested reference rows move plate-calorie scores regardless of the app: bone-in lamb scored lean-only (~232 kcal/100 g) vs lean+fat (341) is a ~316 kcal swing on one rack; the 08/14 avocado ground truth is disputed (stated 258.6 g, two independent tare reconciliations imply ~210 g); brie's serving size was assumed 1 oz = 28 g, worth ±6.7% on every brie value.
- 07/31 and 08/07 results in the newest-build workbook are an **offline replay** of the current algorithm from recorded session outputs; only 08/14 was captured live on it.
- `overleaf_paper/` is still built against the July-only workbook (pre-fix code) and its numbers do not match anything above. `scripts/simulate_photoonly_fusion.py` also defaults to that same July workbook, and it substitutes SnapCalorie per-item grams as a proxy for the Gemini portion estimate — the LLM leg of the fusion has never been validated offline against real LLM output.

## Known gaps

- The photo-only support-base correction is a **no-op for every food routed to `ConvexHullBySlices`**: that estimator integrates from the cloud's own floor and takes no base plane, so the corrected and uncorrected volumes are identical and the slab clamp collapses to the identity. `chbs` covers granular foods and everything with a density prior below 0.6 g/cm³ — rice, grains, leafy salad.
- `FoodComponentResult.volumeCM3PhotoOnly` is documented as "0 when no correction was computed", but volumes are floored to 0.1 cm³ upstream, so the `> 0 ? … : …` fallbacks around it are unreachable.
- `HeightMapVolume`'s header comment says the ellipsoid fit is used as a *floor* ("we take the larger of the two estimates"); the code hard-replaces the height-map value when the shape gates pass.
- Only `FoodMatchService` sets a request timeout (12 s). Every other network call uses `URLSession.shared`'s 60 s default, and the two Gemini services retry once, so a hung identify call can block a scan for roughly two minutes.
- `NutritionService` caches per process and has no retry, so one transient USDA 5xx pins a CoFID row or a flagged estimate for the rest of the session.
- No CI. `DensityLookupTests.testAllCasesCoverFourModes` still asserts four `ScanQuality` cases, and nothing tests the list of modes actually offered.
- `AppIcon.appiconset` declares a 1024×1024 slot with no image file — the app ships without an icon.

## Project layout

```
VizNutrition3/
├── App/            Entry point, tabs, color tokens (AppState itself is unused)
├── Models/         PointCloud, ScanQuality (capture modes + guidance copy),
│                   MealEntry/FoodComponent (SwiftData), nutrition types
├── Services/       LiDAR capture, food ID + portion estimation (Gemini),
│                   masks (Vision), density DB, nutrition (USDA/CoFID),
│                   FoodMatchService (LLM row adjudication), MealAnalyzer
├── Algorithms/     TopSideVolume, MeshVolume, ConvexHullBySlices,
│                   HeightMapVolume, BayesianOptimizer,
│                   PhotoOnlyFusion (+ H2 allocate), RefuseAdjustment
├── ViewModels/     Consumed (live), Scan, History; Results (orphaned)
├── Views/          Home, Scanning, Consumed, History; Results/Input (orphaned)
└── Resources/      Bundled density/nutrition datasets, Metal shaders
VizNutrition3Tests/ Unit tests — 158, incl. golden-vector pins for fusion/allocation
scripts/            Data regeneration, workbook builders, paired significance
                    tests, and simulate_photoonly_fusion.py (reference
                    implementation & validation replay gates)
validation_data/    Ground-truth sessions: raw PDFs, per-date CSVs, workbooks
```
