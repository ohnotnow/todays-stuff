# Technical Overview

Last updated: 2026-04-19

## What This Is

A macOS command-line tool that prints today's incomplete Reminders as an ASCII table and, optionally, reads them out in a British voice via Mistral's chat + TTS APIs.

## Stack

- Swift 5.9 (Swift Package Manager), targeting macOS 14+
- Apple frameworks: `Foundation`, `EventKit`
- External services (optional): Mistral `mistral-small-latest` (chat), `voxtral-mini-tts-2603` (speech)
- System dependency: `/usr/bin/afplay` for audio playback

## Directory Structure

```
todays-stuff/
├── README.md
├── LICENSE
├── TECHNICAL_OVERVIEW.md
└── today/                    # the Swift package
    ├── Package.swift         # executable target definition
    └── Sources/
        └── today/
            └── main.swift    # everything lives here
```

The whole program is one file. That's deliberate — it's short enough that splitting it up would be more architecture than the job warrants.

## Execution Flow

`main.swift` runs top-to-bottom, no `@main` struct, no dependency injection. Stages:

1. **Flag parsing** — check `CommandLine.arguments` for `--no-tts`.
2. **Permission + fetch** — `EKEventStore.requestFullAccessToReminders` prompts on first run, then `predicateForIncompleteReminders(withDueDateStarting:ending:calendars:)` bounds the query to today (midnight to midnight). Two async callbacks are collapsed into a blocking flow with `DispatchSemaphore` since this is a short-lived CLI.
3. **Render** — sort by `dueDateComponents?.date`, format times with `en_GB` locale, print an ASCII table with dynamic column widths.
4. **Decide on TTS** — skip if `--no-tts` was passed or `MISTRAL_API_KEY` is absent. Print the reason and exit cleanly.
5. **Summarise** — POST the reminder list to `https://api.mistral.ai/v1/chat/completions` with a tight system prompt asking for a ≤40-word British briefing.
6. **Speak** — POST the summary to `https://api.mistral.ai/v1/audio/speech`, base64-decode the MP3, write to `/tmp/today-<timestamp>.mp3`, and `afplay` it.

Any network/decoding failure in stages 5–6 is caught, printed as a short message, and the program exits 0. The table has already been shown, so the user still gets value.

## Key Types

All internal, all defined in `main.swift`:

| Type | Purpose |
|------|---------|
| `Item` | Minimal value type holding `title` + `due: Date?` — decouples the rest of the code from `EKReminder` |
| `ChatRequest` / `ChatResponse` | `Codable` shapes for the Mistral chat API |
| `TTSRequest` / `TTSResponse` | `Codable` shapes for the Mistral speech API |
| `APIError` | Enum covering HTTP, empty-body, and decode failures |
| `postJSON(...)` | Single generic helper used for both Mistral calls |

## External Integrations

| Integration | How it's called | What happens on failure |
|-------------|-----------------|--------------------------|
| EventKit    | `requestFullAccessToReminders` + `fetchReminders(matching:)` | Hard failure: print reason to stderr, exit 1 |
| Mistral chat | POST `/v1/chat/completions`, model `mistral-small-latest` | Soft failure: print message, exit 0 (table already shown) |
| Mistral TTS  | POST `/v1/audio/speech`, model `voxtral-mini-tts-2603`, voice `gb_jane_neutral` | Soft failure: print message, exit 0 |
| `afplay`     | `Process()` launch with the temp MP3 path | Throws — caught by the surrounding `do/catch` |

## Configuration

| Knob | Purpose |
|------|---------|
| `MISTRAL_API_KEY` env var | Enables the TTS pipeline. Absent → TTS stage is skipped. |
| `--no-tts` CLI flag | Force-skip TTS even if the key is set. |

No config files, no `.env` parsing — environment variables only.

## Permissions

The binary requires **Reminders** access. First run triggers a system prompt; subsequent runs read the cached decision. Users can toggle it under **System Settings → Privacy & Security → Reminders**. No entitlements file is shipped with the package, which is fine for local `swift run` use; a distributable `.app` would need a `NSRemindersFullAccessUsageDescription` key in an `Info.plist`.

## Testing

No automated tests. The program is small enough that manual runs (with and without a Mistral key, with and without the `--no-tts` flag, with an empty Reminders list) are the fastest feedback loop. If tests were added, the obvious boundaries to mock would be `EKEventStore` and `URLSession` — both currently used directly against concrete types.

## Local Development

```bash
cd today
swift build            # compile to .build/debug/today
swift run today        # build + run
swift run today -- --no-tts
```

Swift Package Manager stores build artefacts under `today/.build/` and `today/.swiftpm/`, both listed in `.gitignore`.

## Future Directions

Notes for later — not implemented yet:

- **Calendar events**: extend the fetch step to also pull today's `EKEvent`s via `EKEventStore.events(matching:)`, merging them into the same time-sorted list alongside reminders. Would need a second permission (`requestFullAccessToEvents`) and a way to distinguish event rows from reminder rows in the table.
- **Pluggable LLM / TTS providers**: abstract the two Mistral calls behind protocols (e.g. `SummaryProvider`, `SpeechProvider`) so the user can pick a backend via env var — Mistral, OpenAI, Anthropic, ElevenLabs, Apple's own `AVSpeechSynthesizer` for a fully offline mode, etc. The `postJSON` helper is already generic over the response type, so most of the plumbing is reusable.
