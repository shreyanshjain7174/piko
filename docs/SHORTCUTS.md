# Piko + Siri & Apple Shortcuts

iOS does not let one third-party app invoke another app's App Intents directly
(`docs/CONSTRAINTS.md` C9). Piko works with iOS in two directions instead:

1. **Siri and Shortcuts call Piko** through Piko's built-in App Intents (`App/Piko/PikoAppIntents.swift`
   and `App/Piko/PikoShortcuts.swift`).
2. **Piko calls user-owned Shortcuts by name** through `shortcut.run`
   (`shortcuts://run-shortcut?name=<Name>&input=text&text=<Input>`), always after explicit confirmation.

## Built-in Siri phrases & Shortcuts actions

| Action | Siri phrases | Opens Piko? | What it does |
|---|---|---|---|
| **Talk to Piko** | "Talk to Piko", "Tell Piko" | No | Starts listening in the Dynamic Island. Music keeps playing. Assignable to Action Button or Control Center. |
| **Arm Piko keyboard** | "Arm Piko", "Start Piko" | Yes | Arms the foreground audio session so the Piko keyboard mic works in other apps. |
| **Ask Piko** | "Ask Piko", "Ask Piko something" | No | Runs Piko's on-device decision layer. Answers and local notes run immediately; external actions always tell you to open Piko to confirm. |
| **Save Note in Piko** | "Save a note in Piko", "Note in Piko" | No | Saves a note directly into Piko's local store. |
| **Search Piko Memory** | "Search Piko memory", "Look up in Piko" | No | Looks up confirmed personal facts and past captures on-device and returns plain text that Shortcuts can pass to other apps. |

### Talk to Piko triggers

- Control Center, the Lock Screen control, the Action Button, the Dynamic Island and Siri all run the same intent.
- Piko does not open. It starts listening in the Dynamic Island and stops after you pause.
- Other audio keeps playing. With AirPods, the music sounds like a phone call while Piko listens.
- If iOS will not let Piko listen off screen, Piko opens and starts listening there.
- The same happens when the microphone or speech is not set up yet.
- Tap Stop in the Dynamic Island to end early.

## Ready-made Shortcut bridge recipes (`shortcut.run`)

Because Apple requires binary `.shortcut` bundles to be signed by Apple/Shortcuts for sharing,
create any of the short 2-action Shortcuts below once in the iOS Shortcuts app. Once named, say the
trigger to Piko and confirm when Piko reads it back.

| Shortcut name | Trigger phrase in Piko | Actions inside Shortcuts app |
|---|---|---|
| `WhatsApp Message` | "Run my WhatsApp Message shortcut: Running 10 mins late" | 1. Receive **Text** input (`Shortcut Input`) -> 2. **Send Message via WhatsApp** (recipient chosen in Shortcut or prompted, body = `Shortcut Input`). |
| `Share ETA` | "Run my Share ETA shortcut" | 1. **Get Travel Time** to Home -> 2. **Send Message** with travel time to your chosen contact. |
| `Spotify Play` | "Run my Spotify Play shortcut: Deep Focus" | 1. Receive **Text** input -> 2. **Open URL** `spotify:search:<Shortcut Input>`. |
| `Home Lights Off` | "Run my Home Lights Off shortcut" | 1. **Control Home** -> set your chosen scene/accessories off. |
| `Quick Call` | "Run my Quick Call shortcut" | 1. **Call** your chosen contact. |
| `Log Water` | "Run my Log Water shortcut: 500" | 1. Receive **Text** input -> 2. **Log Health Sample** (Water, mL = `Shortcut Input`). |

## Safety rules

- **Confirmation stays authoritative:** `shortcut.run` is `.external`, so Piko always reads back the
  Shortcut name and waits for explicit approval before opening Shortcuts.
- **No silent background mutations:** `Ask Piko` from Siri/Shortcuts never auto-runs `.external`
  actions or personal-memory writes without opening Piko to confirm.
- **Local-only:** None of Piko's App Intents make network calls.
