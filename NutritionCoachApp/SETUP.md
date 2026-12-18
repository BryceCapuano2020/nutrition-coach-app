# NutritionCoachApp — Xcode Setup

## Create the Xcode Project

1. Open Xcode → **File → New → Project**
2. Choose **iOS → App**
3. Settings:
   - Product Name: `NutritionCoachApp`
   - Interface: `SwiftUI`
   - Language: `Swift`
   - Minimum Deployments: `iOS 17.0`
4. **Save location: choose the `NutritionCoachApp/` folder** (the one containing these files)
5. Xcode will create `NutritionCoachApp.xcodeproj` inside the folder

## Add Files to Project

1. In Xcode's project navigator, **delete** the auto-generated:
   - `ContentView.swift`
   - `NutritionCoachApp.swift` (the generated one — we have our own)
   - `Assets.xcassets` (keep this one, we need it)
2. Right-click the `NutritionCoachApp` group → **Add Files to "NutritionCoachApp"**
3. Select all `.swift` files from the folder (including subfolders: Models/, Services/, ViewModels/, Views/)
4. Check **"Copy items if needed"** → **Add**

## Add GRDB via Swift Package Manager

1. **File → Add Package Dependencies**
2. URL: `https://github.com/groue/GRDB.swift`
3. Dependency Rule: **Up to Next Major Version** from `7.0.0`
4. Click **Add Package** → select **GRDB** → **Add to Target**

## Build & Run

1. Select an iPhone simulator (iOS 17+)
2. **Cmd+R** to build and run
3. On first launch: enter your tester invite code and basic profile info
4. Start chatting!

## Required Capabilities

In the target's **Signing & Capabilities** tab:
- No special capabilities needed for the core features
- (Optional) Add **Push Notifications** if you want background notification delivery

## Notes

- Tester builds use managed backend credentials; no third-party API keys are entered on-device
- All food/conversation data is in the app's local SQLite database
- User data files (targets, profile, notes, weight) are in the app's `Documents/user_data/` directory
- Only network calls: managed backend proxy (chat) and OpenFoodFacts (nutrition lookup)
