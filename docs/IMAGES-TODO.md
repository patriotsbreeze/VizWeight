# Images still to drop in

Not linked from any page. Delete this file once every item is done.
GitHub Pages serves everything in `docs/`, so this file is public at
/VizWeight/IMAGES-TODO.md until it is deleted.

## Build 8 app screenshots (placeholders now)

Each slot needs three files in `img/`, cut from a portrait build 8 screenshot
(about 1179 x 2556): `-600.webp`, `-900.webp` and `-full.webp`.

    cwebp -q 80 -metadata none -resize 600 0 shot.png -o img/shot-NAME-600.webp
    cwebp -q 80 -metadata none -resize 900 0 shot.png -o img/shot-NAME-900.webp
    cwebp -q 80 -metadata none               shot.png -o img/shot-NAME-full.webp

| Slot | Screen | Used on |
|---|---|---|
| shot-scan | Top view before eating: Table Locked, Angle good, Capture Top View ready | index, step 1 |
| shot-confirm | Confirm each item with Raw Banana and Raw Red Apple, Scan barcode, Scan label, Looks Good | index, step 2 |
| shot-weigh | Weigh step with 359 g typed | index, step 3 |
| shot-leftovers | After-eating screen with the I ate everything button | index, step 4 |
| shot-answer | Results: 116 calories, 0.7 g protein, 27.5 g carbs, 0.3 g fat, banana and apple rows with sliders | index, step 5 |
| shot-consent | The Gemini question with Agree and continue | index, Get step 4; privacy, Your choices |
| shot-nolidar | "This iPhone can't scan food" on a non-Pro iPhone | support, #no-lidar |

After dropping them in:

- The copy says every screen comes from the banana and apple plate. If a
  screenshot shows other food or other numbers, change the copy to match.
- Check each `alt` text against what is really on screen. They were written
  ahead of time from the numbers above. Do not name colours you haven't checked.
- If the new files are not 600 x 1301 / 900 x 1952, update the `width` and
  `height` attributes on the `<img>` tags.
- Measure where the calories, the macro line and the first food row sit on
  `shot-answer` (as a % of its height) and set the `.y-NN` classes on the three
  callouts in index.html step 5 (add matching `.y-NN { top: NN%; }` rules in
  css/site.css; only `.y-14`, `.y-30` and `.y-46` exist now). Those three are
  guesses.
- Measure the screenshot's corner radius on the real PNG; `.shot img` uses
  `border-radius: 14% / 6.45%`.

## At launch (`data-launch="live"`)

- `img/app-store-badge-black.svg` and `img/app-store-badge-white.svg` from
  Apple's Marketing Resources (self-hosted, not hotlinked).
- `img/qr-app-store.svg` for https://apps.apple.com/app/id6811005278
  (CoreImage CIQRCodeGenerator, level M, 4-module quiet zone).
- Then set `data-launch="live"` on `<html>` in all four pages. That also shows
  the get box on phones and tablets (it is hidden below 1024px before launch). In index.html,
  uncomment the badge and QR block in the get box (marked `LIVE:`) and the
  `apple-itunes-app` meta in the head. They are commented out because browsers
  fetch hidden images too, which would 404 before the files exist.
- Test the badge link and the QR code on a real iPhone.
