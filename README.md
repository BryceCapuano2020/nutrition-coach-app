# NutritionCoachApp Architecture

An iOS nutrition coaching app powered by LLMs, built with Swift/SwiftUI and GRDB.

**Repo**: https://github.com/BryceCapuano2020/nutrition-coach-app

Firebase: copy `GoogleService-Info.plist.example` to `NutritionCoachApp/GoogleService-Info.plist` and fill in your own values.

## Overview

The app has two food entry surfaces: a **Coach chat panel** (LLM with tool use) and a lighter **Describe/Camera flow** (parse → resolve → review). The main screen is a food log list (`FoodLogRootView`) with swipe-in panels for both.

## Tech Stack

- **Language**: Swift, iOS 17+
- **UI**: SwiftUI
- **Database**: GRDB (SQLite) for food logs, workouts, conversations, nutrition cache, saved recipes
- **Networking**: URLSession via `BackendService`
- **LLM Provider**: OpenRouter via a managed backend proxy (debug builds can override models locally)
- **External APIs**: USDA FoodData Central, OpenFoodFacts
- **Storage**: UserDefaults for config, TXT files for user data in `Documents/user_data/`

## Directory Structure

```
NutritionCoachApp/
├── Config.swift                 # UserDefaults-backed config (backend URL, install ID, tester label, model overrides, onboarding flag)
├── Models/
│   ├── Records.swift            # GRDB model structs: FoodLog, WorkoutLog, WeightLog, ConversationMessage, ConversationSummary, NutritionCache, SavedRecipe
│   ├── SharedTypes.swift        # Shared enums: MealTime, NutritionSource, MealTime.ordered
│   ├── DateHelpers.swift        # DateFormatter singletons (ymd, etc.)
│   ├── AppDatabase+Schema.swift # DB setup, migrations, AppDatabase.shared singleton
│   ├── AppDatabase+FoodLog.swift
│   ├── AppDatabase+Conversation.swift  # Also appends to conversation_log.txt on every saveMessage()
│   ├── AppDatabase+Weight.swift
│   ├── AppDatabase+Workout.swift
│   ├── AppDatabase+NutritionCache.swift
│   └── AppDatabase+SavedRecipe.swift
├── Services/
│   ├── BackendService.swift     # URLRequest builder, auth headers, error parsing
│   ├── LLMService.swift         # All prompts, tool schemas, chat/estimate/validate/summarize/describe functions
│   ├── DescribeService.swift    # Describe flow: parse text or image → resolveNutrition()
│   ├── NutritionService.swift   # Orchestrates Cache → USDA → OpenFoodFacts → LLM fallback
│   ├── NutritionConstants.swift # computeCalories(), unit conversions, gram conversion table
│   ├── USDAService.swift        # USDA FoodData Central search with scoring
│   ├── OpenFoodFactsService.swift # OFF name search + barcode lookup
│   ├── UserDataService.swift    # Targets, profile, notes, weight, goals, insights, adherence/workout summaries
│   ├── ProactiveAgent.swift     # Rule-based pattern detection; surfaces insights at next session
│   └── NotificationService.swift
├── ViewModels/
│   ├── ChatViewModel.swift      # Coach chat state: message processing, tool execution, history, summarization
│   ├── FoodLogger.swift         # Static helpers: mealTimeForHour, fmtTotals, macroWarnings, friendlySource
│   └── QueryExecutor.swift      # Executes query_data tool calls against the DB
└── Views/
    ├── FoodLogRootView.swift    # Root layout: FoodLogView + swipe-in Coach panel + swipe-in Profile panel
    ├── FoodLog/
    │   ├── FoodLogView.swift    # Log list + New / Describe / Camera / Scan action buttons
    │   ├── DescribeFoodSheet.swift  # input → loading → reviewMulti / singleItem state machine
    │   ├── NewLogSheet.swift    # Manual entry / prefill / edit sheet
    │   └── IngredientPickerSheet.swift
    ├── Coach/
    │   ├── CoachPanelView.swift # Swipe-in coach chat panel
    │   ├── ChatComposer.swift   # Text input + camera/send buttons
    │   └── ChatMessageList.swift
    ├── Shared/
    │   └── ScannerComponents.swift  # CameraPicker, BarcodeScannerView, ImageCompression
    ├── ProfileView.swift        # Daily goals, 90-day trend chart, profile/routine editing
    ├── GoalsEditView.swift      # Full goals editor: macros + secondary limits
    ├── TrendChartView.swift     # Full-screen trends view with multiple chart cards
    ├── Charts/                  # Individual chart components
    ├── APISettingsView.swift    # Diagnostics + backend status
    ├── NutritionCacheView.swift
    ├── SavedRecipesView.swift
    ├── LogWeightView.swift
    ├── WorkoutRoutineEditView.swift
    ├── OnboardingView.swift
    ├── MessageBubble.swift
    ├── SharedViewComponents.swift  # MacroRow, etc.
    └── TrendChart.swift         # Reusable Swift Charts component
```

