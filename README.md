# today

A little macOS CLI that reads today's Reminders and prints them in a tidy ASCII table. Give it a Mistral API key and it'll also read you a short morning briefing in a British voice, which is either charming or deeply unnecessary depending on your mood.

## What it does

Run `today` and it asks macOS for access to Reminders, grabs everything still incomplete that's due today, sorts by time, and prints a two-column table (time + reminder).

If `MISTRAL_API_KEY` is set in your environment, it sends that list off to Mistral's chat API for a brisk morning-briefing-style summary, pipes the summary through `voxtral-mini-tts-2603` (the `gb_jane_neutral` voice) for speech, drops the MP3 in `/tmp/`, and plays it with `afplay`.

Example output:

```
+-------+------------------------+
| time  | reminder               |
+-------+------------------------+
| 09:00 | Stand-up               |
| 11:30 | Email the electrician  |
| 16:00 | Pick up the dry clean  |
+-------+------------------------+

Asking Jane for a briefing…

Morning — stand-up at nine, then remember to email the electrician before
lunch. Afternoon's quiet apart from picking up the dry cleaning at four.
```

## Prerequisites

- macOS 14 (Sonoma) or later
- Xcode Command Line Tools (`xcode-select --install`), which gets you Swift and SPM
- A few reminders in the Reminders app with due dates set for today, otherwise there's nothing to show
- Optionally, a [Mistral](https://mistral.ai/) API key if you want the spoken briefing

## Getting started

Clone the repo and build:

```bash
git clone https://github.com/ohnotnow/todays-stuff.git
cd todays-stuff/today
swift build
```

The first time you run it, macOS will pop up a permission prompt asking whether to let the binary read your Reminders. Say yes. If you miss the prompt or fat-finger "deny", you can put it right under System Settings, Privacy & Security, Reminders.

Run it:

```bash
swift run today
```

Or run the built binary directly, which starts up a lot quicker:

```bash
.build/debug/today
```

### Enabling the spoken briefing

Set your Mistral API key in the environment before running:

```bash
export MISTRAL_API_KEY="sk-..."
swift run today
```

Stick the `export` line in your `~/.zshrc` if you want it always available.

### Skipping the spoken briefing

If the key's set but you just want the table this time, pass `--no-tts`:

```bash
swift run today -- --no-tts
```

The extra `--` is SPM's way of saying "these arguments are for the program, not for `swift`".

## How it works

The whole thing lives in a single file, `Sources/today/main.swift`. The gist:

1. Fetching reminders: `EKEventStore.requestFullAccessToReminders` prompts for permission, then `predicateForIncompleteReminders(withDueDateStarting:ending:calendars:)` scopes the query to today. A couple of `DispatchSemaphore`s turn the two async callbacks into a blocking call. This is a short-lived CLI, so spinning up a run loop felt like overkill.
2. Printing: sort by due time, pad, print inside an ASCII border. Times use the `en_GB` locale so you get 24-hour format.
3. Summary: the list goes to `mistral-small-latest` with a system prompt asking for a brisk, British, under-40-word briefing.
4. Speech: the summary is POSTed to Mistral's `/v1/audio/speech` endpoint. The response is base64-encoded MP3, which gets decoded, written to `/tmp/today-<timestamp>.mp3`, and played by `afplay`.

If anything in steps 3 or 4 falls over (network, bad key, empty response), the program prints a short explanation and exits cleanly. You still get the table.

## Configuration

Two knobs, that's it:

- `MISTRAL_API_KEY`: your Mistral API key. Without it, the TTS step is skipped.
- `--no-tts`: skip the TTS step even if the key is set.

## Contributing

It's a personal project, but if you want to send a patch or an idea, go for it. Same dance as above:

```bash
git clone https://github.com/ohnotnow/todays-stuff.git
cd todays-stuff/today
swift build
swift run today
```

No automated tests. It's small enough that running it against your own Reminders is the quickest way to see if a change has broken anything.

## Licence

MIT. See [LICENSE](LICENSE).
