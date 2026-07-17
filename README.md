# VizNutrition3

An iOS app that estimates the calories and macros of a meal by **3D-scanning it with the iPhone's LiDAR sensor**. It measures each food's volume from a guided depth scan, identifies the foods with a vision model, converts volume → mass with a food-density database (optionally anchored by a kitchen-scale weight), and looks up nutrition from USDA/CoFID data.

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

       static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash:generateContent"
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

All tests are pure geometry/logic and run on the simulator. If the simulator refuses to launch the app with a "Security policy issue", wipe `~/Library/Developer/Xcode/DerivedData/VizNutrition3-*` and retry.

## Using the app

The Home tab has two dropdown sections. Every flow includes a **food-confirmation step** — always check the identified names, since a misidentified food is the single largest error source.

### Scan a Meal (one plate, as served)

| Mode | Capture | Weight | Accuracy |
|---|---|---|---|
| **Quick Scan** | One-pass scan | Scale weigh-in | Good |
| **Top + Side** | Guided: straight down, then side view | Scale weigh-in | Best |
| **Top + 45°** | Guided: straight down, then 45° tilt | Scale weigh-in | Near-best |
| **Photo Only (No Scale)** | Guided: straight down, then 45° tilt | None | Lowest |

Flow: scan → confirm foods → (enter scale weight in grams, unless Photo Only) → results. For guided modes the capture button unlocks only after the "Top" and "Side"/"45°" status pills both latch and depth coverage is sufficient — follow the on-screen prompts.

Tips for a good scan:
- Put the plate on an uncluttered table; the app needs to lock the table plane ("Table: Locked" pill).
- Keep the phone 20–60 cm from the food (depth is clipped at 0.8 m).
- Sweep smoothly; the point cloud accumulates across the whole motion.
- With a scale: tare the plate, weigh the food, enter grams (or dictate). The weight is a hard constraint that greatly improves mass accuracy and enables hidden-fat detection (absorbed oil/dressing shows up as density above the food's prior).

### Track Consumed (Before/After)

Same four modes, run **twice** — scan the full plate before eating, then the leftovers after. Consumed = before − after.

- **Weighed modes** (Quick, Top + Side, Top + 45°): weigh the plate+food before and after with the same plate — the plate weight cancels, so consumed mass is exact. Per-food attribution uses the before/after volume change per item.
- **Photo Only**: no weigh-ins; consumed mass per food = (volume before − volume after) × typical density. A food missing from the after scan counts as fully eaten. Least accurate, zero friction.

Results show consumed calories/macros, plus served and leftover breakdowns. Save the meal to log it in Today/History.

## How it works (pipeline)

1. **Capture** — ARKit LiDAR depth frames fuse into a world-registered point cloud (4 mm voxel grid); top/secondary keyframes are saved for visual-hull carving.
2. **Identify** — Gemini names each food with a bounding box; the user confirms/corrects.
3. **Segment** — Vision subject-lift masks + visual-hull carving isolate each food's points; the table/plate plane is detected and removed.
4. **Volume** — per-food estimator: `TopSideVolume` elliptical-slice integration (guided modes), mesh integration, convex-hull-by-slices (granular foods), or height-map fallback.
5. **Mass** — with a scale: Bayesian reconciliation (`BayesianOptimizer`) distributes the weighed total across foods using density priors as a soft constraint. Without: mass = density prior × volume.
6. **Nutrition** — USDA FoodData Central, falling back to the bundled CoFID (McCance & Widdowson 2021) database.

Bundled data: `FoodDensityDatabase.json` (curated), `FAODensityDatabase.json` (FAO/INFOODS measured densities), `CoFIDNutrition.json`. Regeneration scripts are in `scripts/` with raw sources under `datasets/` (gitignored).

## Project layout

```
VizNutrition3/
├── App/            Entry point, tabs, app state
├── Models/         PointCloud, ScanQuality (capture modes), nutrition types
├── Services/       LiDAR capture, food ID (Gemini), masks (Vision),
│                   density DB, nutrition (USDA/CoFID), MealAnalyzer
├── Algorithms/     TopSideVolume, MeshVolume, ConvexHullBySlices,
│                   HeightMapVolume, BayesianOptimizer
├── ViewModels/     Results, Consumed, Scan, History
├── Views/          Home, Scanning, Results, Consumed, History, Input
└── Resources/      Bundled density/nutrition datasets, Metal shaders
VizNutrition3Tests/ Unit tests (volume estimators, optimizer, lookups, masks)
```
