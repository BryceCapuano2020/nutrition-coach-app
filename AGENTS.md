# NutritionCoachApp

**FIRST: Read `README.md` for architecture overview before making any changes.**

## General
- Keep the project simple, clean, and flexible.
- Ask for clarification when requirements are unclear. Do not guess if high level intent is ambiguous.
- Keep solutions minimal — don't add features, error handling, or abstractions beyond what's asked.
- At the end of a successful development session, tell the user how to test the feature(s) built.

## Git
- The project uses git with a GitHub remote.
- **Live/iterative changes** (features, refactors, docs): commit directly to `main` and push.
- Commit messages: imperative mood, lowercase, concise (e.g. `add trend chart`, `fix crash on special chars`).

## Reference Project
The original Telegram bot lives at `the original Telegram bot repository`.
It is the source of truth for business logic, prompts, and architecture decisions.
Read it for reference; do not modify it.

## Project Structure
- `./` — Xcode project root
- `NutritionCoachApp/` — all source files
  - `Config.swift` — UserDefaults-backed config (managed backend URL, install ID, tester label, debug model overrides, onboarding flag)
  - `Models/Records.swift` — GRDB model structs: FoodLog, WorkoutLog, WeightLog, ConversationMessage, ConversationSummary, NutritionCache, SavedRecipe
  - `Models/AppDatabase+*.swift` — CRUD split by domain (FoodLog, Conversation, Weight, Workout, NutritionCache, SavedRecipe, Schema)
  - `Services/LLMService.swift` — chatRespond (native tool calling), estimateNutrition, validateNutrition, summarize, rewriteRoutine; all prompts + tool schemas live here
  - `Services/NutritionService.swift` — orchestrates NutritionCache → LLM fallback
  - `Services/OpenFoodFactsService.swift` — OFF barcode/name search
  - `Services/UserDataService.swift` — targets, profile, notes, weight, insights, adherence/workout summaries, goals (TXT files in Documents/user_data/); `loadGoals()`/`saveGoals()` read/write `goals.txt` (sodium_mg_max, fiber_g_min, alcohol_g_max, caffeine_mg_max)
  - `Services/ProactiveAgent.swift` — rule-based pattern detection; no LLM calls; surfaces insights on app open via ChatViewModel.runProactiveChecks()
  - `Services/NotificationService.swift` — local notifications
  - `ViewModels/ChatViewModel.swift` — main state: message processing, action execution, history, summarization
  - `Views/ChatView.swift` — main chat UI
  - `Views/TodayView.swift` — today's food log summary
  - `Views/OnboardingView.swift` — first-launch profile setup
  - `Views/MessageBubble.swift` — chat bubble component

## Architecture: Single-Call Chat with Native Tool Use
`LLMService.chatRespond()` makes one call to `chatModel` with `tool_choice: auto` and 12 registered tools.
The model returns natural text + zero or more tool calls in a single response.
`ChatViewModel.executeSingleTool()` dispatches each tool call silently after the natural text is shown.

## Tech Stack
- Swift / SwiftUI, iOS 17+
- GRDB (Swift Package Manager) for SQLite
- URLSession for all network calls (managed backend proxy, OpenFoodFacts)
- Config stored in UserDefaults (no on-device third-party API keys in tester builds)
- User data files (targets.txt, profile.txt, insights.txt, workout_routine.txt, goals.txt, conversation_log.txt) in `Documents/user_data/`
- `goals.txt` auto-included in the chat system prompt via `loadUserContext()`; blank key = disabled limit
- `conversation_log.txt` appended on every `AppDatabase.saveMessage()` call — format: `[YYYY-MM-DD HH:mm] role: content`; retrieve via Xcode Devices → Download Container

## Build & Run
- Open `NutritionCoachApp.xcodeproj` in Xcode
- Select an iPhone simulator (iOS 17+)
- Cmd+R to build and run
- On first launch: complete onboarding with an invite code, then use Profile → Diagnostics for install/build details

## Testing Notes
- As of 2026-03-15, `./scripts/test-fast.sh` succeeds end to end and is the preferred local validation path.
- `scripts/test-fast.sh` auto-resolves a simulator destination, runs `xcodebuild build-for-testing`, then runs `xcodebuild test-without-building`.
- If the script fails before printing build output, inspect simulator destination resolution first; the current script guards the no-match case explicitly.
- When running tests from Codex, prefer the stable approved command form `/bin/zsh -lc "./scripts/test-fast.sh > /tmp/test-fast.log 2>&1; rc=$?; tail -n 120 /tmp/test-fast.log; exit $rc"` and avoid inventing new shell wrappers for the same script unless the user asks.
- If `test-fast.sh` is blocked by unrelated test-target failures or derived-data/package resolution issues, use this fallback compile check from Codex to validate the app target still builds: `/bin/zsh -lc "DESTINATION=$(xcodebuild -project NutritionCoachApp.xcodeproj -scheme NutritionCoachApp -showdestinations 2>/dev/null | rg -o 'platform:iOS Simulator,id:[^}]+' -m 1 | head -n 1); if [[ -z \"$DESTINATION\" ]]; then DESTINATION='platform=iOS Simulator,name=iPhone 17,OS=26.3.1'; fi; xcodebuild build -project NutritionCoachApp.xcodeproj -scheme NutritionCoachApp -destination \"$DESTINATION\" 2>&1 | rg -n 'error:|failed'"`.

## Observability
- Dashboard base URL: `https://your-worker.example.workers.dev/dashboard`
- Access it with the shared key query param (set with `wrangler secret put DASHBOARD_KEY`, never committed), for example: `curl "https://your-worker.example.workers.dev/dashboard?key=<DASHBOARD_KEY>"`
- When inspecting token usage or errors, prefer the dashboard over guessing from local logs because it shows request counts, latencies, tool usage, model errors, and token totals.

## Models (via Config.swift / UserDefaults)
- Chat model: `google/gemini-3-flash-preview`
- Sub/parser model: `google/gemini-2.5-flash-lite`
- Debug builds can override both in Profile → Diagnostics

## NutritionCache
- SQLite table (`nutritionCache`) with unique key on (foodName, quantity, unit)
- `NutritionService` checks cache first, then falls back to LLM estimation
- Cache is populated after any successful lookup
