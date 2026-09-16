# VizNutrition3

An iOS app that estimates the calories and macros of a meal by **3D-scanning it with the iPhone's LiDAR sensor**. It measures each food's volume from a guided depth scan, identifies the foods with a vision model, converts volume → mass with a food-density database fused with an LLM portion estimate (optionally anchored by a kitchen-scale weight), and looks up nutrition from USDA FoodData Central (generic and Branded Foods), a scanned Nutrition Facts label, a grounded web search, or the bundled CoFID data, with inedible-part (refuse) correction. Each food's portion can then be corrected on a slider before the meal is saved.

Validated against per-food gram-scale ground truth across five weighed sessions (see [Validation](#validation-results)). On the three sessions scored against the current build (17 plates, 40 foods per arm), the scale-anchored mode measures a **median 11.3% per-food gram error and 7.8% per-plate calorie error**; the no-scale photo-only mode **beats a commercial photo-calorie app on grams** (20.0% vs 29.0%, p = 0.009) but **not on plate calories**, where the two are statistically indistinguishable.

## Contents

- [Requirements](#requirements)
- [Setup](#setup) · [Running tests](#running-tests)
- [Distribution (TestFlight)](#distribution-testflight)
- [Using the app](#using-the-app)
- [How it works (pipeline)](#how-it-works-pipeline)
- [Validation results](#validation-results)
- [Known gaps](#known-gaps)
- [Project layout](#project-layout)

## Requirements

- **iPhone with LiDAR** — iPhone 12 Pro or later Pro/Pro Max model. `Info.plist` declares `UIRequiredDeviceCapabilities = [arkit]`. Note that this does **not** gate installation on LiDAR: `lidar` is not one of Apple's legal values for that key, so it filtered nothing and was removed. LiDAR is enforced at runtime instead — `LiDARCaptureService.isLiDARSupported` wraps `ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)`, and `ScanView` branches on it. The simulator offers only a mock-capture placeholder, and so does a non-LiDAR iPhone (see [Known gaps](#known-gaps)).
- iOS 17.0+
- Xcode 16+ (Swift 5.9; developed against Xcode 26.x)
- A free [Google AI Studio](https://aistudio.google.com/) API key (Gemini — food identification, portion estimation, USDA row adjudication, nutrition-label reading, and the web-search fallback) and a free [USDA FoodData Central](https://fdc.nal.usda.gov/api-key-signup.html) API key (nutrition lookup, generic **and** Branded Foods). No additional keys: the brand database is the same FDC API with `dataType=Branded`, and web search is Gemini's Google Search grounding tool on the same endpoint (grounded requests are billed on top of normal generation — see [Google's pricing](https://ai.google.dev/pricing) — and only fire when neither database lines up with a food name).

## Setup

1. **Clone the repo** and open `VizNutrition3.xcodeproj` in Xcode. The checked-in project file is the source of truth.

   > ⚠️ Do **not** run `xcodegen generate`. `project.yml` only describes the app target; regenerating the project drops the hand-maintained `VizNutrition3Tests` target from the project file.

   Adding a Swift file means four hand edits to `project.pbxproj` — a `PBXFileReference`, a `PBXBuildFile`, a `children` entry in the right group, and a line in the target's `PBXSourcesBuildPhase` — or adding it through Xcode's File ▸ Add Files, which does the same. A file that is only on disk compiles nowhere and fails silently.

2. **Create the API config.** The file `VizNutrition3/Config/APIConfig.swift` is gitignored (it holds secrets) and must be created by hand. These are exactly the fields the code reads:

   ```swift
   import Foundation

   enum APIConfig {
       // The literal "YOUR_GEMINI_KEY_HERE" is a sentinel: leaving it verbatim
       // makes the app use a mock food list / mock portion estimates, skip LLM
       // row adjudication, turn the web-search nutrition tier into a no-op, and
       // refuse to read a nutrition label (a scanned barcode still resolves).
       // Any other placeholder string fires real requests.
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

   With the Gemini key left at the `YOUR_GEMINI_KEY_HERE` sentinel the app falls back to a mock food list and mock portion estimates, keeps its deterministic USDA row choice, and the web-search tier returns nothing — the chain drops straight to CoFID/estimate. Label scanning can then only report a scanned barcode's database values, and with no barcode it fails outright. (All useful for UI work.) Without USDA it falls back to the bundled CoFID nutrition database. Keys are compiled into the binary — fine for a personal dev build, but rotate them and proxy the calls server-side before ever distributing the app.

   There is no Anthropic/Claude fallback wired up. If your local `APIConfig.swift` still declares `FoodIDProvider`, `anthropicAPIKey`, `anthropicBaseURL`, `anthropicModel` or `primaryFoodIDProvider`, they are dead — nothing in the app references them.

3. **Set your signing team.** `CODE_SIGN_STYLE` is `Automatic`, but `project.pbxproj` hardcodes `DEVELOPMENT_TEAM = 6W86YZ8F9A` in both build configurations. Replace it with your own team in the target's Signing & Capabilities tab, or a fresh clone builds against someone else's team ID — which is the usual cause of the launch failure described below.

4. **Build & run on a LiDAR iPhone.** Grant camera access when prompted.

### Running tests

```bash
xcodebuild test -project VizNutrition3.xcodeproj -scheme VizNutrition3 -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

The tests exercise pure geometry/logic only — no networking, no ARKit, no UI — with one opt-in exception (below). The bundle is **not** a standalone logic bundle: it sets `TEST_HOST`/`BUNDLE_LOADER` against `VizNutrition3.app`, so the simulator has to launch the host app for the suite to run. It also does `@testable import VizNutrition3`, so a missing `APIConfig.swift` fails the test build too.

The exception is `PipelineScoringTests`, which scores the **real** name + grams → calories conversion (live USDA search, Gemini row adjudication, CoFID tier, SR-28 refuse, tenths-grid scaling) against the 20-meal-pair validation workbook, holding grams fixed so only nutrition-row choice and refuse contribute error. It is networked and non-deterministic, so it self-skips unless explicitly requested:

```bash
RUN_SCORING=1 xcodebuild test -project VizNutrition3.xcodeproj -scheme VizNutrition3 -only-testing:VizNutrition3Tests/PipelineScoringTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGN_IDENTITY=-
```

Note that Gemini row adjudication frequently exceeds `FoodMatchService`'s 12 s timeout (the model routinely takes 23–35 s), in which case the deterministic token pick is silently kept — reruns can resolve the same food to different rows (observed: "Apple, candied" instead of "Apple, raw").

If the simulator refuses to launch the app with a "Security policy issue" / `RequestDenied`, the CLI build came out unsigned (no matching signing identity for the project's team) — append `CODE_SIGN_IDENTITY=-` to the command for an ad-hoc signature, and wipe `~/Library/Developer/Xcode/DerivedData/VizNutrition3-*` first if an older unsigned product lingers.

## Distribution (TestFlight)

The app ships to internal testers through TestFlight. Two things about this are not obvious:

**App Store Connect's web UI cannot accept a binary, and its REST API cannot create an app record.**
Uploading is `xcrun altool` (or Xcode Organizer / Transporter); creating the record is the web UI only
(`POST /v1/apps` returns `FORBIDDEN_ERROR` — "The resource 'apps' does not allow 'CREATE'"). So the
first release of any new bundle id has one unavoidable manual step: **Apps → (+) → New App**, bound to
an App ID already registered under *Certificates, Identifiers & Profiles*. Everything after that is
scriptable.

**No distribution certificate has to exist up front.** Passing `-allowProvisioningUpdates` together with
an App Store Connect API key lets Xcode mint the Apple Distribution certificate and the App Store
provisioning profile on demand. The certificate it creates is *cloud managed*, which is why it does not
appear in `security find-identity` or in `GET /v1/certificates`.

Put the API key at `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8` — `altool` resolves it from
that path by Key ID. The Issuer ID is on the same page the key came from: **Users and Access →
Integrations → App Store Connect API**. A key with the **Admin** role can do everything below.

```bash
KEY_ID=<your key id>
ISSUER=<your issuer id>

# 1. Archive. Signs with Apple Development -- that is expected; the archive is
#    only a container and exportArchive re-signs it for distribution.
xcodebuild -project VizNutrition3.xcodeproj -scheme VizNutrition3 \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/VizNutrition3.xcarchive \
  -allowProvisioningUpdates \
  -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8 \
  -authenticationKeyID $KEY_ID -authenticationKeyIssuerID $ISSUER \
  archive

# 2. Export. This is the step that needs the distribution cert + App Store
#    profile, and the step that creates them if they are missing.
xcodebuild -exportArchive -archivePath build/VizNutrition3.xcarchive \
  -exportOptionsPlist ExportOptions.plist -exportPath build/export \
  -allowProvisioningUpdates \
  -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8 \
  -authenticationKeyID $KEY_ID -authenticationKeyIssuerID $ISSUER

# 3. Validate, then upload. Always validate first -- it catches Info.plist and
#    entitlement problems in seconds, before a multi-minute transfer.
xcrun altool --validate-app -f build/export/VizNutrition3.ipa -t ios \
  --apiKey $KEY_ID --apiIssuer $ISSUER
xcrun altool --upload-app   -f build/export/VizNutrition3.ipa -t ios \
  --apiKey $KEY_ID --apiIssuer $ISSUER
```

`ExportOptions.plist`:

```xml
<plist version="1.0"><dict>
  <key>method</key>                       <string>app-store-connect</string>
  <key>teamID</key>                       <string>6W86YZ8F9A</string>
  <key>signingStyle</key>                 <string>automatic</string>
  <key>uploadSymbols</key>                <true/>
  <key>destination</key>                  <string>export</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
```

`manageAppVersionAndBuildNumber` is `false` on purpose — left at the default, Xcode silently rewrites
the build number during export and the number you shipped stops matching `Info.plist`.

A correct export reports `"Cloud Managed Apple Distribution"` with `get-task-allow = false` and
`beta-reports-active = true` in `build/export/DistributionSummary.plist`. A `get-task-allow` of `true`
means a development profile got embedded and the upload will be rejected.

Then, once the build finishes processing (usually a few minutes, `processingState` goes to `VALID`),
attach it to an internal group:

```bash
# betaGroups POST creates an internal group; the builds relationship attaches a build.
POST /v1/betaGroups                                  {"attributes":{"name":"Internal Testers","isInternalGroup":true}, app: <app id>}
POST /v1/betaGroups/<group id>/relationships/builds  {"data":[{"type":"builds","id":"<build id>"}]}
```

Internal testing needs **no Beta App Review**, unlike external testing. Internal testers must already be
Users on the App Store Connect team (up to 100, on up to 30 devices each), and builds expire 90 days
after upload.

Things that will bite:

- **Build numbers must be unique and increasing per `CFBundleShortVersionString`.** `CFBundleVersion`
  lives only in `Info.plist` here — there is no `CURRENT_PROJECT_VERSION`/`MARKETING_VERSION` in
  `project.pbxproj` — so bump it by hand in that file before every upload.
- **`ITSAppUsesNonExemptEncryption` must be in `Info.plist`.** Without it every build parks at "Missing
  Compliance" and reaches nobody until the export-compliance questions are answered by hand, per build.
  Note it is only read from the file: the target sets `GENERATE_INFOPLIST_FILE = NO`, so the
  `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption` build setting is ignored.
- **Warning `90984` on every upload is expected** — "`arkit` … isn't supported in visionOS". It is
  correct: this is an iOS-only app and the warning just says it will not be offered on Vision Pro.
- **`altool`'s exit code is unreliable when piped.** Read the log for `UPLOAD SUCCEEDED`; a transfer that
  dies mid-flight (`-1009 The Internet connection appears to be offline`) has been observed still
  reporting exit 0 through a pipeline. Confirm the build actually arrived before assuming success.

## Using the app

The **Today** tab offers **two modes**, both of which run the before/after consumed flow (`ConsumedFlowView`). Every flow includes a **food-confirmation step** — always check the identified names, since a misidentified food is the single largest error source.

| Mode | Capture | Weight |
|---|---|---|
| **Photo + Weight** (`.topOblique`) | Guided: straight down, then 45° tilt — twice | Scale weigh-in before and after |
| **Photo Only (No Scale)** (`.photoOnly`) | Guided: straight down, then 45° tilt — twice | None |

Flow: scan before → confirm foods → (weigh) → scan after → confirm foods → (weigh) → results → save. At the "after" step there is an **"I ate everything"** button that skips the leftovers scan; weighed modes still take the empty-plate weigh-in, since the scale difference needs it.

**Confirm step.** Each food card offers Gemini's name and alternatives, and three ways to be more specific:

- **Branded product?** — shown when the identifier saw packaging (`is_packaged`) or read a brand off it (`brand_candidates`). Tap a candidate to search USDA **Branded Foods** for it and pick the exact product row (brand owner, description, kcal/100 g, serving); "Search brands…" opens the same picker pre-filled with the first candidate (or the food's generic name). The product's label data becomes that food's nutrition (Source: Brand Database) and the food keeps its generic name for geometry and density.
- **Something else…** — free text with live suggestions as you type: generic USDA rows and Branded products, each labelled `Generic` / `Brand`. Tapping one pins that row; typing without tapping runs the brand-aware resolver below on the text.
- **Scan nutrition label** — opens a plain camera (not ARKit) aimed at the Nutrition Facts panel; Gemini reads the printed values and converts per-serving figures to per 100 g using the serving's metric mass. A UPC/EAN barcode that passes through the viewfinder is looked up in Branded Foods passively — it fills in the brand/product name, rescues an unreadable panel, and adds a warning when the two disagree by more than 15% on energy — but you are never asked to find it. A photo from the library works too (simulator path). The values are reviewed before use and become that food's nutrition (Source: Nutrition Label). The same button sits on every row of the results screen, where a scan recomputes that food's macros and the plate totals from the stored grams.

Choices made at the "before" confirm are pre-selected for the same foods at the "after" confirm.

**Results screen.** Every per-food row shows the grams the pipeline attributed to it and the calories that follow, and carries two correction controls. **Scan label** re-reads that food's nutrition from its package (as above) and recomputes its macros and the plate totals from the stored grams. **Portion eaten** is a slider on a multiplier scale centred on the app's own estimate: 0, ¼, ½, ¾, **1×**, 1¼, 1½, 1¾, 2 by default, with ⊕/⊖ extending the right end one stop at a time to 3×, 4×, 5×, 6×, 8×, 10× (retracting pulls the value in; the track never shrinks below 1¼×, so 1× always stays on it). The row opens at 1× — the grams and calories the scan produced, regardless of any serving size — and the grams are also typeable, widening the track if the number falls past it. Macros and the plate totals recompute live; *Reset* returns to the estimate. When the food's label serving is known (a Brand Database row's household serving, or the serving line on a scanned label) the portion is spelled out in that serving's own unit — "≈ 0.7 servings · 2 cookies (34 g)" — with "1 serving = 3 cookies (51 g)" always shown and a one-tap *1 serving*. Served and leftover stay the scan's estimate — you are saying how much you ate, not how much was on the plate — so leftover clamps at zero, and History marks the row *Portion adjusted by you*.

Every per-food row in results and in History carries a **Source:** caption — `USDA`, `Brand Database · <owner>`, `Nutrition Label · <brand>`, `Web Search · <domain>`, `CoFID`, or `Estimate` (orange) — plus the matched row/product, so a wrong match or a guess is visible at a glance.

- **Photo + Weight**: weigh the plate+food before and after with the same plate — the plate weight cancels, so consumed mass is exact. Per-food attribution splits that total by the before/after volume change per item when leftovers match up, and by the fused per-item masses (H2) when they don't.
- **Photo Only**: no weigh-ins; each scan's per-food masses come from the geometry × LLM-portion fusion, and consumed = before − after in mass space. A food missing from the after scan counts as fully eaten. Zero friction.

Results show consumed calories/macros, plus served and leftover breakdowns. Save the meal to log it in Today/History.

**Capture mechanics.** Both shipping modes use an explicit two-tap capture. The button unlocks for step 1 once the table plane is locked ("Table: Locked" pill) and the phone is pitched steeply enough (pose gate only — coverage keeps accumulating while you find the angle); step 2 unlocks once you have tilted back toward 45° *and* accumulated enough depth. A live tilt readout shows the current pitch in degrees and which way to tilt; it is driven by the same bands that gate the button, so "angle good" never disagrees with the capture button.

Tips for a good scan:
- Put the plate on an uncluttered table; the app needs to lock the table plane.
- Keep the phone 20–60 cm from the food (depth is clipped to 5–80 cm).
- Sweep smoothly; the point cloud accumulates across the whole motion.
- Leave a few cm of bare table visible around each item — the photo-only correction measures each item's true support height from a ring of scene points just outside its footprint.
- With a scale: tare the plate, weigh the plate+food, and type the grams. The weight is a hard constraint: the plate total is exact and only the per-food split is estimated (see the H2 hybrid split below). Hidden-fat detection (absorbed oil/dressing showing up as density above the food's prior) does not run in this flow at all: it lives only in the orphaned single-meal `ResultsViewModel`, where it fires only when the split came from the `BayesianOptimizer` fallback. `ConsumedViewModel.attribute` has no Bayesian branch and no hidden-fat term — its split falls back to the fused per-item masses, then to volume × density, then to an equal split if those weights are all zero.

> The single-meal ("scan one plate as served") UI — `ResultsView`, `WeightInputView`, `ResultsViewModel` — still compiles and is still where `calculateWithWeight` / `calculateWithoutWeight` live, but **no code path presents it**; `HomeView` only opens `ConsumedFlowView`. The equivalent math for the shipping flow lives in `ConsumedViewModel.compute()`. Likewise `.quick` and `.topSide` remain as `ScanQuality` cases for the validation corpus but are not offered in the UI. Voice/dictated weight entry has been removed.

## How it works (pipeline)

1. **Capture** — ARKit LiDAR depth frames fuse into a world-registered point cloud (4 mm voxel grid, 300k point cap, depth clipped 5–80 cm, frames only accumulated while tracking is `.normal`); top and 45° keyframes are saved for visual-hull carving.
2. **Identify** — Gemini names each food with a bounding box, a granularity flag, and an `inedible_parts` flag (pit/peel/shell/bone present); the user confirms/corrects. The flag no longer drives the refuse correction (step 7). Its one remaining consumer suppresses hidden-fat attribution on composite objects — where Δρ measures the pit/shell rather than absorbed oil — but that code lives in `ResultsViewModel`, part of the unreachable single-meal UI noted above. In the shipping `ConsumedFlowView` path the flag is still parsed and carried on `FoodSegment`, and nothing consumes it.
3. **Segment** — Vision subject-lift masks + visual-hull carving isolate each food's points; the table plane is detected as a Y-histogram mode restricted to within 40 cm of the top of the scene, and per-item plate/junk sheets are shed iteratively with geometric guards (a cut is only kept if the footprint shrinks ≥15% and enough points survive, and shedding may never cut more than 22 mm above the item's original base).
4. **Volume** — per-food estimator: `TopSideVolume` elliptical-slice integration (the shipping modes), mesh integration, convex-hull-by-slices (granular foods), or height-map fallback. A photo-only counterfactual volume re-integrates from each item's own support surface, bounded by the physical "slab clamp" (raising the base by *h* can remove at most footprint × *h* × 1.2 — the 20% is slack for tilt and grid quantisation). It is computed in **every** mode, so a weighted validation scan carries both the scale ground truth and the photo-only counterfactual for the same item.
5. **Mass** — two independent estimates per item: geometry (volume × density prior) and a Gemini **portion estimate** (grams from the photo, inedible parts included). `PhotoOnlyFusion` blends them by inverse variance in log space, with a shared base-plane bias term, a trust gate (estimate ratio 0.6–1.6) and a physical plausibility check (portion ÷ volume must not exceed the food's density-band ceiling).
   - **With a scale (H2 hybrid)**: the fused masses set the *split*; the scale sets the *total* (`PhotoOnlyFusion.allocate`). Falls back to Bayesian reconciliation (`BayesianOptimizer`, hard Σρ·V = W constraint) when no LLM signal is available.
   - **Without a scale**: the fused masses are the result.
6. **Nutrition** — brand-aware resolution in `NutritionService.fetchNutrition(for:hint:)`. Two FDC searches run in parallel: the generic tiers (Foundation / SR Legacy / FNDDS) and **Branded Foods**. A `brandSignal` decides whether Branded rows are offered at all — an explicit hint from the confirm step (brand tapped, packaging seen), or a query word that appears in the Branded results' brand owner/name but in none of the generic descriptions ("oreo", "chobani" — never "chicken" via *Chicken of the Sea*). Without a signal the candidate list is the generic list exactly as before, so unbranded foods resolve identically; with one, the five best-overlapping Branded rows lead. Then the head-noun/preparation-aware token ranker picks, and the Gemini **row adjudication** step re-decides over the same merged list (Branded rows are labelled with their brand and the prompt says when a Branded row is legitimate; the model may still veto all candidates, which discards the deterministic pick too). When the databases don't line up with the name — a veto, or no head-noun match, or both searches empty — a **web search** runs: Gemini with Google Search grounding, asked for per-100 g figures with the source domain, accepted only if kcal agree with 4P + 4C + 9F within 25% or 15 kcal, whichever is looser — and a near-zero-energy row (under 5 kcal) only if its macros are near zero too (`NutritionData.atwaterPlausible`). Then CoFID (McCance & Widdowson 2021), then the hardcoded flagged estimate. A confirm-step override (Branded row, label scan, tapped suggestion) bypasses all of this. Each profile carries its `NutritionSource` and detail for the Source caption and is persisted with the meal.

   The cache key includes the brand hint, so a typed brand never returns a cached generic profile. Filtering the generic leg by `dataType` is a small deliberate change from the unfiltered search the validation workbooks were scored on (it removes Branded noise from the ten candidate slots); rescore with `RUN_SCORING=1` before comparing.
7. **Refuse adjustment** — macros are computed on edible mass only, applied **uniformly**: any food name containing a row's keywords takes that row's SR-28 refuse fraction (egg shell 12%, avocado skin+seed 26%, bone-in rack 26%, …). No vision-model flag, no edible-form wording list, no head-noun position rule. The deduction is not allowed to depend on a heuristic that can silently decline to fire, because a missed deduction puts the whole refuse mass back into the calorie total and nothing downstream can detect it. Displayed grams stay whole-object — that's what the scale sees.

   Brand-Database and Nutrition-Label profiles skip the discount entirely (`RefuseAdjustment.edibleFraction(for:name:)`): they are per 100 g of the product as sold, and SR-28 refuse describes whole raw foods as purchased — the keyword tier would otherwise take 32% off a jar of peanut butter. USDA generic, CoFID, web-search and estimate profiles keep the uniform policy.

   One guard remains, and it is not a policy exception: a CoFID row reading "…, weighed with skin and stone" is already per 100 g of the whole object, so the fraction is inside the per-100g numbers and deducting again would apply it twice. Uniform means once. In the before/after flow the discount also only lands on *consumed* mass when the item is finished — if the pit is still on the plate at the after scan, `before − after` is already flesh-only.

   **Cost of the uniform policy.** SR-28 refuse is a property of a food *as purchased*, so an ingredient name inside a prepared dish now inherits its fraction: `banana bread` 0.64, `orange chicken` 0.73, `peanut butter` 0.68, `limeade` 0.84, `avocado toast` 0.74, `boneless chicken thigh` 0.79. Six names in the validation corpus disagree with the ground truth's as-weighed refuse column — `fried egg` (0.88 vs 1.00), `beef short rib (galbi)` (0.73 vs 1.00), and four `cherry tomato` variants (0.92 vs 1.00, matching the `cherr` row). `testRefuseDivergesFromGroundTruthUnderUniformPolicy` pins all six so the gap stays visible; **a rescore of the corpus against the current build must use these values, not the reference column, or the delta will read as an accuracy change.**

   The rest of the corpus still agrees with the reference, which scores plate calories as `Σ actual grams × (1 − refuse) × USDA row` — the *same* grams → macro conversion the app runs, so the two are only comparable where the refuse conventions match. That column is the inedible fraction of the **as-weighed** object: husked corn 45% (not SR-28's husk-on 64%), red onion 0% (SR's 10% skin "not applicable", scanned peeled), shelled edamame 0%. `testRefuseMatchesValidationGroundTruth` pins those.

   **Refuse comes from USDA SR-28, keyed on the row the app already picked.** `SRRefuse.json` holds the SR-28 refuse fraction for all 1,943 SR Legacy foods that have one, indexed by `fdcId`. Because `NutritionService` already resolved a specific FDC row, the refuse fraction and the per-100g values come from the *same* row — no name matching, so "banana bread" cannot inherit a banana's peel, and `APPLES,RAW,WITHOUT SKIN` correctly takes its own 23% core rather than the 10% of `APPLES,RAW,WITH SKIN`. The 33-row keyword table survives only as tier 2, for rows with no SR entry: CoFID matches, Foundation/FNDDS rows, and the flagged category estimates. Brand-Database and Nutrition-Label profiles reach neither tier — `edibleFraction(for:name:)` returns 1.0 for them before tier 1 runs, as above.

   Getting that column took some digging, recorded so it is not re-litigated: the **FDC API does not expose refuse** (verified against `/food/171688` — no refuse or yield field at any nesting depth, `foodComponents: []`), and **FDC's own SR Legacy CSV export dropped it too** (none of its 19 tables carry the column; 307 free-text `food_portion.modifier` strings merely mention the word). **CoFID's "Edible proportion" is not SR-28** — different conventions (grapefruit 0.29 vs 0.50, lemon 0.36 vs 0.47) with no row for egg, ginger or tomato. The value survives only in the original SR28 ASCII release, field 53 of `ABBREV.txt`, joined to FDC ids through `sr_legacy_food.csv`. `scripts/convert_sr_refuse.py` does that join; its docstring carries the download URLs.

   **What tier 1 fixed.** Scored against the 1,943 foods SR-28 gives a non-zero refuse, the old keyword table alone would have applied **no deduction at all to 67.6%** of them, a **wrong value to 26.8%**, and a correct one to 5.7%. The wrong values were not small: one `rib` row at 27% covered bone-in beef back ribs whose real refuse is 69%, and one `lamb` row at 26% covered lamb breast at 65% — a single keyword flattened across dozens of cuts with very different bone fractions. Foods that previously got nothing include artichoke 60%, asparagus 47%, kohlrabi 54%, white sweetcorn 64%, durian 68%.

   Table order stays load-bearing for tier 2, where matching is still plain substring: "eggplant" must sit above "egg", "pineapple" above "apple". Tier 2's four in-shell nut rows remain unverified — no validation session has nuts.

8. **Portion correction** — the results screen's slider rewrites one food's *consumed* grams (`ConsumedComponent.withConsumedMass`, `ConsumedViewModel.setConsumedMass`). Only that food's consumed macros are recomputed, from the nutrition profile and edible fraction it already had; served and leftover keep the scan's numbers, the headline consumed grams become the sum of the rows (every attribution path already makes the rows sum to the total), and leftover is clamped at zero per macro. The pipeline's own estimate is kept alongside so *Reset* and the 1× tick always mean the same thing, and a label rescan after adjusting keeps the adjusted grams. Serving equivalents come from `ServingSize`, which parses the FDC `householdServingFullText` ("3 COOKIES", "ABOUT 15 CHIPS", "1 cup (240ml)") or the scanned label's serving line into a count and a unit, then formats pieces to the nearest half ("2½ cookies", "<½ cookie") and measures to a familiar fraction ("⅔ cup", "1½ cups").

All macro and calorie values are carried on a **tenths grid**: `MealMacros` rounds to 0.1 at construction and after every sum, and the UI prints one decimal. Nothing is truncated to a whole number.

Bundled data: `FoodDensityDatabase.json` (curated), `FAODensityDatabase.json` (FAO/INFOODS measured densities), `CoFIDNutrition.json`, `SRRefuse.json` (USDA SR-28 refuse fractions, 1,943 foods). Regeneration scripts are in `scripts/` with raw sources under `datasets/` (gitignored).

`BayesianOptimizer`, `PhotoOnlyFusion` (fusion + H2 allocation), `TopSideVolume`, `RefuseAdjustment`, the local support-base detector, the slab clamp, the USDA/CoFID matcher, the brand signal / candidate merge, label parsing and normalisation, the label-vs-barcode merge, web-search response parsing, the confirm screen's `resolve` step, the portion scale (`PortionScale`) and serving-size parsing/formatting (`ServingSize`) are pure functions with unit tests. The fusion/allocation constants are pinned to golden vectors generated by the offline reference implementation `scripts/simulate_photoonly_fusion.py`, which also replays validation sessions as hard acceptance gates — never edit the Swift constants without regenerating both together. `MeshVolume`, `HeightMapVolume` and `ConvexHullBySlices` currently have **no** tests.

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

Do not quote the fat column from these workbooks. 5 of the 17 plates have under 1 g of actual fat and 12 of the 51 fat rows sit at exactly −100% because the app reported whole grams and read 0 g, so the fat median measures how often a method zeroes out a sub-gram plate rather than portion accuracy. The whole-gram truncation has since been removed (macros are carried and displayed to 0.1 g), but **these workbooks were scored before that change** — the fat column will only become quotable after a rescore.

Other known limits:
- Identification wording is the largest uncontrolled error source (a "raw white egg" naming draw once matched the egg-*white* nutrition row, 45 vs 143 kcal/100 g).
- Contested reference rows move plate-calorie scores regardless of the app: bone-in lamb scored lean-only (~232 kcal/100 g) vs lean+fat (341) is a ~316 kcal swing on one rack; the 08/14 avocado ground truth is disputed (stated 258.6 g, two independent tare reconciliations imply ~210 g); brie's serving size was assumed 1 oz = 28 g, worth ±6.7% on every brie value.
- 07/31 and 08/07 results in the newest-build workbook are an **offline replay** of the current algorithm from recorded session outputs; only 08/14 was captured live on it.
- `overleaf_paper/` is still built against the July-only workbook (pre-fix code) and its numbers do not match anything above. `scripts/simulate_photoonly_fusion.py` also defaults to that same July workbook, and it substitutes SnapCalorie per-item grams as a proxy for the Gemini portion estimate — the LLM leg of the fusion has never been validated offline against real LLM output.

## Known gaps

- The photo-only support-base correction is a **no-op for every food routed to `ConvexHullBySlices`**: that estimator integrates from the cloud's own floor and takes no base plane, so the corrected and uncorrected volumes are identical and the slab clamp collapses to the identity. `chbs` covers anything the identifier flags `is_granular`, every curated row hand-tagged `chbs` — rice, grains, leafy salad — and the generic fallback. The `density < 0.6` rule is not the general routing rule: it only synthesises an `algorithm` for densities derived from a bare number (`DensityDatabaseService.makeEntry`, used for the FAO/INFOODS, Aqua-Calc and USDA tiers). The curated `FoodDensityDatabase.json` tags each row by hand, and those tags cut across 0.6 in both directions — 12 of its 15 `chbs` rows sit at or above it (rice 0.73, pasta 0.78, corn 0.85, "mixed dish" 0.90, shrimp 1.04), while `bread slice` (0.33) and `cake` (0.55) are `voxel`. The catch-all `fallbackEntry` is also `chbs`, at 0.90, so any food that misses all four density tiers gets the no-op too.
- `FoodComponentResult.volumeCM3PhotoOnly` is documented as "0 when no correction was computed", but volumes are floored to 0.1 cm³ upstream, so the `> 0 ? … : …` fallbacks around it are unreachable.
- `HeightMapVolume`'s header comment says the ellipsoid fit is used as a *floor* ("we take the larger of the two estimates"); the code hard-replaces the height-map value when the shape gates pass.
- Only `FoodMatchService` (12 s) and `GeminiClient` (45 s default, 30 s from `WebNutritionSearchService`) set a request timeout. `FoodIdentificationService`, `PortionEstimationService`, `NutritionService` and `DensityDatabaseService` all use `URLSession.shared`'s 60 s default, and the two Gemini ones among them retry once, so a hung identify call can block a scan for roughly two minutes.
- That 12 s adjudication timeout is also **shorter than the model's typical latency** (gemini-3.6-flash with `thinkingLevel: "low"` measured at 1.8–35 s on identical requests), so the LLM row adjudication silently loses to the deterministic token pick on most calls. The token pick is sometimes badly wrong where adjudication would have corrected it — measured picks include "Apple, candied" (300 kcal/100 g) for `apple` and "Beverages, carbonated, orange" for `orange`.
- `NutritionService` caches per process and has no retry, so one transient USDA 5xx pins a CoFID row or a flagged estimate for the rest of the session.
- No CI. `DensityLookupTests.testAllCasesCoverFourModes` still asserts four `ScanQuality` cases, and nothing tests the list of modes actually offered.
- The brand/label work was written without a live check against the two external APIs: the Gemini grounding request shape (`tools: [{"google_search": {}}]`, citations under `groundingMetadata.groundingChunks[].web`) and the FDC Branded search fields (`brandOwner`, `brandName`, `gtinUpc`, `servingSize`, per-100 g `foodNutrients`) are from the published docs. `BrandedFoodService.lookup(gtin:)` verifies the returned row's own `gtinUpc` rather than trusting search rank, and tries the 13-digit (Vision), 12-digit and 14-digit spellings.
- Label values printed per 100 ml, or per serving with only an ml size, are treated as 1 g/ml and warned. A label with no metric serving size at all cannot be converted and falls back to the barcode row or a retake.
- The identification prompt gained two fields (`is_packaged`, `brand_candidates`); name wording — the largest error source — may shift slightly against the pre-brand runs.
- A non-LiDAR iPhone can now **install and run** the app, and gets the mock-capture placeholder. `ScanView`'s `else` branch renders `SimulatorPlaceholderView` whenever `isLiDARAvailable` is false, which was written for the simulator; on real hardware its "mock capture" button feeds `createMockFrame()` into the pipeline, so the user gets a plausible-looking result computed from **fabricated** geometry rather than a refusal. Nothing in the UI says the device is unsupported. This was masked while `Info.plist` carried the bogus `lidar` capability; it is exposed now that the key is gone, and it matters most for TestFlight testers, who may be on any iPhone.
- The portion slider persists only the corrected grams and a `portionAdjusted` flag; the pipeline's original estimate is not saved, so History cannot show what the scan measured before the correction, and served/leftover in a saved meal still reflect the scan.
- Serving equivalents depend on free-text household servings — `householdServingFullText` is whatever the manufacturer typed ("3 COOKIES", "1 PACKAGE (2 BARS)", "1/4 cup dry"). Text the parser cannot read, or a serving with no metric mass, drops the caption back to plain grams and servings.
- `scripts/simulate_photoonly_fusion.py`, the workbook builders and the paired-test scripts referenced above are not in the repository — only the three `convert_*.py` dataset converters are tracked — so the golden vectors cannot be regenerated from a fresh clone.
- The app icon declares only the universal (light) appearance; iOS 18+ derives the dark and tinted variants automatically, and the black background makes the tinted derivation muddy.

## Project layout

```
VizNutrition3/
├── App/            Entry point, tabs, color tokens (AppState itself is unused)
├── Models/         PointCloud, ScanQuality (capture modes + guidance copy),
│                   MealEntry/FoodComponent (SwiftData), nutrition types
│                   (NutritionSource provenance), FoodResolution (brand hint / overrides),
│                   ServingSize (label serving → the "≈ 0.7 servings" spelling)
├── Services/       LiDAR capture, food ID + portion estimation (Gemini),
│                   masks (Vision), density DB, nutrition (USDA/CoFID),
│                   FoodMatchService (LLM row adjudication), MealAnalyzer,
│                   GeminiClient (shared client for the new services),
│                   BrandedFoodService (USDA Branded: search + GTIN lookup),
│                   NutritionLabelService (label photo → per 100 g),
│                   WebNutritionSearchService (Gemini Search grounding fallback)
├── Algorithms/     TopSideVolume, MeshVolume, ConvexHullBySlices,
│                   HeightMapVolume, BayesianOptimizer,
│                   PhotoOnlyFusion (+ H2 allocate), RefuseAdjustment
├── ViewModels/     Consumed (live), Scan, History; Results (orphaned)
├── Views/          Home, Scanning, History, LabelScan (AVFoundation camera
│                   + Vision barcode watcher + review sheet); Consumed holds the
│                   shipping flow (ConsumedFlowView, ConsumedResultsView,
│                   PortionSliderView); Results/Input (the ResultsView/
│                   WeightInputView flow is orphaned, but MacroRingView,
│                   FoodConfirmView, BrandedProductPickerView and SourceCaption
│                   live here and are used by the shipping flow)
└── Resources/      Bundled density/nutrition datasets, Metal shaders
VizNutrition3Tests/ 234 tests across 15 files — 165 pre-brand, plus BrandedFoodTests (19),
                    FoodResolutionTests (25), NutritionLabelParsingTests (16) and
                    WebNutritionSearchTests (9); golden-vector pins for fusion/allocation
                    and the opt-in networked PipelineScoringTests (RUN_SCORING=1)
scripts/            Dataset converters (convert_cofid.py, convert_fao_density.py,
                    convert_sr_refuse.py). The workbook builders, paired tests and
                    simulate_photoonly_fusion.py cited above are not checked in.
validation_data/    Ground-truth sessions: raw PDFs, per-date CSVs, workbooks
```