## Food Entry Flows

There are three ways to log food, each with a different depth of LLM involvement:

### 1. Coach Chat (heavy)
Swipe right to open the Coach panel → type a message → `ChatViewModel.send()` → single `chatModel` call with 17 tools → natural text reply + tool calls → DB updates.

Use for: corrections, multi-meal logging, coaching conversation, recipe management.

### 2. Describe (lightweight)
Tap **Describe** in the food log → type what you ate → `DescribeService.describe(text:)`:
1. `LLMService.parseFoodDescription()` — sub-model parses text into `[(name, qty, unit)]` array
2. `DescribeService.resolveNutrition()` — parallel `NutritionService` lookups (Cache → USDA → OFF → LLM)
3. Single item → `NewLogSheet(prefill:)` for review; multiple items → editable multi-item review with "Log All"

### 3. Camera (lightweight)
Tap **Camera** → take photo → `DescribeFoodSheet` opens with the photo thumbnail. Optionally add context text (e.g. "large portion, extra cheese") → `DescribeService.describe(text:imageData:)`:
1. `LLMService.parseFoodWithImage()` — sub-model identifies food from the image, incorporates any context text
2. Same `resolveNutrition()` pipeline as Describe
3. Same single/multi review UI

**Barcode scan** (`OpenFoodFactsService.lookupBarcode()`) goes directly to `NewLogSheet(prefill:)`, bypassing LLM entirely.

## Core Architecture

### Chat + Tool Calling

`LLMService.chatRespond()` makes a single call to `chatModel` with `tool_choice: auto` and 17 registered tools. The model returns a natural language reply and zero or more tool calls. `ChatViewModel.executeSingleTool()` dispatches each.

```
User Input → ChatViewModel.send()
    ↓
Build context (today's logs, user data, summaries — lazy-loaded)
    ↓
LLMService.chatRespond() → natural text + []LLMToolCall
    ↓
Display natural text immediately
    ↓
For each tool call: executeSingleTool() → update DB / user files
```

### Available Tools

| Tool | Description |
|---|---|
| `log_food` | Log one or more food items with optional parent dish name |
| `replace_meal` | Wipe a meal slot and re-log from scratch |
| `reset_day` | Nuclear: wipe all of today's logs and re-log |
| `delete_food` | Delete specific items or the most recent log |
| `correct_nutrition` | Scale macros to a calorie target, or override specific macro fields |
| `set_targets` | Set daily nutrition targets per day of week |
| `update_profile` | Update profile fields (age, goal, activity level, etc.) |
| `query_data` | Query daily totals or food frequency for days prior to today |
| `log_workout` | Log a workout session |
| `log_weight` | Log body weight in lbs |
| `update_routine` | Edit the workout routine file |
| `manage_cache` | View, update, or delete nutrition cache entries |
| `manage_recipe` | Save, log (with optional scale), or delete named recipes |
| `save_insight` | Persist a durable coaching insight to `insights.txt` |

## Nutrition Lookup Pipeline

`NutritionService.getNutrition()` resolves macros in this order:

