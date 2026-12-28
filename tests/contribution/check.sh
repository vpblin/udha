#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
src=Udha.AIDesktop
{
    echo 'import Foundation'
    echo 'import CryptoKit'
    sed -n '/^struct TodoistPlannerConfig:/,/^}/p; /^struct BrainConfig:/,/^}/p; /^struct MeetingsConfig:/,/^}/p; /^enum NotesProvider:/,/^}/p' "$src/Config/AppConfig.swift"
    sed -n '/^nonisolated struct PendingChunk:/,/^}/p' "$src/Meetings/MeetingCenter.swift"
    sed -n '/^final class InboxNoRedirect:/,/^}/p' "$src/AskInbox/InboxService.swift"
} > "$out/Types.swift"
# Intercept the production REST client without using a real login.
sed 's/URLSession.shared.data/Fixture.session.data/' "$src/Planner/TodoistClient.swift" > "$out/TodoistClient.swift"
grep -q 'Fixture.session.data' "$out/TodoistClient.swift"
if grep -Eq 'URLSession.shared|URLSession\(' "$out/TodoistClient.swift"; then exit 1; fi
if grep -Eq 'case "(planner|snapshot|time|meetily|brain)"|\\\(cmd\)' "$src/Shell/UdhaUIDriver.swift"; then exit 1; fi
swiftc -module-cache-path "$out/cache" "$out"/*.swift tests/LogStub.swift "$src/Brain/BrainClient.swift" \
    "$src"/Meetings/{MeetingModels,ElevenLabsSTTClient,TranscriptionEngine}.swift \
    "$src/Planner/PlannerStore.swift" tests/contribution/Checks.swift -o "$out/check"
"$out/check" "$out"
