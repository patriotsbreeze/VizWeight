# VizWeight

VizWeight is an iPhone app that estimates what you ate at a meal.
You scan your plate with the phone's 3D sensor before you eat.
After the meal, you scan what is left.
The app then shows the calories, protein, carbs and fat in the food you ate.
VizWeight is made for adults.

Estimates only, not medical advice.

## Get it from the App Store

This is the easiest way to get VizWeight.
Apple said yes, so VizWeight is in the App Store now.
It's free. Get it here:
<https://apps.apple.com/app/id6811005278>

Or open the App Store on your iPhone and search for **VizWeight**.

The VizWeight website has help and the privacy policy:
<https://patriotsbreeze.github.io/VizWeight/>

## Will it work on my phone?

VizWeight needs an iPhone with a LiDAR Scanner.
LiDAR is a small sensor next to the cameras on the back.
It measures how far away things are.
That lets the app measure your food in 3D.

Your iPhone has LiDAR if both of these are true:

- Its name has the word "Pro" in it. "Pro Max" counts too.
- Its number is 12 or higher.

So an iPhone 12 Pro or iPhone 17 Pro Max will work.
An iPhone 15 or iPhone 16 Plus will not.

Some new iPhones do not have LiDAR either.
These are the iPhone 16e, iPhone 17, iPhone 17e, iPhone Air and iPhone Duo.

To find your model, open **Settings > General > About**.
Look at the line called **Model Name**.

Your iPhone also needs iOS 17 or newer.
The app needs the internet to name your foods.

## Build it yourself

You can build VizWeight from this code and put it on your own iPhone.
It costs nothing.

### What you need

- A Mac. Xcode, the app you build apps with, only runs on a Mac.
- Xcode. It is free in the Mac App Store. It is a big download, so you need lots of free space.
- An iPhone with LiDAR. See the section above.
- A cable that connects your iPhone to your Mac.
- A free Apple Account. This is the same account you use for the App Store or iCloud.
- About an hour.

### Step 1. Install Xcode

1. Open the App Store on your Mac.
2. Search for **Xcode** and install it.
3. Open Xcode once. If it asks to install more parts, such as iOS, say yes.

Use the newest Xcode your Mac can run.
If your iPhone has a newer iOS than your Xcode knows, update Xcode.

### Step 2. Download the code

Pick one of these two ways.

- **Download a ZIP file.** On this GitHub page, click the green **Code** button. Then click **Download ZIP**. Double-click the ZIP file to unzip it.
- **Use GitHub Desktop.** This is a free app from GitHub. Choose **File > Clone Repository**, then click the **URL** tab. Paste `https://github.com/patriotsbreeze/VizWeight` and click **Clone**.

GitHub Desktop makes it easy to get updates later.
With the ZIP file, you download it again to update.

### Step 3. Open the project

Open the folder you downloaded.
Double-click the file `VizWeight.xcodeproj`.
It opens in Xcode.

### Step 4. Make your settings file

The app reads its settings from a file called `APIConfig.swift`.
That file is not in the download, so you make it from a template.

1. In Finder, open the folder `VizWeight`, then the folder `Config` inside it.
2. Click `APIConfig.template` once. Then choose **File > Duplicate**.
3. Rename the copy to `APIConfig.swift`. If your Mac asks about the name change, click **Use .swift**.

If you like using Terminal, this command does the same thing.
Run it from the folder you downloaded.

```bash
cp VizWeight/Config/APIConfig.template VizWeight/Config/APIConfig.swift
```

**Practice mode.**
You can leave the new file as it is.
Then the app runs in practice mode.
It shows the same sample foods on every plate.
You can try out the app without signing up for anything.

**Real food names.**
To name the real foods on your plate, you need two free keys.
A key is a long code that lets the app use an online service.