1. **NutritionCache**: Exact match on `(foodName, quantity, unit)` → same-unit scale → cross-unit scale
2. **USDA**: FoodData Central search. Uses `LLMService.pickUSDAMatch()` (sub-model) when top result is uncertain. Skipped for branded/restaurant/ethnic dishes.
3. **OpenFoodFacts**: Packaged goods fallback. Also supports `lookupBarcode()` for direct UPC/EAN lookup.
4. **LLM Estimate**: Last resort using `subModel` with online search plugins.
5. **Error**: Return zeros if all fail.

All successful USDA and OFF lookups are written to the cache.

## Context Sent to the Chat

`LLMService.buildChatSystem()` constructs the system prompt per call:

- **Always included**: instructions, user profile/notes/insights/goals, current time, weekly targets, saved recipes
- **Lazy-loaded (workout/weight keywords)**: 7-day adherence summary, workout log, weight trend
- **Lazy-loaded (history keywords)**: recent conversation summaries
- **Today's intake**: full per-item breakdown passed as `recentSummary`

Chat history sent per call: last **10** messages (6–8 for compact tool-set calls).

## Services

### LLMService

All prompts live here. Key functions:

- `chatRespond()` — full chat call with all tools
- `parseFoodDescription()` / `parseFoodWithImage()` — lightweight food parsers for the Describe/Camera flows
- `pickUSDAMatch()` — sub-model selects best USDA candidate
- `estimateNutritionBestEffort()` / `estimateNutritionBatch()` — LLM fallback nutrition estimation
- `validateNutrition()` — cross-checks USDA/OFF results for plausibility; preserves `src=label` items
- `summarizeConversation()` — compresses old messages to 2-3 sentences
- `rewriteRoutine()` — edits workout routine file in-place

### UserDataService

Manages TXT files in `Documents/user_data/`:

- `targets.txt` — daily targets (kcal, protein, carbs, fat) per day of week
- `profile.txt` — user profile fields
- `notes.txt` — timestamped coaching notes (last 50 lines)
- `workout_routine.txt` — free-form routine, edited by `update_routine` tool
- `insights.txt` — durable coaching insights from `save_insight`; auto-loaded in every prompt
- `goals.txt` — secondary limits (sodium, fiber, alcohol, caffeine); auto-loaded in every prompt
- `conversation_log.txt` — plain-text append log of every message; retrieve via Xcode → Download Container

## ChatViewModel

Key state:
- `messages: [ChatMessage]` — displayed chat bubbles
- `isLoading: Bool`
- `lastSendFailed: Bool` — drives retry button
- `lastLogIds: [Int64]` — IDs of most recently logged items

Key methods:
- `send(text:imageData:)` — builds context, calls chat, executes tools
- `retry()` — re-sends last failed message without duplicating the user bubble
- `deleteMessage(_:)` — removes from UI and DB

**Summarization**: fires after each message when 40+ unsummarized messages exist; takes last 30, stores in `conversationSummary` table, included in subsequent calls only on history keywords.

## Proactive Agent

Pure rule-based detection — no LLM calls. `ProactiveAgent.detectPatterns()` runs on app open/foreground. Fires at most one pattern per check; each pattern type has an independent cooldown.

| Pattern | Trigger | Cooldown |
|---|---|---|
| No-logging streak | 2+ consecutive days with no entries | 1 day |
| Protein low | 3+ of last 5 logged days < 75% of target | 3 days |
| Calorie surplus | 3+ consecutive days > 110% of target | 3 days |
| Calories low | 3+ of last 5 logged days < 70% of target | 3 days |

## Configuration

Via `Config` (UserDefaults):

- `backendBaseURL` — managed backend
- `chatModel` — default `google/gemini-2.5-flash-preview-05-20`
- `subModel` — default `google/gemini-2.5-flash-lite-preview-06-17`
- `userID` — stable install identifier for backend allowlisting
- `hasCompletedOnboarding`

## Reference Implementation

The original Telegram bot lives at the original Telegram bot repository. Source of truth for business logic, prompts, and architecture decisions. Read-only.
