#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT_DIR/NutritionCoachApp.xcodeproj"
SCHEME="NutritionCoachApp"
DERIVED_DATA="${DERIVED_DATA:-/tmp/NutritionCoachDerivedData}"

resolve_destination() {
  local requested="${SIM_DESTINATION:-}"
  if [[ -n "$requested" ]]; then
    echo "$requested"
    return
  fi

  local destinations
  destinations="$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -showdestinations 2>/dev/null || true)"
  local first_match
  first_match="$(printf '%s\n' "$destinations" | rg -o "platform:iOS Simulator,id:[^}]+" -m 1 | head -n 1 || true)"
  if [[ -n "$first_match" ]]; then
    echo "$first_match"
    return
  fi

  echo "platform=iOS Simulator,name=iPhone 17,OS=26.3.1"
}

needs_rebuild() {
  local xctestrun
  xctestrun="$(find "$DERIVED_DATA/Build/Products" -name '*.xctestrun' -print -quit 2>/dev/null || true)"
  if [[ -z "$xctestrun" ]]; then
    return 0
  fi

  if [[ "$ROOT_DIR/NutritionCoachApp.xcodeproj/project.pbxproj" -nt "$xctestrun" ]]; then
    return 0
  fi

  local newest_source
  newest_source="$(find "$ROOT_DIR/NutritionCoachApp" "$ROOT_DIR/NutritionCoachAppTests" -type f \( -name '*.swift' -o -name '*.plist' -o -name '*.xcassets' \) -print0 | xargs -0 stat -f '%m %N' | sort -nr | head -n 1 | cut -d' ' -f2-)"
  if [[ -n "$newest_source" && "$newest_source" -nt "$xctestrun" ]]; then
    return 0
  fi

  return 1
}

DESTINATION="$(resolve_destination)"

if needs_rebuild; then
  echo "Building for testing on $DESTINATION"
  xcodebuild build-for-testing \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED_DATA"
fi

echo "Running tests without rebuilding on $DESTINATION"
xcodebuild test-without-building \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA"
