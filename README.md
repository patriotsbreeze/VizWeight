# VizNutrition3

An iOS app that estimates the calories and macros of a meal by **3D-scanning it with the iPhone's LiDAR sensor**. It measures each food's volume from a guided depth scan, identifies the foods with a vision model, converts volume → mass with a food-density database fused with an LLM portion estimate (optionally anchored by a kitchen-scale weight), and looks up nutrition from USDA/CoFID data with inedible-part (refuse) correction.

Validated against per-food gram-scale ground truth across four sessions (see [Validation](#validation-results)): the scale-anchored hybrid mode measures ~13% mean gram error and ~11% mean plate-calorie error; the no-scale photo-only mode beats a commercial photo-calorie app on both grams and calories.

## Requirements

- **iPhone with LiDAR** — iPhone 12 Pro or later Pro/Pro Max model (LiDAR is mandatory; the simulator only offers a mock-capture placeholder).
- iOS 17.0+
- Xcode 16+ (Swift 5.9)
- A free [Google AI Studio](https://aistudio.google.com/) API key (Gemini, for food identification) and a free [USDA FoodData Central](https://fdc.nal.usda.gov/api-key-signup.html) API key (nutrition lookup).

## Setup

1. **Clone the repo** and open `VizNutrition3.xcodeproj` in Xcode. The checked-in project file is the source of truth.

   > ⚠️ Do **not** run `xcodegen generate`. `project.yml` only describes the app target; regenerating the project drops the hand-maintained `VizNutrition3Tests` target from the project file.

2. **Create the API config.** The file `VizNutrition3/Config/APIConfig.swift` is gitignored (it holds secrets) and must be created by hand:

   ```swift
   import Foundation

   enum FoodIDProvider {
       case gemini
       case claudeSonnet
   }

   enum APIConfig {
       static let geminiAPIKey = "YOUR_GEMINI_API_KEY"
       static let anthropicAPIKey = "YOUR_ANTHROPIC_API_KEY"   // optional fallback
       static let usdaAPIKey = "YOUR_USDA_API_KEY"

       static let primaryFoodIDProvider: FoodIDProvider = .gemini

       static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.6-flash:generateContent"
       static let anthropicBaseURL = "https://api.anthropic.com/v1/messages"
       static let anthropicModel = "claude-sonnet-5"
       static let usdaBaseURL = "https://api.nal.usda.gov/fdc/v1"

       // Aqua-Calc Foods (RapidAPI) — optional measured-density tier.
       static let aquaCalcHost = "aqua-calc-foods.p.rapidapi.com"
       static let aquaCalcKey = "YOUR_RAPIDAPI_KEY"             // optional
       static let aquaCalcBaseURL = "https://aqua-calc-foods.p.rapidapi.com"
   }
   ```

   Only the Gemini and USDA keys are needed in practice. With a placeholder Gemini key the app falls back to a mock food list (useful for UI work); without USDA the app falls back to the bundled CoFID nutrition database. Keys are compiled into the binary — fine for a personal dev build, but rotate them and proxy the calls server-side before ever distributing the app.

3. **Set your signing team** in the target's Signing & Capabilities tab (`CODE_SIGN_STYLE` is Automatic, team is blank by default).

4. **Build & run on a LiDAR iPhone.** Grant camera access when prompted.

### Running tests

```bash
xcodebuild test -project VizNutrition3.xcodeproj -scheme VizNutrition3 \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

All tests are pure geometry/logic and run on the simulator. If the simulator refuses to launch the app with a "Security policy issue" / `RequestDenied`, the CLI build came out unsigned (no matching signing identity for the project's team) — append `CODE_SIGN_IDENTITY=-` to the command for an ad-hoc signature, and wipe `~/Library/Developer/Xcode/DerivedData/VizNutrition3-*` first if an older unsigned product lingers.

## Using the app

The Home tab has two dropdown sections. Every flow includes a **food-confirmation step** — always check the identified names, since a misidentified food is the single largest error source.

### Scan a Meal (one plate, as served)

| Mode | Capture | Weight | Measured accuracy (validation) |
|---|---|---|---|
| **Quick Scan** | One-pass scan | Scale weigh-in | Good |
| **Top + Side** | Guided: straight down, then side view | Scale weigh-in | ~30% grams |
| **Top + 45°** | Guided: straight down, then 45° tilt | Scale weigh-in | **~13% grams / ~11% plate kcal** (H2 hybrid) |
| **Photo Only (No Scale)** | Guided: straight down, then 45° tilt | None | ~21–26% grams — beats SnapCalorie on grams *and* kcal |

Flow: scan → confirm foods → (enter scale weight in grams, unless Photo Only) → results. For guided modes the capture button unlocks only after the "Top" and "Side"/"45°" status pills both latch and depth coverage is sufficient — follow the on-screen prompts.

Tips for a good scan:
- Put the plate on an uncluttered table; the app needs to lock the table plane ("Table: Locked" pill).
- Keep the phone 20–60 cm from the food (depth is clipped at 0.8 m).
- Sweep smoothly; the point cloud accumulates across the whole motion.
- With a scale: tare the plate, weigh the food, enter grams (or dictate). The weight is a hard constraint: the plate total is exact and only the per-food split is estimated (see the H2 hybrid split below). Hidden-fat detection (absorbed oil/dressing showing up as density above the food's prior) runs when the split comes from the Bayesian fallback.

### Track Consumed (Before/After)

Same four modes, run **twice** — scan the full plate before eating, then the leftovers after. Consumed = before − after.

- **Weighed modes** (Quick, Top + Side, Top + 45°): weigh the plate+food before and after with the same plate — the plate weight cancels, so consumed mass is exact. Per-food attribution splits that total by the fused per-item masses (H2) when leftovers can't be matched per food, or by the before/after volume change per item when they can.
- **Photo Only**: no weigh-ins; each scan's per-food masses come from the geometry × LLM-portion fusion, and consumed = before − after in mass space. A food missing from the after scan counts as fully eaten. Zero friction.

Results show consumed calories/macros, plus served and leftover breakdowns. Save the meal to log it in Today/History.

## How it works (pipeline)

1. **Capture** — ARKit LiDAR depth frames fuse into a world-registered point cloud (4 mm voxel grid); top/secondary keyframes are saved for visual-hull carving.
2. **Identify** — Gemini names each food with a bounding box, a granularity flag, and an `inedible_parts` flag (pit/peel/shell/bone present); the user confirms/corrects.
3. **Segment** — Vision subject-lift masks + visual-hull carving isolate each food's points; the table/plate plane is detected and removed, with geometric guards against shaving the food itself.
4. **Volume** — per-food estimator: `TopSideVolume` elliptical-slice integration (guided modes), mesh integration, convex-hull-by-slices (granular foods), or height-map fallback. A photo-only counterfactual volume re-integrates from each item's own support surface, bounded by the physical "slab clamp" (raising the base by *h* can remove at most footprint × *h*).
5. **Mass** — two independent estimates per item: geometry (volume × density prior) and a Gemini **portion estimate** (grams from the photo, inedible parts included). `PhotoOnlyFusion` blends them by inverse variance in log space, with a trust gate (estimate ratio 0.6–1.6) and a physical plausibility check (portion ÷ volume must not exceed the food's density-band ceiling).
   - **With a scale (H2 hybrid)**: the fused masses set the *split*; the scale sets the *total* (`PhotoOnlyFusion.allocate`). Falls back to Bayesian reconciliation (`BayesianOptimizer`, hard Σρ·V = W constraint) when no LLM signal is available.
   - **Without a scale**: the fused masses are the result.
6. **Nutrition** — USDA FoodData Central search with head-noun/preparation-aware ranking, a Gemini **row adjudication** step for hard cases (regional dishes; the model may also veto all candidates), CoFID (McCance & Widdowson 2021) fallback, and a hardcoded last resort.
7. **Refuse adjustment** — when the plate holds inedible parts, macros are computed on edible mass only (USDA SR-28 refuse fractions: egg shell 12%, avocado skin+seed 26%, bone-in rack 26%, …). Displayed grams stay whole-object — that's what the scale sees.

Bundled data: `FoodDensityDatabase.json` (curated), `FAODensityDatabase.json` (FAO/INFOODS measured densities), `CoFIDNutrition.json`. Regeneration scripts are in `scripts/` with raw sources under `datasets/` (gitignored).

Every mathematical component (volume estimators, optimizer, fusion, allocator, nutrition matcher, refuse) is a pure function with unit tests. The fusion/allocation constants are pinned to golden vectors generated by the offline reference implementation `scripts/simulate_photoonly_fusion.py`, which also replays the validation sessions as hard acceptance gates — never edit the Swift constants without regenerating both together.

## Validation results

Protocol: every food weighed individually on a gram scale before plating; the same plate measured with each app mode and with SnapCalorie (commercial baseline). Grams scored per food vs the scale; calories per plate vs Σ actual grams × (1 − SR-28 refuse) × hand-verified USDA rows. Raw data, extracted CSVs, and analysis workbooks live in `validation_data/` (the `h2_080726_combined_*` workbook is the current canonical summary).

Head-to-head on the two new-code sessions (07/31 + 08/07, 12 plates, identical foods per mode — mean absolute % error):

| Mode | grams | within ±25% | plate kcal |
|---|---|---|---|
| **Top + 45° with scale (H2 hybrid)** | **12.7%** | **93%** | **10.8%** |
| Top + 45° with scale (Bayesian split) | 18.5% | 75% | 18.6% |
| Top + 45° photo-only | 23.4% | 61% | 25.9% |
| SnapCalorie | 36.9% | 39% | 36.6% |

H2-hybrid numbers are an offline replay of the shipped algorithm from recorded session outputs; the next live session is its first fresh-capture test. Known limits: identification wording is the largest uncontrolled error source (a "raw white egg" naming draw once matched the egg-*white* nutrition row), and contested reference rows (bone-in lamb: lean-only vs lean+fat) move plate-calorie scores ±3 pts regardless of the app.

## Project layout

```
VizNutrition3/
├── App/            Entry point, tabs, app state
├── Models/         PointCloud, ScanQuality (capture modes), nutrition types
├── Services/       LiDAR capture, food ID + portion estimation (Gemini),
│                   masks (Vision), density DB, nutrition (USDA/CoFID),
│                   FoodMatchService (LLM row adjudication), MealAnalyzer
├── Algorithms/     TopSideVolume, MeshVolume, ConvexHullBySlices,
│                   HeightMapVolume, BayesianOptimizer,
│                   PhotoOnlyFusion (+ H2 allocate), RefuseAdjustment
├── ViewModels/     Results, Consumed, Scan, History
├── Views/          Home, Scanning, Results, Consumed, History, Input
└── Resources/      Bundled density/nutrition datasets, Metal shaders
VizNutrition3Tests/ Unit tests — 151, incl. golden-vector pins for fusion/allocation
scripts/            Data regeneration + simulate_photoonly_fusion.py (reference
                    implementation & validation replay gates)
validation_data/    Ground-truth sessions: raw PDFs, per-date CSVs, workbooks
```
