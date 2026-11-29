# VizWeight technical reference

This is the developer reference for VizWeight. For a plain-words guide to building the app and putting it on your own iPhone, see [README.md](README.md).

An iOS app that estimates what a diner ate — energy, protein, fat and carbohydrates — from **two plate weighings on a kitchen scale plus one LiDAR scan** (two scans if food is left over). The diner sweeps the iPhone's LiDAR sensor from overhead to about 45° over the served plate, confirms the food names, weighs the plate with the food, eats, and weighs the same plate again; the difference is the mass eaten, and the plate's own weight cancels. The scan only decides how that mass splits among the foods: each food's volume × density is fused with a Gemini weight guess, a counted packaged food is held at pieces × grams per piece, and nutrition comes from USDA FoodData Central (generic and Branded Foods), a scanned Nutrition Facts label or barcode, a grounded web search, or the bundled CoFID data, with inedible-part (refuse) correction. Each food's portion can then be corrected on a slider before the meal is saved. A no-scale **Photo Only** mode also ships, but it is not the system the paper proposes.

This is the app described in the manuscript [*VizWeight: Estimating the Nutritional Content of Meals through Vision and Weight*](#paper). On **128 meals** (40 two-item, 88 three-item), weighed VizWeight's aggregate energy error was **19.95% against SnapCalorie's 37.97%**, and on a 34-meal three-item subset **37.56% against Cal AI's 75.36%** (both p < 0.0001). It was also significantly more accurate than SnapCalorie for lipids and carbohydrates, and than Cal AI for protein and lipids; protein against SnapCalorie and carbohydrates against Cal AI were not significantly different. See [Validation](#validation-results).

## Contents

- [Paper](#paper)
- [Requirements](#requirements)
- [Setup](#setup) · [Running tests](#running-tests)
- [Distribution (TestFlight)](#distribution-testflight)
- [Using the app](#using-the-app)
- [How it works (pipeline)](#how-it-works-pipeline)
- [Algorithm reference](ALGORITHM.md)
- [Validation results](#validation-results) — [paper evaluation (128 meals)](#paper-evaluation-128-meals) · [pilot sessions](#pilot-sessions-julsep-2026-historical)
- [Known gaps](#known-gaps) — [paper vs code](#paper-vs-code)
- [Project layout](#project-layout)

## Paper

*VizWeight: Estimating the Nutritional Content of Meals through Vision and Weight* — Brendan Lo (New York University; University of Chicago), Ruchi Jha (NYU), Kevin Yang (Carnegie Mellon University), Tianbo Sun (NYU), Yitao Long (NYU) and Dennis Shasha (NYU). Manuscript in preparation for MDPI *Nutrients*; partly funded by NYU Wireless. The LaTeX source is kept outside this repository, and the study data are not in it either (the paper says all data will be available upon publication).

The paper evaluates **Photo + Weight** only, and calls it the proposed system: in its words the scale decides how much was eaten and vision decides only the split, so an error that inflates every food by the same factor cancels. Its protocol, its four-step algorithm and its fusion rule are the ones documented below; where the draft's description differs from the code, [Paper vs code](#paper-vs-code) says how.

## Requirements

- **iPhone with LiDAR** — iPhone 12 Pro or later Pro/Pro Max model. `Info.plist` declares `UIRequiredDeviceCapabilities = [arkit]`. Note that this does **not** gate installation on LiDAR: `lidar` is not one of Apple's legal values for that key, so it filtered nothing and was removed. LiDAR is enforced at runtime instead — `LiDARCaptureService.isLiDARSupported` wraps `ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)`, and `ScanView` branches on it. The simulator offers only a mock-capture placeholder. From build 8, a real iPhone without LiDAR gets an unsupported-device screen instead, and the placeholder and `createMockFrame()` compile only for the simulator (launch with `-simulateNoLiDAR` to see that screen in the simulator); see [Known gaps](#known-gaps) for builds 7 and earlier.
- **A kitchen scale** that reads grams, for Photo + Weight (the paper used "a simple letter scale"). Photo Only needs none.
- iOS 17.0+
- Xcode 16+ (Swift 5.9; developed against Xcode 26.x)
- A free [Google AI Studio](https://aistudio.google.com/) API key (Gemini — food identification, portion estimation, piece counting for label-anchored foods, USDA row adjudication, nutrition-label reading, and the web-search fallback) and a free [USDA FoodData Central](https://fdc.nal.usda.gov/api-key-signup.html) API key (nutrition lookup, generic **and** Branded Foods). No additional keys: the brand database is the same FDC API with `dataType=Branded`, and web search is Gemini's Google Search grounding tool on the same endpoint (grounded requests are billed on top of normal generation — see [Google's pricing](https://ai.google.dev/pricing) — and only fire when neither database lines up with a food name).

## Setup

1. **Clone the repo** and open `VizWeight.xcodeproj` in Xcode. The checked-in project file is the source of truth.

   > ⚠️ Do **not** run `xcodegen generate`. `project.yml` only describes the app target; regenerating the project drops the hand-maintained `VizWeightTests` target from the project file.

   Adding a Swift file means four hand edits to `project.pbxproj` — a `PBXFileReference`, a `PBXBuildFile`, a `children` entry in the right group, and a line in the target's `PBXSourcesBuildPhase` — or adding it through Xcode's File ▸ Add Files, which does the same. A file that is only on disk compiles nowhere and fails silently.

2. **Create the API config.** The file `VizWeight/Config/APIConfig.swift` is gitignored (it holds secrets) and must be created by hand. The quickest way is to copy `VizWeight/Config/APIConfig.template` to `APIConfig.swift` in the same folder; the template is not part of the Xcode project. These are exactly the fields the code reads:

   ```swift
   import Foundation

   enum APIConfig {
       // The literal "YOUR_GEMINI_KEY_HERE" is a sentinel: leaving it verbatim
       // makes the app use a mock food list / mock portion estimates / a mock
       // piece count (the label's own serving count), skip LLM row adjudication,
       // turn the web-search nutrition tier into a no-op, and refuse to read a
       // nutrition label (a scanned barcode still resolves).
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

   With the Gemini key left at the `YOUR_GEMINI_KEY_HERE` sentinel the app falls back to a mock food list, mock portion estimates and a mock piece count (the label serving's own count), keeps its deterministic USDA row choice, and the web-search tier returns nothing — the chain drops straight to CoFID/estimate. Label scanning can then only report a scanned barcode's database values, and with no barcode it fails outright. (All useful for UI work.) Without USDA it falls back to the bundled CoFID nutrition database. Keys are compiled into the binary — fine for a personal dev build, but rotate them and proxy the calls server-side before ever distributing the app.

   There is no Anthropic/Claude fallback wired up. If your local `APIConfig.swift` still declares `FoodIDProvider`, `anthropicAPIKey`, `anthropicBaseURL`, `anthropicModel` or `primaryFoodIDProvider`, they are dead — nothing in the app references them.

3. **Set your signing team.** `CODE_SIGN_STYLE` is `Automatic`, but `project.pbxproj` hardcodes `DEVELOPMENT_TEAM = 6W86YZ8F9A` in both build configurations. Replace it with your own team in the target's Signing & Capabilities tab, or a fresh clone builds against someone else's team ID — which is the usual cause of the launch failure described below.

4. **Build & run on a LiDAR iPhone.** Grant camera access when prompted.

### Running tests

```bash
xcodebuild test -project VizWeight.xcodeproj -scheme VizWeight -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

The tests exercise pure geometry/logic only — no networking, no ARKit, no UI — with one opt-in exception (below). The bundle is **not** a standalone logic bundle: it sets `TEST_HOST`/`BUNDLE_LOADER` against `VizWeight.app`, so the simulator has to launch the host app for the suite to run. It also does `@testable import VizWeight`, so a missing `APIConfig.swift` fails the test build too.

The exception is `PipelineScoringTests`, which scores the **real** name + grams → calories conversion (live USDA search, Gemini row adjudication, CoFID tier, SR-28 refuse, tenths-grid scaling) against the 20-meal-pair validation workbook, holding grams fixed so only nutrition-row choice and refuse contribute error. It is networked and non-deterministic, so it self-skips unless explicitly requested:

```bash
RUN_SCORING=1 xcodebuild test -project VizWeight.xcodeproj -scheme VizWeight -only-testing:VizWeightTests/PipelineScoringTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGN_IDENTITY=-
```

Note that Gemini row adjudication frequently exceeds `FoodMatchService`'s 12 s timeout (the model routinely takes 23–35 s), in which case the deterministic token pick is silently kept — reruns can resolve the same food to different rows (observed: "Apple, candied" instead of "Apple, raw").

If the simulator refuses to launch the app with a "Security policy issue" / `RequestDenied`, the CLI build came out unsigned (no matching signing identity for the project's team) — append `CODE_SIGN_IDENTITY=-` to the command for an ad-hoc signature, and wipe `~/Library/Developer/Xcode/DerivedData/VizWeight-*` first if an older unsigned product lingers.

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
xcodebuild -project VizWeight.xcodeproj -scheme VizWeight \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/VizWeight.xcarchive \
  -allowProvisioningUpdates \
  -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8 \
  -authenticationKeyID $KEY_ID -authenticationKeyIssuerID $ISSUER \
  archive

# 2. Export. This is the step that needs the distribution cert + App Store
#    profile, and the step that creates them if they are missing.
xcodebuild -exportArchive -archivePath build/VizWeight.xcarchive \
  -exportOptionsPlist ExportOptions.plist -exportPath build/export \
  -allowProvisioningUpdates \
  -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8 \
  -authenticationKeyID $KEY_ID -authenticationKeyIssuerID $ISSUER

# 3. Validate, then upload. Always validate first -- it catches Info.plist and
#    entitlement problems in seconds, before a multi-minute transfer.
xcrun altool --validate-app -f build/export/VizWeight.ipa -t ios \
  --apiKey $KEY_ID --apiIssuer $ISSUER
xcrun altool --upload-app   -f build/export/VizWeight.ipa -t ios \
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

The **Today** tab offers **two modes**, both of which run the before/after consumed flow (`ConsumedFlowView`). **Photo + Weight** is listed first and is the mode the paper evaluates; the app stores no default, so the diner picks a button each time. Every flow includes a **food-confirmation step** — always check the identified names, since a misidentified food is the single largest error source (the paper says the same).

| Mode | Capture | Weight |
|---|---|---|
| **Photo + Weight** (`.topOblique`) — the paper's system | One continuous sweep, overhead then tilted to ~45° (two taps); a second sweep only for leftovers | The plate with the food before eating; the same plate after |
| **Photo Only (No Scale)** (`.photoOnly`) | The same: one sweep before eating, a second only for leftovers | None |

Flow for a finished plate (the paper's main protocol): scan the served meal → confirm foods → weigh the plate with the food → eat → tap **"I ate everything — skip to weigh-in"** → weigh the empty plate → results → save. That is one scan and two weighings. With food left over, the diner scans the leftovers instead, confirms them, and weighs the plate with the leftovers still on it — two scans and two weighings, and the empty plate is never weighed, because the plate cancels either way. Photo Only takes the same scans and skips both weigh-ins (its button reads "I ate everything — skip this scan").

The paper's walk-through, a banana and an apple: 359 g before, 149 g for the empty plate, so 210 g eaten, split 106 g banana / 104 g apple, for 115.5 kcal, 0.7 g protein, 27.5 g carbohydrate, 0.3 g fat and 3.1 g fiber. It reports that the steps before eating take under a minute with practice; nothing in the app measures that. Before eating, the only automatic network call is food identification; anything the diner does on the confirm card (typed suggestions, a brand search, a barcode or label scan) also goes to the network. Segmentation, volumes, density lookups, portion estimates, piece counts and every other nutrition lookup run in `ConsumedViewModel.compute()`, after the last weigh-in.

**Confirm step.** Each food card offers Gemini's name and alternatives, and four ways to be more specific — the one you touched last wins:

- **Branded product?** — shown when the identifier saw packaging (`is_packaged`) or read a brand off it (`brand_candidates`). Tap a candidate to search USDA **Branded Foods** for it and pick the exact product row (brand owner, description, kcal/100 g, serving); "Search brands…" opens the same picker pre-filled with the first candidate (or the food's generic name). The product's label data becomes that food's nutrition (Source: Brand Database) and the food keeps its generic name for geometry and density.
- **Something else…** — free text with live suggestions as you type: generic USDA rows and Branded products, each labelled `Generic` / `Brand`. Tapping one pins that row; typing without tapping runs the brand-aware resolver below on the text.
- **Scan barcode** — opens a plain camera (not ARKit) that reads the product's EAN-13 / EAN-8 / UPC-E barcode automatically (no shutter; a library photo is run through Vision's barcode detector instead) and looks it up in USDA Branded Foods. A hit is reviewed with its serving line, per serving by default (see **Review basis** below), and becomes that food's nutrition (Source: Brand Database); a miss says the code is not in the Branded Foods database and offers *Scan again*, *Scan label instead*, or a photo.
- **Scan label** — the same camera aimed at the Nutrition Facts panel; Gemini reads the printed values and converts per-serving figures to per 100 g using the serving's metric mass (the review sheet shows them back to you per serving — see **Review basis** below). A UPC/EAN barcode that passes through the viewfinder is still looked up passively — it fills in the brand/product name, rescues an unreadable panel, and adds a warning when the two disagree by more than 15% on energy — but you are never asked to find it. The reader also grades its own capture: only an **unclear** one shows the amber "This capture looks unclear — retake?" banner, with *Retake* first and *Use anyway* second (a partial read just carries its warnings). A photo from the library works too (simulator path). The values are reviewed before use and become that food's nutrition (Source: Nutrition Label).

**When the panel doesn't say what a serving weighs.** US labels are required to print the metric weight after the household measure ("2 cookies (34g)"), but it gets cropped, blurred or occasionally omitted — and without it the per-serving values can't be scaled. The scan no longer dead-ends. It first tries the package arithmetic (servings per container ÷ net weight, both now read off the photo), then a barcode seen in the same capture — used silently, since the app already has the row. Failing that it asks you: type the **NET WT** off the front of the package (g or oz) and it does the division. *I don't know* opens the USDA Branded search so you can **pick the matching product** and borrow its serving weight; a free-text search verifies nothing, so you choose the row rather than the app guessing. Last resort, you can state the serving weight outright. However the weight was found, the review sheet says so — *"Serving weight (56.6 g) came from the package: 453 g ÷ 8 servings"* — so a borrowed or typed number never reads as the label's own, and the label's own macros are always the ones kept.

**Review basis.** The review sheet prints the values **per serving, exactly as the panel shows them**, by default — a US Nutrition Facts panel has no per-100 g column at all, so per serving is the only figure you can check against the box in your hand. A **Per serving | Per 100 g** chip pair switches the view, and the choice is remembered for every later scan. Display only: the profile stored and used downstream is always per 100 g, and per serving is that profile scaled by the serving's own weight, so the two views can never disagree with what gets logged. When the serving was declared in millilitres the second chip reads *Per 100 ml* rather than claiming grams. When there is no serving weight at all — a household-only serving ("2 cookies"), or a Branded row whose unit is one of FDC's junk codes (`MG`, `IU`) — the per-serving chip is greyed with the reason; no weight is ever invented, and no unit is converted. A serving weight that is present but suspicious (under 5 g, 400 g or more, or contradicting its own household measure) is shown with an amber badge instead of being hidden.

Whichever of the four you touched **last wins** — brand pick, suggestion, label or barcode — and the losers stay on the card: a scan that lost to a later brand pick or suggestion is shown as "Not in use" with a *Use* button that puts it back in charge, *Rescan* reopens the sheet in the same mode, and *Clear* drops it, after which the next-most-recent payload takes over. The same two scan buttons sit on every row of the results screen, where a scan recomputes that food's macros and the plate totals from the stored grams — and, on a weighed plate, a countable serving also re-splits the scale reading (see **Results screen**).

Choices made at the "before" confirm are pre-selected for the same foods at the "after" confirm.

**Results screen.** Every per-food row shows the grams the pipeline attributed to it and the calories that follow, and carries three correction controls. **Scan barcode** / **Scan label** (below the slider; the one already used reads *Rescan …*) replace that food's nutrition from its package, as above, and recompute its macros and the plate totals from the stored grams. Without a scale the grams never move here, so a serving learned only now can offer the pieces stepper, or a "Label serving implies 0.46 g/cm³ — rescan the plate to apply" badge, but never rewrites them. **With a scale** the total is known, so a label can set the grams: when the scanned serving is countable the app counts that food's pieces on the photos it already took ("Counting pieces in your photos…" under the stepper; *Save* waits for it), holds the food at pieces × grams per piece and lets the other foods share the rest of the scale reading — the same grams, to the bit, as picking that brand on the confirm card. A rescan that restates the serving, or carries only grams, keeps the count; a different serving drops the old count first; a volume-type serving leaves the food in the shared pool, and its badge still says to rescan the plate. **Portion eaten** is a slider on a multiplier scale centred on the app's own estimate: 0, ¼, ½, ¾, **1×**, 1¼, 1½, 1¾, 2 by default, with ⊕/⊖ extending the right end one stop at a time to 3×, 4×, 5×, 6×, 8×, 10× (retracting pulls the value in; the track never shrinks below 1¼×, so 1× always stays on it). The row opens at 1× — the grams and calories the scan produced, regardless of any serving size — and the grams are also typeable, widening the track if the number falls past it. Macros and the plate totals recompute live; *Reset* returns to the estimate. On a weighed plate moving one food's slider holds that food and lets the other unheld foods absorb the change, so the headline never drifts off the scale reading: the value cannot exceed what the other held foods leave, and the last free food — or the only food on the plate — is locked with "Set by the scale total — change another food or the pieces stepper". When the food's label serving is known (a Brand Database row's household serving, or the serving line on a scanned label) the portion is spelled out in that serving's own unit — "≈ 0.7 servings · 2 cookies (34 g)" — with "1 serving = 3 cookies (51 g)" always shown and a one-tap *1 serving*. When that serving is **countable** ("3 COOKIES (34g)") the row also carries a **Pieces eaten** stepper in whole and half pieces ("3 cookies · 11.3 g each") over a caption saying what the photo counted ("Counted 3 cookies on the plate from the photo, none left"); without a scale it writes through the same path as the slider, so the two never disagree; on a weighed plate it holds the food at that many pieces and re-splits the rest (stepping back to the photo's count hands the food back to it). The badge "Grams from the label serving: 3 cookies = 34 g" says when the grams are exactly the counted pieces; on a weighed plate whose counted foods had to be scaled to the scale reading, an amber "Label count scaled to the scale total" badge says so instead, and History records no piece count for that food. A volume-type serving ("½ cup (55g)") shows "Density 0.46 g/cm³ from the label serving (1/2 cup = 55 g)" in place of the pieces badge. Served and leftover stay the scan's estimate — you are saying how much you ate, not how much was on the plate (on a weighed plate you finished, served follows the split, so leftovers stay at zero) — so leftover clamps at zero, and History marks the row *Portion adjusted by you* (on a weighed plate only the row you moved, not the foods that absorbed it).

Every per-food row in results and in History carries a **Source:** caption — `USDA`, `Brand Database · <owner>`, `Nutrition Label · <brand>`, `Web Search · <domain>`, `CoFID`, or `Estimate` (orange) — plus the matched row/product, so a wrong match or a guess is visible at a glance.

- **Photo + Weight**: weigh the plate+food before and after with the same plate — the plate weight cancels, so consumed mass is exact. Per-food attribution splits that total by the before/after volume change per item when leftovers match up, and by the fused per-item masses (H2) when they don't. A food whose nutrition came from a Branded row or a scanned label with a countable serving ("3 COOKIES (34g)"), and whose pieces were counted on the photos, changes that in one of three ways:
  - **no such food on the plate** — the split above, unchanged: the same numbers as the previous build;
  - **some** — each counted food keeps exactly pieces eaten × grams per piece, and the other foods share what is left of the scale total by the split above, run on them alone. If the counted grams come to more than the scale measured, they are shrunk to the reading, the other foods get 0 g, and the counted rows say to check the pieces stepper;
  - **all** — the counted grams are scaled to the scale reading, in proportion (with the same warning when that shrinks them).

  A volume-type ("½ cup") or grams-only serving never holds a food: it shares the remainder like any other.
- **Photo Only**: no weigh-ins; each scan's per-food masses come from the geometry × LLM-portion fusion, and consumed = before − after in mass space — or, for a countable label serving, pieces counted on the plate × grams per piece, which moves no other item. A food missing from the after scan counts as fully eaten. Zero friction, but not the mode the paper evaluates: it reports the photo-only variant's errors as much larger than Photo + Weight's, and larger than SnapCalorie's (see [Validation](#validation-results)).

Results show consumed calories/macros, plus served and leftover breakdowns. Save the meal to log it in Today/History.

**Capture mechanics.** Both shipping modes take one continuous sweep with two explicit taps. Depth accumulates from the moment the scan screen opens, while ARKit tracking is `.normal`, so tap ① does not start the measurement — it stores the overhead photo (a later frame within about 26° of vertical can still replace it if the phone stays there for 20 more processed frames). Both buttons also wait for the "Table: Locked" pill, which lights on the first processed depth frame (that frame's 15th-percentile height, or an ARKit horizontal plane if one arrives first), so in practice it delays neither tap. **① Capture Top View** unlocks once the camera points at least 48.6° below horizontal, i.e. within about 41° of vertical (pose gate only — coverage keeps accumulating while you find the angle). **② Capture 45° View & Finish** pins the 45° photo and ends the measurement; it needs 26.7°–61.6° below horizontal *and* Depth ≥ 30% (15,000 accumulated points). Both gates are `ScanQuality.stepwisePoseBands`, and they overlap between about 49° and 62°, so the tilt is guidance rather than enforced. A live tilt readout shows the current pitch in degrees and which way to tilt; it is driven by the same bands that gate the buttons, so "angle good" never disagrees with them. The tighter bands the paper quotes — within about 26° of vertical for the top photo, 37°–55° for the 45° photo — are `keyframeBands`, which only decide when the app passively refreshes those two photos during the sweep. There is no timer: the paper's 1.5–5 s sweep is how long sweeps took, not a limit the app checks.

Tips for a good scan:
- Put the plate on a level, uncluttered table: the table height is estimated once, from the first depth frame (or ARKit's first horizontal plane), and never refined.
- Keep the food on the flat part of the plate, away from the sloped rim, and leave some bare plate visible around each item. The support-height detector reads a ring 2–5 cm out from each item's footprint, and its volume feeds the fusion in both modes (step 4 below).
- Keep the phone roughly 20–60 cm from the food. The app neither shows nor checks this; it only discards depth returns closer than 5 cm or farther than 80 cm.
- Sweep smoothly; the point cloud accumulates across the whole motion.
- With a scale: **do not tare the plate.** Weigh the plate with the food on it and type the grams; after eating, weigh the same plate, empty or with the leftovers. (The weight card's caption still says "Tare the plate first" — see [Known gaps](#known-gaps).) The weight is a hard constraint: the plate total is exact and only the per-food split is estimated (see the H2 hybrid split below). Hidden-fat detection (absorbed oil/dressing showing up as density above the food's prior) does not run in this flow at all: it lives only in the orphaned single-meal `ResultsViewModel`, where it fires only when the split came from the `BayesianOptimizer` fallback. `ConsumedViewModel.weightedSplit` first holds any counted label food at its pieces, then `attribute` splits the rest; neither has a Bayesian branch or a hidden-fat term, and the split falls back to the fused per-item masses, then to volume × density, then to an equal split if those weights are all zero.

> The single-meal ("scan one plate as served") UI — `ResultsView`, `WeightInputView`, `ResultsViewModel` — still compiles and is still where `calculateWithWeight` / `calculateWithoutWeight` live, but **no code path presents it**; `HomeView` only opens `ConsumedFlowView`. The equivalent math for the shipping flow lives in `ConsumedViewModel.compute()`. Likewise `.quick` and `.topSide` remain as `ScanQuality` cases for the validation corpus but are not offered in the UI. Voice/dictated weight entry has been removed.

## How it works (pipeline)

This is the prose version; [ALGORITHM.md](ALGORITHM.md) carries the same pipeline with one worked plate taken through every step, every formula with its symbol and file:line, the constants, the data sources, the known limitations and the volume-bias audit.

The paper's Conclusion gives the algorithm in four steps, which map onto the eight below: (1) merge the sweep into a 3D model, name each food (the diner confirms) and estimate each food's volume — steps 1–4; (2) turn each volume into a weight with the food's density and combine it with a weight that the vision–language model guesses from a photo taken during the scan — step 5; (3) split the weight eaten (first weighing minus second) among the foods in proportion to those estimates, using only the volume that disappeared when food is left over, and holding a packaged food sold in pieces at pieces eaten × grams per piece — step 5; (4) look up each food's nutrients in USDA FoodData Central or on its label, counting only the edible part — steps 6–7. Its Methods works three plates through the split: rice + chicken eaten, scale 300 g, estimates 150 g and 126 g → 163 g and 137 g; apple + granola with leftovers, eaten volumes 108 cm³ × 0.82 and 125 cm³ × 0.47 → E = 89 g and 59 g, scale 124 g → 75 g and 49 g; the same plate plus three Oreos, scale 158 g → the cookies hold 3 × 11.3 = 34 g and the apple and granola split the remaining 124 g exactly as before.

1. **Capture** — ARKit LiDAR depth frames fuse into a world-registered point cloud (4 mm voxel grid, a newer point replacing the one already in its voxel, 300k point cap, depth clipped 5–80 cm). Only every 3rd ARKit frame is processed, only while tracking is `.normal`, and a frame is dropped rather than queued while the previous one is still processing — at most a third of ARKit's frame rate (about 20 Hz at 60 fps, the paper's figure). The rate is never measured, and the code comments disagree (~7 Hz in two places, ~3 Hz in another). Top and 45° keyframes are saved for visual-hull carving; the 45° one is the photo sent for identification.
2. **Identify** — Gemini names each food with a bounding box, a granularity flag, and an `inedible_parts` flag (pit/peel/shell/bone present); the user confirms/corrects. The confirm card can also set the food's nutrition from a USDA Branded row, a typed suggestion, a scanned Nutrition Facts label or a barcode (**Barcode mode** looks the code up in Branded Foods with no photo of the panel; **Label mode** reads the panel and grades its own legibility); the most recent choice wins and the losers stay on the card (`FoodResolution.overrideSource`, `FoodConfirmView.effectiveOverride`). The flag no longer drives the refuse correction (step 7). Its one remaining consumer suppresses hidden-fat attribution on composite objects — where Δρ measures the pit/shell rather than absorbed oil — but that code lives in `ResultsViewModel`, part of the unreachable single-meal UI noted above. In the shipping `ConsumedFlowView` path the flag is still parsed and carried on `FoodSegment`, and nothing consumes it.
3. **Segment** — Vision subject-lift masks + visual-hull carving isolate each food's points; the table plane is detected as a Y-histogram mode restricted to within 40 cm of the top of the scene, and per-item plate/junk sheets are shed iteratively with geometric guards (a cut is only kept if the footprint shrinks ≥15% and enough points survive, and shedding may never cut more than 22 mm above the item's original base).
4. **Volume** — in both shipping modes every food goes to `TopSideVolume` first, whenever a base plane was found: 60 slices across the item's longest direction, each slice's area its width × peak height × one shape factor φ per food (mean ÷ peak height, point-weighted over the slices, clamped to 0.5–1: about 1 for a flat top, π/4 ≈ 0.8 for a dome, 0.5 for a wedge), and a π/6 · L · W · H spheroid instead when the points say the item is round (widest well above its base, or tall, near-circular from above and domed). Only when that returns ≤ 0.5 cm³ does the chain fall back to mesh integration (≥ 150 triangles), then convex-hull-by-slices (an `is_granular` food or a `chbs` density row), then the height map; a food with fewer than 20 points, or one every estimator reads as ≤ 0.5 cm³, gets the plate's mean measured volume. A **support-base volume** (`volumeCM3PhotoOnly`) re-integrates from each item's own support surface — a ring of plate points 2–5 cm out from its footprint, or its own 5th-percentile floor − 8 mm when too little plate shows — bounded by the physical "slab clamp" (raising the base by *h* can remove at most footprint × *h* × 1.2 — the 20% is slack for tilt and grid quantisation). Despite its name it is not only for Photo Only: the weighed H2 split fuses it too (`ConsumedViewModel` calls `volumeSelector(usesScale: false)` for its fusion inputs), while the weighed leftovers hybrid, the V × ρ fallback, the label-pin volume fraction and served grams use the global-base volume (`volumeCM3`). Both are computed in **every** mode, so a weighted validation scan carries the scale ground truth and both volumes for the same item.
5. **Mass** — two independent estimates per item: geometry (volume × density prior) and a Gemini **portion estimate** (grams from the photo, inedible parts included). `PhotoOnlyFusion` blends them by inverse variance in log space, with a shared base-plane bias term, a trust gate (estimate ratio 0.6–1.6) and a physical plausibility check (portion ÷ volume must not exceed the food's density-band ceiling). The paper's Appendix writes the same rule as **E = g^a · ℓ^(1−a)**, with a = 0.92 inside the gate and 0.23 outside — the inverse-variance weights of σ_geometry 0.10 or 0.60 against σ_LLM 0.33 — and gives two examples: an apple scanned at 165 g and guessed at 150 g agrees, E = 164 g; granola at 60 g against 30 g does not, E = 35 g. When at least two foods on the plate have both a measured volume and a Gemini guess, the bias term finds the smallest non-negative excess of scanned volume over the volume each guess implies and subtracts it from those foods' volumes, never leaving less than 20% of a volume. The constants were tuned on the July–August 2026 pilot sessions (replays of 07/17–08/07), which the paper treats as a training set separate from its test meals, and are pinned by golden-vector tests. The density prior comes from a chain: the curated `FoodDensityDatabase.json` → FAO/INFOODS measured densities → Aqua-Calc (only with a RapidAPI key) → USDA cup/spoon portions → a category fallback (salad 0.25, soup 1.02, meat/fish 1.02, rice/grain 0.75, otherwise 0.90 g/cm³). Densities outside 0.1–1.4 g/cm³ from the FAO/INFOODS, Aqua-Calc and USDA tiers, or from a label serving, are rejected; the curated tier is not checked.
   - **With a scale**: the scale sets the *total* exactly; `ConsumedViewModel.weightedSplit` holds every counted label item at pieces × grams per piece, and `ConsumedViewModel.attribute` sets the *split* of the rest — by each item's before − after volume × density when leftovers match up (the leftovers hybrid, decided over those items' own keys), else proportional to the fused masses (H2), then to volume × density, then an equal split if every weight is zero (`attributeDetailed` reports which arm ran). With no counted label item it is the previous build's call exactly; with every item one, the label grams are scaled to the total. `PhotoOnlyFusion.allocate` and the `BayesianOptimizer` fallback exist only on the orphaned single-meal path.
   - **Without a scale**: the fused masses are the result, and consumed = before − after in mass space.
   - **Serving-anchored mass** (Branded/label items only): when the food's winning nutrition source has a **countable** serving ("3 COOKIES (34g)"), its grams are *pieces counted on the plate × grams per piece* (`ServingAnchoredMass`) — served from the before count; eaten from before − after (absent from the after scan, or the plate declared finished = all eaten; present but uncounted = the fused eaten fraction without a scale, or the before count × the share of its volume that is gone with one; on a weighted plate a failed after scan holds nothing). On a weighted plate that number is **held fixed** (`weightedSplit`, `labelPin`): the other foods share what is left of the scale total and keep their ratios to one another; if every food is counted the counts are scaled to the total, and if the counts add up to more than the scale measured they are shrunk to it, the other foods get 0 g and the counted rows warn. On a no-scale plate the other items do not move at all. A count that disagrees with **both** the geometry and the portion estimate by more than 2.5× is flagged ("Piece count looks off — check the pieces stepper"), never rejected.
   - **Serving-derived density**: a **volume-type** serving ("½ cup (55g)") implies the product's own density, serving g ÷ (count × ml) — accepted only in 0.1–1.4 g/cm³, and never from a serving printed in ml — which replaces the generic prior on both frames before anything reads it. Because the fusion's bias term is plate-wide, an anchored plate is fused twice (`ConsumedViewModel.fuseIsolatingDensitySwaps`): swapped items take the swapped plate, every other item the untouched one, so no unanchored fused mass moves.
   - **The gate**: all of this sits behind `ServingAnchoredMass.gate` — any item whose winning source has a serving. A plate with no Branded/label item computes byte-identical numbers to the previous build and makes no extra network call; an anchored plate makes one extra Gemini call per frame for the piece count, and a countable serving scanned on a weighted results row one more per frame, for that food only.
6. **Nutrition** — brand-aware resolution in `NutritionService.fetchNutrition(for:hint:)`. Two FDC searches run in parallel: the generic tiers (Foundation / SR Legacy / FNDDS) and **Branded Foods**. A `brandSignal` decides whether Branded rows are offered at all — an explicit hint from the confirm step (brand tapped, packaging seen), or a query word that appears in the Branded results' brand owner/name but in none of the generic descriptions ("oreo", "chobani" — never "chicken" via *Chicken of the Sea*). Without a signal the candidate list is the generic list exactly as before, so unbranded foods resolve identically; with one, the five best-overlapping Branded rows lead. Then the head-noun/preparation-aware token ranker picks, and the Gemini **row adjudication** step re-decides over the same merged list (Branded rows are labelled with their brand and the prompt says when a Branded row is legitimate; the model may still veto all candidates, which discards the deterministic pick too). When the databases don't line up with the name — a veto, or no head-noun match, or both searches empty — a **web search** runs: Gemini with Google Search grounding, asked for per-100 g figures with the source domain, accepted only if kcal agree with 4P + 4C + 9F within 25% or 15 kcal, whichever is looser — and a near-zero-energy row (under 5 kcal) only if its macros are near zero too (`NutritionData.atwaterPlausible`). Then CoFID (McCance & Widdowson 2021), then the hardcoded flagged estimate. A confirm-step override (Branded row, tapped suggestion, label scan or barcode — whichever was chosen last) bypasses all of this. Each profile carries its `NutritionSource` and detail for the Source caption and is persisted with the meal.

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

8. **Portion correction** — the results screen's slider rewrites one food's *consumed* grams (`ConsumedComponent.withConsumedMass`, `ConsumedViewModel.setConsumedMass`). Without a scale only that food's consumed macros are recomputed, from the nutrition profile and edible fraction it already had; served and leftover keep the scan's numbers, the headline consumed grams become the sum of the rows (every attribution path already makes the rows sum to the total), and leftover is clamped at zero per macro. **On a weighed plate** the scale reading is the total, so the slider instead *holds* that food's grams and re-runs the same `weightedSplit` that `compute()` ran, on the inputs it froze (`WeightedPlateContext`, `resplitWeightedPlate`): counted label foods keep their pieces, the other free foods absorb the change in their own ratio, and the headline stays the scale reading. The value is clamped to what the other held foods leave, *Reset* releases the hold, and the last free food (or a single-food plate) is locked (`portionLockReason`). The pipeline's own estimate is kept alongside so *Reset* and the 1× tick always mean the same thing (on a weighed plate a re-split moves the other foods' estimates with them, so only the food you moved reads as adjusted), and a label rescan after adjusting keeps the adjusted grams. Serving equivalents come from `ServingSize`, which parses the FDC `householdServingFullText` ("3 COOKIES", "ABOUT 15 CHIPS", "1 cup (240ml)") or the scanned label's serving line into a count and a unit, then formats pieces to the nearest half ("2½ cookies", "<½ cookie") and measures to a familiar fraction ("⅔ cup", "1½ cups"). For a countable serving the **Pieces eaten** stepper goes through `ConsumedViewModel.setPiecesEaten`: without a scale it writes grams = pieces, snapped to halves, × grams per piece through the slider's path; on a weighed plate it holds the food at that count and re-splits the rest. The count itself is a Gemini estimate (`PieceCountService`: the identified foods with their boxes and the label's own count; answers 0–500 rounded to the nearest half, index-aligned then matched by name, all nil on any failure; the sentinel key returns the serving count), made on the before and after frames of anchored plates, and the stepper is the correction. Without a scale a barcode or label scanned on the results screen after the plate was computed never moves the grams: it can only show the stepper, or the "rescan the plate to apply" badge for a volume-type serving. On a weighed plate a countable one is counted on the stored photos (that food only; *Save* waits) and the plate re-splits with the food held at the count — bit for bit what the confirm-card path gives for the same count; a rescan restating the serving or carrying only grams keeps the count, a different serving drops it first, and a volume-type serving leaves the food in the shared pool (`weightedRescan`, `finishLabelCount`).

All macro and calorie values are carried on a **tenths grid**: `MealMacros` rounds to 0.1 at construction and after every sum, and the UI prints one decimal. Nothing is truncated to a whole number.

Bundled data: `FoodDensityDatabase.json` (curated), `FAODensityDatabase.json` (FAO/INFOODS measured densities), `CoFIDNutrition.json`, `SRRefuse.json` (USDA SR-28 refuse fractions, 1,943 foods). The regeneration scripts (`scripts/convert_*.py`) and their raw sources under `datasets/` are kept locally and are not in the repository.

`BayesianOptimizer`, `PhotoOnlyFusion` (fusion + H2 allocation), `TopSideVolume`, `RefuseAdjustment`, the local support-base detector, the slab clamp, the USDA/CoFID matcher, the brand signal / candidate merge, label parsing and normalisation, the label-vs-barcode merge, web-search response parsing, the confirm screen's `resolve` step and its last-write-wins `effectiveOverride`, the label reader's clarity grade (`readingClarity`), the portion scale (`PortionScale`), serving-size parsing/formatting (`ServingSize`) and its countable / volume-type rules (`isCountable`, `derivedDensity`), the serving-anchor rules (`ServingAnchoredMass`), the weighted split with counted label items held fixed (`ConsumedViewModel.weightedSplit` / `labelPin` / `wantsHybrid` / `attribute` / `attributeDetailed`), the results-screen rescan rule (`weightedRescan`), the no-scale anchor overlay and the rest of the mass bookkeeping (`anchoredConsumedMasses` / `fuseIsolatingDensitySwaps` / `mergeResolution` / `massDiagnostics`), the `[Mass]`/`[Plate]`/`[Split]` formatter (`MassLog`, including `MassLog.splitLine`) and piece-count parsing (`PieceCountService.parseResponse`) are pure functions with unit tests; `WeightedResplitTests` drive the results-screen re-split itself (stepper, scan-and-count, slider hold, clamp, lock and reset) on ALGORITHM.md's worked plate. [ALGORITHM.md](ALGORITHM.md) §2.2 lists each formula with its symbol and file:line, and `AlgorithmDocWorkedExampleTests` holds its worked plate to the code. The fusion/allocation constants are pinned to golden vectors generated by the offline reference implementation `scripts/simulate_photoonly_fusion.py`, which also replays validation sessions as hard acceptance gates — never edit the Swift constants without regenerating both together. `MeshVolume`, `HeightMapVolume` and `ConvexHullBySlices` currently have **no** tests.

## Validation results

### Paper evaluation (128 meals)

These are the numbers to quote. They come from the manuscript's Experiments section and Appendix; table numbers are those of the current draft. The dataset is not in this repository, and the paper does not say which app build ran the meals.

**Design.** Only Photo + Weight was evaluated, on **128 meals — 40 two-item and 88 three-item** — of popular American foods (fried chicken, fries, macaroni and cheese), fruits, vegetables, baked goods and branded packaged foods such as Oreo cookies and belVita biscuits. SnapCalorie ran on all 128; Cal AI ran on 34 of the three-item meals. Branded foods' reference nutrient amounts come from their nutrition labels. For each meal, each method's estimated **meal total** of each nutrient is compared with the reference total.

- **Aggregate APE** = 100 × Σ |error| ÷ Σ reference across the paired meals — a ratio of sums, not a mean of per-meal percentages.
- **MAE** = mean absolute error per meal, in g for protein, lipids and carbohydrates and in kcal for energy.
- Differences are VizWeight minus the other app (negative = VizWeight more accurate), computed before rounding. 95% CIs use 50,000 paired bootstrap resamples; p-values are unadjusted two-sided paired randomization tests with 100,000 within-meal swaps.

Aggregate APE (Table 2):

| Nutrient | Other app | VizWeight | Difference (pp) | 95% CI (pp) | p |
|---|---|---|---|---|---|
| ***vs SnapCalorie, 128 meals*** | | | | | |
| Protein | 41.48% | 34.43% | −7.05 | [−18.09, 4.74] | 0.23339 |
| Lipids | 57.69% | **25.52%** | −32.17 | [−45.63, −18.18] | < 0.0001 |
| Energy | 37.97% | **19.95%** | −18.02 | [−24.90, −11.32] | < 0.0001 |
| Carbohydrates | 31.25% | **19.66%** | −11.59 | [−17.35, −6.08] | < 0.0001 |
| ***vs Cal AI, 34 meals*** | | | | | |
| Protein | 84.36% | **41.42%** | −42.95 | [−62.64, −23.44] | 0.00021 |
| Lipids | 102.48% | **16.14%** | −86.33 | [−103.95, −69.56] | < 0.0001 |
| Energy | 75.36% | **37.56%** | −37.80 | [−53.72, −22.42] | < 0.0001 |
| Carbohydrates | 54.86% | 56.87% | +2.02 | [−21.85, 25.22] | 0.87044 |

Mean absolute error per meal (Appendix Table A1):

| Nutrient | VizWeight | Other app | Mean difference | 95% CI | p |
|---|---|---|---|---|---|
| ***vs SnapCalorie, 128 meals*** | | | | | |
| Protein (g) | 2.58 | 3.11 | −0.53 | [−1.36, 0.35] | 0.23339 |
| Lipids (g) | **2.45** | 5.54 | −3.09 | [−4.46, −1.68] | < 0.0001 |
| Energy (kcal) | **63.56** | 120.97 | −57.41 | [−79.46, −35.72] | < 0.0001 |
| Carbohydrates (g) | **10.52** | 16.71 | −6.20 | [−9.17, −3.24] | < 0.0001 |
| ***vs Cal AI, 34 meals*** | | | | | |
| Protein (g) | **3.80** | 7.73 | −3.94 | [−6.05, −2.01] | 0.00021 |
| Lipids (g) | **1.73** | 10.96 | −9.23 | [−11.20, −7.32] | < 0.0001 |
| Energy (kcal) | **98.87** | 198.37 | −99.50 | [−140.85, −58.99] | < 0.0001 |
| Carbohydrates (g) | 18.74 | 18.08 | +0.67 | [−7.15, 8.36] | 0.87044 |

Aggregate APE by number of items (Appendix Table A2; no significance tests at this level):

| Meals | Method | Protein | Lipids | Energy | Carbohydrates |
|---|---|---|---|---|---|
| Two items (n = 40) | VizWeight | 29.57% | 46.97% | 20.33% | 15.29% |
| | SnapCalorie | 33.92% | 27.76% | 20.88% | 23.06% |
| Three items (n = 88) | VizWeight | 35.52% | 19.70% | 19.83% | 21.19% |
| | SnapCalorie | 43.17% | 65.83% | 43.15% | 34.12% |
| Three items with Cal AI (n = 34) | VizWeight | 41.42% | 16.14% | 37.56% | 56.87% |
| | SnapCalorie | 71.71% | 110.71% | 89.04% | 78.72% |
| | Cal AI | 84.36% | 102.48% | 75.36% | 54.86% |

The other 54 three-item meals (no Cal AI) came to 31.63 / 21.84 / 12.73 / 11.08% for VizWeight and 24.32 / 38.75 / 24.76 / 21.47% for SnapCalorie (protein / lipids / energy / carbohydrates). Appendix Tables A3–A5 list every meal's predicted totals and APE.

Read plainly: against SnapCalorie, weighed VizWeight is significantly more accurate for **lipids, energy and carbohydrates** on both metrics, and protein is not significantly different. Against Cal AI it is significantly more accurate for **protein, lipids and energy**, and carbohydrates is not (Cal AI's aggregate error was slightly lower). On the 40 two-item meals VizWeight's lipid error was higher than SnapCalorie's.

**Photo Only is not in these tables.** The paper says the photo-only variant had much larger errors than the weighed version, and larger than SnapCalorie's, which is why it proposes the weighed version. The current draft reports no photo-only numbers to back that (it cites Table A1, which has no photo-only column), and the sentence sits in a section the draft marks "Maybe to be deleted"; a with- versus without-weighing comparison on the same 128 meals is drafted but commented out.

### Pilot sessions (Jul–Sep 2026, historical)

This section and its two subsections cover the internal sessions and audits that came before the paper study. The fusion constants were tuned on the July–August sessions, so the paper treats them as a training set separate from its test meals. They were scored differently — per food in grams and per plate in calories, against SnapCalorie only — on older builds. Do not quote them as product accuracy.

Protocol: every food weighed individually on a gram scale before plating; the same plate measured with each app mode and with SnapCalorie (commercial baseline). Grams scored per food vs the scale; calories per plate vs Σ actual grams × (1 − SR-28 refuse) × hand-verified USDA rows. Raw data, extracted CSVs, and analysis workbooks live in `validation_data/`, which is kept locally and is not in the repository.

Pilot workbooks (all dated 08/21):

| Workbook | Question it answers |
|---|---|
| `082126_newest_build_viznutrition_data.xlsx` | End-to-end accuracy — the three top + 45° sessions (07/31, 08/07, 08/14) rescored on the August 2026 build. |
| `082126_combined_viznutrition_data.xlsx` | As-run: each session scored on the build it actually ran. |
| `082126_same_foodcodes_viznutrition_data.xlsx` | Portion estimation in isolation, with nutrition-row choice held fixed. |
| `082126_ALL_paired_tests_mean_median_P10_P90_sign.xlsx` | Paired significance tests over all three of the above. |

Every cell below is **median (P10, P90) of the absolute percentage error** — the 10th-to-90th span is an 80% interval on the *errors*, not a confidence interval on the median. The mean was dropped because plates with sub-gram actuals (one plate has 0.385 g of carbohydrate) let a single row dominate it.

August-build scoring, 07/31 + 08/07 + 08/14, 17 plates / 40 foods per arm:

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

Read plainly, for this pilot only: both app modes beat SnapCalorie on per-food grams, significantly. On plate calories the scale-anchored mode is clearly ahead of photo-only, and ahead of SnapCalorie on the permutation test but not on the sign test (n = 17); photo-only and SnapCalorie are indistinguishable on plate calories. The paper states, without numbers, that photo-only errors are larger than SnapCalorie's. On plate calories this pilot points the same way (median 26.5% vs 18.3%) but is not significant at n = 17; only on per-food grams, which the paper does not score, does photo-only beat SnapCalorie here.

Do not quote the fat column from these workbooks. 5 of the 17 plates have under 1 g of actual fat and 12 of the 51 fat rows sit at exactly −100% because the app reported whole grams and read 0 g, so the fat median measures how often a method zeroes out a sub-gram plate rather than portion accuracy. The whole-gram truncation has since been removed (macros are carried and displayed to 0.1 g), but **these workbooks were scored before that change** — the fat column will only become quotable after a rescore.

Other known limits:
- Identification wording is the largest uncontrolled error source (a "raw white egg" naming draw once matched the egg-*white* nutrition row, 45 vs 143 kcal/100 g).
- Contested reference rows move plate-calorie scores regardless of the app: bone-in lamb scored lean-only (~232 kcal/100 g) vs lean+fat (341) is a ~316 kcal swing on one rack; the 08/14 avocado ground truth is disputed (stated 258.6 g, two independent tare reconciliations imply ~210 g); brie's serving size was assumed 1 oz = 28 g, worth ±6.7% on every brie value.
- In the newest-build workbook, the 07/31 and 08/07 Photo + Weight rows are an **offline replay** of the August 2026 H2 split from recorded session outputs; their photo-only and SnapCalorie rows are as run, and only 08/14 was captured live on that build.
- The local `overleaf_paper/` draft (not in the repository) is an obsolete July draft, built against the July-only workbook (pre-fix code); its numbers match nothing here. The current manuscript is the one described under [Paper](#paper). `scripts/simulate_photoonly_fusion.py` also defaults to that same July workbook. Its 07/24 replay uses SnapCalorie per-item grams in place of the Gemini portion estimate, and its 07/17-style check is a Monte Carlo with simulated log-normal LLM error; its 07/31 replay (`session_0731`, which `PhotoOnlyFusion.swift:128-131` cites) uses recorded live Gemini grams for every meal except one, which uses SnapCalorie grams.

#### Volume-bias audit (2026-09-18, pilot data)

No validation session ever measured volume, so the only handle on the LiDAR estimator is *implied density* — actual grams ÷ the app's volume — compared with the density prior the app actually multiplied by. `scripts/audit_volume_bias.py` (kept locally with its workbook inputs and the three `audit_volume_bias_091826*.md` archives under `validation_data/`; none of them are in the repository) replays the app's density matcher over the workbooks, computes `ratio = actual ÷ (V × ρ_prior)` per row, and scores it on the **per-row geometric mean** (the per-item mean is printed beside it as a companion): *fine* only if the geo-mean is within [0.85, 1.15] overall and for every date × arm group with n ≥ 3, median |ratio − 1| < 25%, physically impossible implied densities (> 1.4 or < 0.1 g/cm³) < 5%, and every size bucket also within the band; *biased* otherwise. Only rows whose prior is credible (a head-noun-hit curated/FAO match naming the same food, literature, or a same-date app-implied value) enter the verdict table. As measured on 2026-09-18 (`validation_data/audit_volume_bias_091826.md`, Table 2):

| Run | Rows scored | Verdict, as measured | Size buckets (geo-mean, n) |
|---|---|---|---|
| Default (`082126_newest_build…`: 80 usable rows, 52 distinct) | **20 of 52 distinct rows, 13 items** | **BIASED** — per-row geo-mean **0.707** (per-item 0.776), median \|ratio − 1\| 0.46, impossible 3/20: **V × ρ over-estimates mass by 41%** | small < 50 cm³ **1.557** (n = 3, two physically impossible); medium 50–200 0.596 (n = 7); large ≥ 200 0.629 (n = 10) |
| `--all-sessions` (`081426_combined…`: 152 rows, 5 sessions) | 55 of 152, 27 items | BIASED — geo-mean **0.544**; the 07/17 top + side capture is far worse (0.324, n = 11) than the top + 45° captures | small 1.058 (n = 7, passes); medium 0.607 (n = 25); large 0.395 (n = 23) |
| `--head-noun-gate` (curated tier gated, sensitivity run) | 21 of 52, 14 items | BIASED — geo-mean **0.746** (per-item 0.835) | small 1.557 (n = 3); medium 0.700 (n = 8); large 0.629 (n = 10) |

Table 1 of the same archive is a separate finding: 27 of the 52 distinct rows got their prior from a *modifier-only* curated match, 21 of them `raw kiwi fruit` (0.97) through the bare token "raw" — see [Known gaps](#known-gaps). No estimator has been changed on the strength of this; the archives are the record, and ALGORITHM.md §2.7 gives a known-object calibration protocol to attribute the bias to a mechanism.

#### Google-sheet dataset (2026-09-18, pre-paper)

A 25-plate dataset, newer than the sessions above but older than the paper study, (three items per plate, both app modes plus a commercial baseline; no volume column) is what motivated serving anchoring. Sheets: [dataset](https://docs.google.com/spreadsheets/d/1z3UL0-eTRGZnL1EB08I6qRLVTCqI4vD4_GvLc6Iw_Ak) and [overleaf table](https://docs.google.com/spreadsheets/d/1JqFbWnKhuTI8GRBl_VNBnh-lyT5q56QpSlmap-QnBs0); local copies `validation_data/091826_google_sheet_dataset.xlsx` / `validation_data/091826_google_sheet_overleaf_table.xlsx` (untracked, like the other workbooks). Per-item gram error, packaged bakery items (bread, bagel, muffin, mini muffins — all countable label servings) against fruit:

| Mode | Class | n | mean APE | median APE | signed |
|---|---|---|---|---|---|
| Without Weight | bakery | 32 | **57.6%** | 23.1% | +43.8% |
| Without Weight | fruit | 43 | 20.7% | 20.6% | −11.1% |
| With Weight | bakery | 32 | **28.9%** | 14.7% | +21.2% |
| With Weight | fruit | 43 | 14.4% | 12.3% | −2.8% |

Worst rows: a chocolate-chip muffin at 1088 g against 132 g, bread at 146 g against 52, a bagel at 185 g against 91. Serving anchoring targets a no-scale bakery mean APE ≤ 20% and weighted ≤ 15% on this dataset; **no replay against these targets is recorded here** (the paper's 128-meal study includes counted packaged foods but gives no per-class breakdown), so the numbers above are the pre-anchoring baseline. On the weighed arm a counted label item is now held at exactly its count and the other foods share the rest of the scale reading, so a miscount moves the fruit beside it gram for gram: the replay has to score the fruit rows on mixed plates, not only the bakery rows. Weighed plates with no counted label item compute exactly as before.

## Known gaps

- The support-base correction is a **no-op for any food that reaches `ConvexHullBySlices`**: that estimator integrates from the cloud's own floor and takes no base plane, so the corrected and uncorrected volumes are identical and the slab clamp collapses to the identity. In the shipping modes few foods get there, because `TopSideVolume` runs first for every food whenever a base plane exists; a food falls through to `chbs` only when TopSide returns ≤ 0.5 cm³, the mesh reads ≤ 0.5 cm³ or has fewer than 150 triangles, *and* the food is flagged `is_granular` or its density row is tagged `chbs` — rice, grains, leafy salad, and the salad, rice/grain and catch-all fallbacks. The `density < 0.6` rule is not the general routing rule: it only synthesises an `algorithm` for densities derived from a bare number (`DensityDatabaseService.makeEntry`, used for the FAO/INFOODS, Aqua-Calc and USDA tiers). The curated `FoodDensityDatabase.json` tags each row by hand, and those tags cut across 0.6 in both directions — 12 of its 15 `chbs` rows sit at or above it (rice 0.73, pasta 0.78, corn 0.85, "mixed dish" 0.90, shrimp 1.04), while `bread slice` (0.33) and `cake` (0.55) are `voxel`. The catch-all `fallbackEntry` is also `chbs`, at 0.90, so a food that misses all four density tiers is eligible for the no-op too, unless its name hits the soup or meat/fish fallback, which are `voxel`.
- **The curated density tier collides on modifier words — not fixed.** `DensityDatabaseService.match` has no head-noun requirement, so "Raw <anything not curated>" scores 1 on the bare token "raw" and takes `raw kiwi fruit` (0.97, the longest tied term): 27 of the 52 distinct rows in the volume audit got a modifier-only prior that way, 21 of them the kiwi. By the same route any uncurated "Steamed X" lands on `broccoli cooked` 0.62 (alias "steamed broccoli" beats "steamed rice" on length) and any uncurated "Fried X" on `egg cooked` 1.03 (alias "fried egg"); the hit also silences the FAO tier. Requiring a head-noun hit on tier 1 changes weighted-plate splits, so it needs a validation replay before it ships. The paper's Methods state the rule this tier breaks ("A match must name the food itself"); see [Paper vs code](#paper-vs-code).
- **A barcode rescue keeps the discarded label's serving size — not fixed.** When a panel is unreadable and a passively-scanned barcode supplies the nutrition instead, `NutritionLabelService.merge` sets `servingSize: serving ?? b.serving` in both rescue branches, so the OCR'd serving wins over the database row's own and scales numbers it never came from. The fix is `b.serving ?? serving`, but it moves `anchorServing` and therefore mass, so it needs a validation replay before it ships; the review sheet flags the mismatch with a badge meanwhile.
- The piece count behind serving anchoring is an LLM estimate. It is only flagged — "Piece count looks off — check the pieces stepper" when it disagrees with **both** the geometry and the portion estimate by more than 2.5× — never rejected, and with the portion call failed there is only one reference, so it is never flagged at all. On a weighed plate a counted food is held at exactly its count, so a miscount moves every other food on the plate gram for gram (they share what the count leaves), and there is no tolerance: counted grams even 1 g over the scale reading send the other foods to 0 g, with the warning only on the counted rows. Anything weighed that is not food — packaging on the plate at the first weigh-in and gone at the second — likewise lands on the uncounted foods.
- Only a serving in whole pieces or a volume measure can anchor: an ounce-only serving ("2 oz", "1 bar" at 1 oz) derives no density and counts nothing, a serving printed in ml never derives a density (the ratio would be circular), and duplicate copies of one food on a plate never anchor. On a weighed plate only a *counted* countable serving holds a food: a volume-type serving only swaps the density (and one scanned on the results screen does not re-weight the split — the badge says to rescan the plate), a failed after scan holds nothing, and a plate whose only food is a counted label item takes the scale reading whatever the count. A results-screen re-split prints a fresh `[Split]` line but no new `[Mass]`/`[Plate]` lines.
- Every plate now prints one `[Mass]` line per food and one `[Plate]` line to the console (`MassLog`) — diagnostics only, but noisy in a tethered log.
- `FoodComponentResult.volumeCM3PhotoOnly` is documented as "0 when no correction was computed", but volumes are floored to 0.1 cm³ upstream, so the `> 0 ? … : …` fallbacks around it are unreachable.
- `HeightMapVolume`'s header comment says the ellipsoid fit is used as a *floor* ("we take the larger of the two estimates"); the code hard-replaces the height-map value when the shape gates pass.
- Only `FoodMatchService` (12 s) and `GeminiClient` (45 s default, 30 s from `WebNutritionSearchService`, 15 s from `PieceCountService`) set a request timeout. `FoodIdentificationService`, `PortionEstimationService`, `NutritionService` and `DensityDatabaseService` all use `URLSession.shared`'s 60 s default, and the two Gemini ones among them retry once, so a hung identify call can block a scan for roughly two minutes.
- That 12 s adjudication timeout is also **shorter than the model's typical latency** (gemini-3.6-flash with `thinkingLevel: "low"` measured at 1.8–35 s on identical requests), so the LLM row adjudication silently loses to the deterministic token pick on most calls. The token pick is sometimes badly wrong where adjudication would have corrected it — measured picks include "Apple, candied" (300 kcal/100 g) for `apple` and "Beverages, carbonated, orange" for `orange`.
- `NutritionService` caches per process and has no retry, so one transient USDA 5xx pins a CoFID row or a flagged estimate for the rest of the session.
- No CI. `DensityLookupTests.testAllCasesCoverFourModes` still asserts four `ScanQuality` cases, and nothing tests the list of modes actually offered.
- The brand/label work was written without a live check against the two external APIs: the Gemini grounding request shape (`tools: [{"google_search": {}}]`, citations under `groundingMetadata.groundingChunks[].web`) and the FDC Branded search fields (`brandOwner`, `brandName`, `gtinUpc`, `servingSize`, per-100 g `foodNutrients`) are from the published docs. `BrandedFoodService.lookup(gtin:)` verifies the returned row's own `gtinUpc` rather than trusting search rank, and tries the 13-digit (Vision), 12-digit and 14-digit spellings.
- Label values printed per 100 ml, or per serving with only an ml size, are treated as 1 g/ml and warned. A label with **no** metric serving size no longer dead-ends — the package arithmetic, a passively-scanned barcode, a USDA row you pick or a figure you type can supply the weight — but every one of those except the printed grams is a number the panel itself never stated, so the review sheet names the source in a warning. The household-measure × density route is deliberately **not** one of the tiers (see the curated-collision gap above), so "2 cookies" on an unbarcoded, unsearchable package still needs a typed weight.
- The identification prompt gained two fields (`is_packaged`, `brand_candidates`); name wording — the largest error source — may shift slightly against the pre-brand runs.
- A non-LiDAR iPhone can **install and run** the app, because no `UIRequiredDeviceCapabilities` value gates on LiDAR. Through build 7 it got the simulator's mock-capture placeholder, whose button fed `createMockFrame()` into the pipeline and produced a result from fabricated geometry. Build 8 replaces that with an unsupported-device screen ("This iPhone can't scan food") on the scan screen and on Today in place of the two mode buttons; History stays usable. Testers still on build 7 or earlier have the old behavior.
- The portion slider persists only the corrected grams and a `portionAdjusted` flag; the pipeline's original estimate is not saved, so History cannot show what the scan measured before the correction, and served/leftover in a saved meal still reflect the scan.
- Serving equivalents depend on free-text household servings — `householdServingFullText` is whatever the manufacturer typed ("3 COOKIES", "1 PACKAGE (2 BARS)", "1/4 cup dry"). Text the parser cannot read, or a serving with no metric mass, drops the caption back to plain grams and servings — and a serving that is neither whole pieces nor a volume measure anchors nothing.
- `scripts/` and `validation_data/` are not in the repository. That covers `simulate_photoonly_fusion.py`, the workbook builders, the paired-test scripts, the three `convert_*.py` dataset converters, `audit_volume_bias.py` and the audit's workbooks and archives. A fresh clone therefore cannot regenerate the golden vectors or the bundled datasets, and cannot re-run the audit.
- The app icon declares only the universal (light) appearance; iOS 18+ derives the dark and tinted variants automatically, and the black background makes the tinted derivation muddy.
- The weight card in the shipping flow is the single-meal flow's `WeightEntryCard`, and its caption still reads "Place all food on scale. Tare the plate first, then weigh your food…" (`WeightInputView.swift:145`). That contradicts the two-weighing protocol, where the plate must not be tared so that it cancels; on a tared plate the empty-plate reading would be 0 g, which the weigh-in will not accept.
- Three code comments are stale about which paths read the support-base volume and the portion estimate: `MealAnalyzer.swift:110-112` says weighted flows never read `photoVolumes`, `ConsumedViewModel.swift:734-737` (`volumeSelector`) says weighted flows keep the legacy volume, and `PortionEstimationService.swift:29-33` says the service is called only from `ResultsViewModel.calculateWithoutWeight`. All three feed the weighed H2 split in `ConsumedViewModel` (step 4).

### Limitations reported in the paper

- When the segmentation cannot tell food items apart, the app can fail to produce an estimate. When one food partly hides another during the scan, it still produces one, but the incomplete view can cost accuracy.
- The diner has to choose among food labels, and USDA often holds several entries for one name (hamburgers with different toppings, for example).
- The weighed workflow asks more of the diner than a single photo does: separate the foods, leave plate visible, confirm the labels and record two scale readings.
- The Nov 26 revision of the draft adds three more: lidar often sees through clear liquids and glass; a deep bowl's walls hide part of the food and the surface under it; and a thin layer such as a sauce is only a few millimetres tall, so its volume is unreliable.

### Paper vs code

The draft describes a few things differently from what the code does. The code is what this reference documents.

| Topic | Draft says | Code does |
|---|---|---|
| Scan start | The first tap starts the scan | Depth accumulates from when the scan screen opens; tap ① stores the overhead photo |
| Pose bands | Overhead within ~26° of vertical; angled view 37°–55° below horizontal | Those are `keyframeBands`, which only govern the passive photo refresh. The buttons unlock at ≥ 48.6° below horizontal (①) and at 26.7°–61.6° with 15,000 points (②) |
| Sweep length | 1.5–5 s, and "the app can accommodate any time in that range" | No timer and no duration check |
| Phone distance | 20–60 cm | Neither shown nor checked; only the 5–80 cm depth clip |
| The minute before eating | Mostly the confirmation tap plus network round trips for identification, portion estimation and nutrition lookup | Only identification runs automatically before eating; portion estimates and nutrition lookups run in `compute()` after the last weigh-in |
| Shape factor | The prose defines φ per slice; Algorithm 3 measures one φ from the food's points, with no clamp | One φ per food, as in Algorithm 3, point-weighted over the slices and clamped to 0.5–1 |
| Support surface | Ring of plate points, as part of the weighed system | The ring-based volume feeds the weighed fusion split; leftover plates and the fallbacks use the global-base volume |
| Density match | "A match must name the food itself" | True for nutrition-row ranking and the FAO/INFOODS, Aqua-Calc and USDA density tiers; only the curated tier has no head-noun requirement |
| Gemini's role | Used "for only two things": naming the foods and a second weight guess | Also USDA row adjudication, Nutrition Facts reading, the web-search fallback and piece counting (the draft's own Methods mention adjudication and counting) |
| What splits the scale reading | Section 3: "the lidar-derived food volumes"; Section 4.1's worked example: "the estimated relative food volumes" | On a finished plate, the fused estimates E (support-base volume × density combined with the Gemini guess). On a leftover plate, (volume before − volume after) × density, as in the Methods' Example 2. Plain V × ρ when no food has a portion estimate. A counted label food is held at pieces × grams per piece |
| Label density | ½ cup (55 g) → 0.47 g/cm³ | 55 g ÷ 118.3 mL = 0.465, displayed as 0.46 |

## Project layout

```
VizWeight/
├── App/            Entry point, tabs, color tokens (AppState itself is unused)
├── Models/         PointCloud, ScanQuality (capture modes + guidance copy),
│                   MealEntry/FoodComponent (SwiftData), nutrition types
│                   (NutritionSource provenance), FoodResolution (brand hint /
│                   overrides / the winning source), ServingSize (label serving →
│                   the "≈ 0.7 servings" spelling, countable / volume-type servings,
│                   ServingAnchoredMass)
├── Services/       LiDAR capture, food ID + portion estimation (Gemini),
│                   masks (Vision), density DB, nutrition (USDA/CoFID),
│                   FoodMatchService (LLM row adjudication), MealAnalyzer,
│                   GeminiClient (shared client for the new services),
│                   BrandedFoodService (USDA Branded: search + GTIN lookup),
│                   NutritionLabelService (label photo → per 100 g),
│                   WebNutritionSearchService (Gemini Search grounding fallback),
│                   PieceCountService (Gemini piece counts for label-anchored foods)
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
VizWeightTests/     390 tests across 15 files — 219 pre-brand, plus BrandedFoodTests (19),
                    FoodResolutionTests (87), NutritionLabelParsingTests (56) and
                    WebNutritionSearchTests (9); golden-vector pins for fusion/allocation,
                    ALGORITHM.md's worked plate (AlgorithmDocWorkedExampleTests) and
                    the opt-in networked PipelineScoringTests (RUN_SCORING=1)
scripts/, validation_data/, video/, overleaf_paper/
                    Local only (gitignored, not in the repository): dataset
                    converters and analysis scripts, ground-truth validation
                    sessions, the demo video, an obsolete July paper draft
                    (the current manuscript is not in the repository; see Paper)
ALGORITHM.md        The algorithm reference: worked plate, every formula with file:line,
                    constants, data sources, known limitations, calibration protocol
```
