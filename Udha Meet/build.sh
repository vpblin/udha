#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
src="../Udha.AIDesktop"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="Udha Meet.app"
mkdir -p "$app/Contents/MacOS"
/usr/bin/python3 - "$src" "$work" "$app" <<'PY'
import sys,plistlib
from pathlib import Path
src,out,app=map(Path,sys.argv[1:])
tap=(src/'Meetings/SystemAudioTap.swift').read_text()
i=tap.index('        // 1. Exclude our own process')
j=tap.index('        // 3. Create the tap',i)
tap=tap[:i]+'''        let description = CATapDescription(monoMixdownOfProcesses: [])
        description.bundleIDs = ["com.google.Chrome","com.google.Chrome.helper","com.google.Chrome.helper.renderer"]
        description.isExclusive = false
        description.isProcessRestoreEnabled = true
        description.isPrivate = true
        description.name = "Udha Meet · Chrome only"
        description.muteBehavior = .unmuted
'''+tap[j:]
(out/'ChromeTap.swift').write_text(tap.replace("final class TapResources:", "nonisolated final class TapResources:").replace("private final class IOProcHolder:", "nonisolated private final class IOProcHolder:"))
# Reuse the permission prompt, never reset or override an existing denial.
access=(src/'Meetings/SystemAudioAccess.swift').read_text()
access=access[:access.index('        case 2:')]+"""        case 2: return false
        default: return await promptNow(tcc)
        }
    }
""" + access[access.index('    private func promptNow'):access.index('    nonisolated private static func resetGrant')] + "}\n"
(out/'Permission.swift').write_text(access)
info=dict(CFBundleIdentifier='local.udha.meet.recorder',CFBundleName='Udha Meet',CFBundleExecutable='UdhaMeet',
          CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0',LSUIElement=True,
          LSMinimumSystemVersion='26.0',NSMicrophoneUsageDescription='Save your voice during joined Google Meet calls when the extension reports your microphone is on.',
          NSAudioCaptureUsageDescription='Save Chrome audio during joined Google Meet calls in your local Udha meeting library.')
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
PY
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
swiftc -module-cache-path "$TMPDIR/udha-meet-swift-cache-$UID" -target arm64-apple-macosx26.0 -parse-as-library -swift-version 5 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault "$src/Voice/"{AudioCapture,AudioDeviceLister}.swift "$src/Meetings/MeetingModels.swift" "$src/Meetings/MeetingAudioWriter.swift" "$work/ChromeTap.swift" "$work/Permission.swift" Recorder.swift -o "$app/Contents/MacOS/UdhaMeet"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