- A Gemini key from [Google AI Studio](https://aistudio.google.com/apikey).
  Gemini is the Google AI that names the foods in your photo.
- A USDA FoodData Central key from the [sign-up page](https://fdc.nal.usda.gov/api-key-signup/).
  FoodData Central is the U.S. food list that gives the nutrition numbers.

Next, open `APIConfig.swift` in Xcode.
Put your Gemini key where it says `YOUR_GEMINI_KEY_HERE`.
Put your USDA key where it says `YOUR_USDA_API_KEY`.
Keep the quote marks around each key.
Leave the other lines alone.

Keep your keys private.
Do not share this file or post it online.
This project is set up so the file never gets uploaded to GitHub.

### Step 5. Set up signing

Xcode needs your Apple Account to put apps on your iPhone.

1. In Xcode, choose **Xcode > Settings**. Click **Apple Accounts**. In older Xcode it is called **Accounts**.
2. Click the **+** button and sign in with your Apple Account.
3. Close Settings. In the list on the left, click **VizWeight** at the very top. It has a blue icon.
4. Under **Targets**, click **VizWeight**. Then click the **Signing & Capabilities** tab.
5. Turn on **Automatically manage signing**.
6. Set **Team** to your name with "(Personal Team)" after it.
7. Find **Bundle Identifier**. Change it to a name that only you would use, like `com.yourname.vizweight`.

The Bundle Identifier is the app's ID.
It starts as `com.patriotsbreeze.viznutrition3.scanner`.
That ID belongs to someone else's team, so Xcode can't use it for you.
Use only letters, numbers, dots and dashes in your new one.

### Step 6. Turn on Developer Mode

Developer Mode lets your iPhone run apps that you build.

1. Plug your iPhone into your Mac. Enter your passcode so the iPhone is open.
2. If the iPhone asks "Trust This Computer?", tap **Trust**.
3. On the iPhone, open **Settings > Privacy & Security > Developer Mode**.
4. Turn it on. The iPhone will restart.
5. After it restarts, tap **Turn On** and enter your passcode.

Can't find Developer Mode?
Do Step 7 once, then come back.
The switch shows up after Xcode tries to use the phone.

### Step 7. Run the app

1. At the top of the Xcode window, find the device menu. It is next to the word VizWeight.
2. Pick your iPhone from that menu.
3. Click the **Run** button. It looks like a triangle. You can also press Command-R.
4. If Xcode asks to pair with your iPhone, click **Pair**. Then tap **Trust** on the iPhone.
5. Wait. The first build can take a few minutes.

### Step 8. Trust the developer on your iPhone

The first time, your iPhone may say "Untrusted Developer."
It will not open the app until you trust it.

1. On the iPhone, open **Settings > General > VPN & Device Management**.
2. Under **Developer App**, tap your Apple Account email.
3. Tap **Trust**. Then tap **Trust** again.

Your iPhone needs the internet for this step.
Now open VizWeight from your Home Screen.

### After 7 days

With a free Apple Account, apps you build stop opening after 7 days.
This is Apple's rule.
To fix it, plug in your iPhone and click **Run** in Xcode again.

## If something goes wrong

| What you see | What to do |
|---|---|
| "Untrusted Developer" | Trust your Apple Account on the iPhone. See Step 8. |
| "Failed to register bundle identifier" | That app ID is taken. Change the Bundle Identifier to a new one. See Step 5. |
| "No Account for Team" or another signing error | Pick your own Personal Team. See Step 5. |
| "Developer Mode disabled" | Turn on Developer Mode and let the iPhone restart. See Step 6. |
| Your iPhone is "not available" in Xcode | Enter your passcode on the iPhone. Make sure it trusts your Mac. If your iPhone has a newer iOS than Xcode, update Xcode. |
| "Maximum number of apps for free development profiles" | A free account can only have 3 apps you built on one iPhone. Delete one you don't use. |
| "Build input file cannot be found" with `APIConfig.swift` in it | The settings file is missing. Do Step 4. |
| The app says it can't scan food | Your iPhone has no LiDAR. See "Will it work on my phone?" above. |
| The app stopped opening after a week | The 7 days are up. Click Run in Xcode again. |

## For developers

- [TECHNICAL.md](TECHNICAL.md) explains how the app works. It also has setup details and test results.
- [ALGORITHM.md](ALGORITHM.md) has every formula, with the file and line it lives in.
- Never run `xcodegen`. The `VizWeight.xcodeproj` file in this repo is the real project. Running `xcodegen` would remove the test target.

To run the tests, use this command:

```bash
xcodebuild test -project VizWeight.xcodeproj -scheme VizWeight -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

## The prompt that estimates weight from a photo

VizWeight guesses each food's weight in two ways.
One uses the 3D scan. The other uses a photo.
For the photo, the app sends Gemini the 45-degree picture and this prompt.

The app fills in the parts in `<angle brackets>` for each food on the plate.
A "bbox" is the box around that food in the photo.

```text
You are a portion-size estimation expert. The foods in this image have already been identified. Estimate the WEIGHT IN GRAMS of each listed item as served, using visual cues: plate/utensil size, item dimensions relative to the plate, typical serving sizes, and food type. Estimate the TOTAL mass of the item as it sits on the plate, INCLUDING any inedible parts that are present: pits, stones, peel, shells, and bones (e.g. a whole avocado includes its skin and seed; bone-in ribs include the bone). Do not re-identify the foods; use the names given.

Items (bbox is [y1, x1, y2, x2] in 0-1000 image coordinates):
<number>: <food name>, bbox [<y1, x1, y2, x2>]

For EACH listed item return a JSON object with:
- "index": integer, the item number from the list above
- "name": string, the name exactly as given
- "grams": number, your best single estimate of the item's weight in grams
- "grams_low" / "grams_high": numbers, a range you are ~90% confident contains the true weight

Return ONLY a valid JSON object: {"portions": [{"index": 0, "name": "...", "grams": 150, "grams_low": 100, "grams_high": 220}, ...]} with exactly one entry per listed item, in the listed order. No markdown, no explanation.
```

The app uses the `grams` number as the photo's guess.
The prompt is in [PortionEstimationService.swift](VizWeight/Services/PortionEstimationService.swift).
[ALGORITHM.md](ALGORITHM.md) shows how the two guesses are combined.

## Privacy

Your saved meals stay on your iPhone.
To see what the app sends online and why, read the [privacy policy](https://patriotsbreeze.github.io/VizWeight/privacy.html).

## Credits

Nutrition data comes from USDA FoodData Central.
U.S. Department of Agriculture, Agricultural Research Service. FoodData Central, 2019. [fdc.nal.usda.gov](https://fdc.nal.usda.gov/).
