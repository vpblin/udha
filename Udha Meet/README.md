# Udha Meet

This optional Mac companion starts recording when you join Google Meet in Chrome. It saves Chrome audio, microphone audio and speaker-labelled text from Meet captions to Udha. It supports one call at a time and expects English Meet controls.

**Get permission from everyone before recording.** The indicator is local. Disable the extension before calls you do not intend to record. Other Chrome tabs can be audible in the recording. The companion can keep the microphone open while Meet is muted. Mute detection can lag, so use Stop before speaking privately.

## Install on an Apple silicon Mac

Use macOS 26 or later, recent Xcode command-line tools with the macOS 26 SDK or newer, Python 3 and Chrome. Keep this folder beside Udha.AIDesktop. Quit Udha and finish active recordings. In Terminal, from the extracted project root, run the following.

```sh
cd "Udha Meet"
bash build.sh
bash check.sh
/usr/bin/python3 -I install.py
```

The installer places Udha Meet.app in ~/Applications and registers a login helper at ~/Library/LaunchAgents/local.udha.meet.recorder.plist. It needs loopback port 8771. It creates a fresh key and paired extension under ~/Library/Application Support/Udha Meet. Keep that directory private. Share the original source folder only.

1. Approve microphone and system audio access for Udha Meet.
2. In chrome://extensions enable Developer mode and click **Load unpacked**. Press Command-Shift-G and enter `~/Library/Application Support/Udha Meet/extension`. After reinstalling, reload the extension and refresh Meet tabs.
3. Open Udha. In Settings → Meetings, keep **Use Udha’s own recorder** on to see Udha’s meeting list. Leave **Auto-start when another app takes the mic** off to avoid a second recording.
4. Join a test call with consent. Look for the Udha button. Check CC if captions do not appear. Without captions, the companion saves audio without generating a separate transcript.
5. Leave the call or click **Stop**. Check Meetings in Udha and the exported transcript-named.md under ~/Library/Application Support/Udha.AI/Meetings/meet-…. Reopen Udha if the window was closed during export.

## When Udha is also recording

If Udha's own recorder overlaps a Meet call by 20 seconds or more, the helper uses the captions to replace "Them" with real names in that meeting's transcript.jsonl. The original stays beside it as transcript.jsonl.pre-names. The captions wait in ~/Library/Application Support/Udha-Meet-Names and are deleted about three hours after the call, while the helper is running. merge.log there lists the meetings it changed.

## Disable or troubleshoot

Disable the Chrome extension and stop any active capture from the Meet menu. To unload the helper, run `launchctl bootout "gui/$(id -u)/local.udha.meet.recorder"`. Move its plist out of LaunchAgents to prevent it starting at the next login. Keep the private staging folder if an export fails. Setup saves prior files under before-* there and rolls back writes if the pairing check fails.
