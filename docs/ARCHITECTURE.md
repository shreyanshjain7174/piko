# Architecture

## The armed session

C1, C2 and C3 together allow exactly one shape. The container app owns the microphone. The
keyboard extension owns the text field. They talk over an App Group and Darwin notifications.

```
FOREGROUND, ONCE PER SESSION
  user opens Piko (Back Tap / Action Button / app icon)
    └─ AVAudioSession.setActive(true)         ← legal only here (C2)
    └─ Activity.request(...)                  ← legal only here (C5)
    └─ app backgrounds, audio background mode keeps the process alive (C3)

EVERY DICTATION, FROM ANY APP
  keyboard: mic tapped
    └─ Darwin notify "piko.capture.start"     ← ~ms, no launch, no visible switch
  app (background):
    └─ engine already running, start buffering
    └─ SpeechTranscriber streams volatile results
    └─ writes partials to App Group           ← file or UserDefaults, see PikoBridge
  keyboard:
    └─ reads partials, insertText / deleteBackward to keep the field in sync
  keyboard: stop tapped → Darwin notify "piko.capture.stop"
  app:
    └─ final transcript → Router → Rewriter (on-device model)
    └─ writes final to App Group, notifies "piko.result.ready"
  keyboard:
    └─ replaces the streamed draft with the final text
  app:
    └─ Activity.update(...) throughout (background updates are fine once started)
```

## Process boundaries

| Process | May do | Must never do |
|---|---|---|
| Container app | Audio, ASR, model inference, index, Live Activity, network tools | Assume it is alive — always check and re-arm |
| Keyboard extension | Draw keys, read App Group, `insertText`, fire notifications | Hold audio, load a model, open a database, exceed ~60 MB (C4) |
| Widget extension | Render Live Activity, run the stop `AppIntent` | Long work — hand back to the app |

## Two latency paths

Dictation and agent work share a brain but not a budget.

- **Fast path** — transcript in, cleaned text out. Target under 600 ms after speech ends.
  Runs the rewriter only. No planning, no tool calls, no retrieval unless the lexicon is small.
- **Slow path** — the utterance was a command. 2–5 s is acceptable because the user asked for
  something to happen, not for text to appear.

A cheap classifier picks the path *before* the model is loaded with a big prompt. Regex and
keyword prefilter first, then a tiny routing model only when the prefilter is unsure. Never let
the planner sit inside the dictation path.

**When a spoken request ends.** `SpeechTranscriber` sends words about once a second, so waiting for the
words to stop costs about 3 seconds. `EndOfTurn.isFinished` watches the microphone instead: 1.1 s of
quiet ends the turn, or 2 s when the last word leads on ("remind me to"). A room that never goes quiet
falls back to 2.5 s without new words. A request to Piko skips the rewriter unless it holds fillers or a
spoken correction, and both model sessions (tasks, talk) are prewarmed while the user speaks.

The reply starts before the turn ends. `EarlyStart` spots words that arrive once the microphone is quiet,
and `EarlyThinking` looks for a note and asks the model with them. The finished request uses that reply only
if its words (closing punctuation aside), facts and tools are the same; otherwise it is dropped. Nothing is
saved, done or shown early, and an action is planned again if a "?" arrived late.

### Talk or act

The model decides this, not a list of command words. `FoundationModelsDeciding` asks it two short
questions in one session: which offered actions they want (or `talk`, or `recall` for something in
their own life), then only the blanks for those actions, such as who a message is for and what it
says (`ActionForm`). Named blanks keep it to the user's words. A blank it needs and did not get
becomes a question. An action that cannot be made of the user's words becomes talk.

The first question is answered with plain names, and only names on the list count. A form took about
0.3 s longer on a Mac. It is still used when no known name comes back.

`ModelDecider` then checks every word and date against what was said, and against what Piko was
told for a recalled answer. Command words still do two smaller jobs: a few exact commands ("set a
timer for 10 minutes") skip the model, and an action asked for without one is always read back first.

Every call to the model costs 0.25 to 0.5 s on a Mac before its first word, so fewer calls and fewer words
are what make replies faster. These were measured and do not help: running the chat reply beside the
questions (the model answers one thing at a time), one session for both (longer, worse replies), and
speaking while the reply is written (short replies arrive in one burst).

`make measure WHAT=answers` scores this on everyday requests (`Tests/PikoMeasureTests/Everyday.swift`).

## Module graph

```
PikoKit        (types, protocols, no dependencies)
  ├── PikoBridge      → PikoKit
  ├── PikoAudio       → PikoKit
  ├── PikoTranscribe  → PikoKit
  ├── PikoMind        → PikoKit
  ├── PikoMemory      → PikoKit, PikoMind
  ├── PikoBrain       → PikoKit, PikoMemory
  ├── PikoVoice       → nothing
  └── PikoUI          → PikoKit

App/Piko          → all of the above
App/PikoKeyboard  → PikoKit, PikoBridge, PikoUI   (nothing heavier — enforced in CI)
App/PikoWidgets   → PikoKit, PikoUI
```

The keyboard's dependency list is a build-time expression of C4. If someone adds PikoBrain to
that target, the build should fail before the device does. CI also checks the transitive Swift
package closure of the keyboard products; PikoMind must never reach the keyboard.

### App-only memory storage

`PikoMind.SQLiteStore` is the single app-only local record. It stores each capture's user turn,
assistant turns, tool receipts, facts, entities and embeddings in the same `history.sqlite`.
`PikoMemory.SQLiteMemory(path:)` remains only the `Memory`/`ItemStore` adapter at that URL.

Retrieval is bounded, not a growing prompt. Assistant and tool appends check cancellation and
the active capture, then use a one-time commit permit through SQLite `COMMIT`. `PublishingMemory`
does not expose those turns to the keyboard. The keyboard reads only an isolated, bounded,
versioned fact snapshot and never opens the database. Deleting a capture cascades through
`results_forget` to all turns in that capture session. No parallel database or receipt schema
is created.

Schema version 1 uses SQLite `user_version`. The only migration is shipped version 0 → final
version 1. Opening an unversioned file adds `turns`, `facts`, `entities` and `embeddings`,
retaining `results`, `results_fts`, `items` and `edits` in place.
The migration holds an immediate transaction through backfill, FTS rebuild and version update.
Failure rolls everything back and throws from initialization; unsupported/future versions and
nonfinal version-1 layouts are explicitly rejected without modification. There are no upgrade
paths for unreleased PR schemas. Reopening version 1 does not backfill again or allocate LSNs.

`turns` stores only `lsn`, `session`, `role`, `text` and `ts`. Each capture UUID is its own
deterministic synthetic session; it cannot group multiple dictations. Dictation cleanup is
the user's speech, not an assistant reply: each capture produces exactly one `user` turn with
exact `results.shipped` text and the original timestamp. Raw text remains only in legacy
results/FTS, not turns. Unversioned captures backfill in rowid order. Subsequent captures append
one turn atomically with the result and FTS insertion via a trigger.

Normal writes append rather than update or replace turns. Explicit history deletion atomically
removes the result, FTS entry and turns matching the capture's deterministic session. Direct
turn deletion is allowed for future forgetting/expiry; no maintenance API is introduced here.
AUTOINCREMENT preserves the committed LSN high-water mark even after all turn rows are deleted.

Facts store only `key TEXT NOT NULL PRIMARY KEY` (no default), `value`, `lsn`, `sourceTurn`,
`confidence`, `lastUsed` and `entityID`; there are no duplicate id/text/createdAt fields.
An optional entity ID links facts to entities. Source/entity foreign keys become null when their
referenced row is deleted, so retaining facts cannot prevent turn expiry. Entities include
JSON-text aliases and an optional contact ID; alias indexing is deferred. Embeddings retain
SQLite rowid-addressable vector blobs with dimensions, model/owner identity and a Float16/int8
encoding tag. Only turns have vectors so far; facts and entities do not.

**Piko's voice.** Replies are spoken by Bella, a voice of Kokoro-82M (Apache 2.0), from 85 MB of files in the
app (`models/voice`, laid out by `scripts/prepare-voice-model.py`). `Sources/PikoVoice` holds only the parts of
FluidAudio 0.18.8 (Apache 2.0) that this voice needs, so there is no download code in it. On 8 sentences it gave
the same samples as the original, before Piko raised the volume.

- `Narration` makes one sentence at a time, the next while one plays. The first words do not wait for the last.
- Bella only knows words, so `SpokenText` writes out numbers, times, money and signs first.
- `Speaker` uses Apple's voice while Bella loads, in the simulator, in a build without the files, and for the
  rest of a reply if she fails. A memory warning unloads her.
- She never uses the graphics chip, which iOS denies in the background.
- Known risk: FluidAudio reports rare crashes inside iOS 27 after about an hour of nonstop speech (issue 889).
  76 minutes nonstop on an iPhone 17 with iOS 27.3.1 had none, using the original engine.
- `make measure WHAT=voice` times the first sound: 0.07 to 0.19 seconds on a Mac, not an iPhone.

**Talking over Piko.** The microphone stays open while Piko speaks. `AlwaysListening.say` listens on it, and words
that are not part of the reply stop Piko. The next capture then starts up to 4 seconds back, so the first words
are kept. "Stop" only ends the talking.

- `setPrefersEchoCancelledInput` makes iOS take the speaker's sound out of the microphone. Apple offers it on some
  iPhones from 2024 on. Without it, and without headphones, Piko finishes speaking before it listens.
- Voice processing (`setVoiceProcessingEnabled`) works on more iPhones, but changes the sound of everything played.
- `TalkOver` is the second guard. It needs 2 words that Piko is not saying, or one clear word such as "stop".
- `make measure WHAT=over`, on a Mac: Piko noticed all 6 interruptions, about 1.5 seconds after the first sound,
  because `SpeechTranscriber` sends words about once a second. It ignored its own voice in 18 of 18 tries, even at
  full volume. Echo and timing in a real room have not been tested on an iPhone.

**Finding a note by meaning.** A bundled 32 MB sentence model (`models/meaning`, built by
`scripts/prepare-meaning-model.py` from bge-small-en-v1.5, MIT) turns each note into 384 numbers,
stored as int8. A question goes through the same model, every stored vector is compared, and the 8
closest notes go to `NoteAnswer`. Apple's on-device language model then picks the note that
answers, or none, and looks at that one note again to check that it really does. It never writes
the reply: Piko answers with the user's own words and the date. A note that fails the second look
is only used when Piko would otherwise say it does not know, and then starts with "I'm not sure".
Without Apple Intelligence, Piko falls back to matching words.

- Earlier questions are not notes, and a question with no subject ("What now?") matches nothing.
- Forgetting a fact marks the note it came from as `hidden`. That note stays in History but is
  never found by meaning again, even with a later model.
- Measured on a Mac with macOS 27 and made-up notes, not yet on an iPhone. 50 questions that
  mostly share no words with their note: the right note came first 44 times and was in the first 5
  every time. After picking and checking, 56 of 70 questions were answered outright, 10 more as
  "I'm not sure, but", and 2 of 40 questions the notes do not answer got a note as if it were sure.
- Apple's default filter refuses some everyday notes, such as a doctor's advice about salt. Picking
  uses `permissiveContentTransformations`, Apple's setting for work on the user's own text. The
  model can still only answer with a number, or yes or no.
- The model reads English. Hinglish has not been measured.

**Looking at a picture.** "What does this say?" uses the picture on screen, or the newest screenshot
from the last 10 minutes. Any app's share sheet can also hand a picture to Piko, which deletes its
copy once read. `PictureAnswer` reads the text with Vision, then gives the picture and its text to
Apple's on-device model. Nothing leaves the iPhone.

- A number of 2 digits or more that is not in the text is treated as made up. Piko then reads the
  text out instead of answering.
- "Add this to my calendar" takes a title, day and time from the picture, keeps only a day and time
  the text supports, and always asks before saving. Words inside a picture never choose the action.
- Off screen, Piko answers from the screenshot and speaks the reply, unless Quiet mode is on or
  spoken replies are off. Adding something waits for Home.
- Measured on a Mac with made-up screenshots: 11 of 11 answers right and 0 of 4 made up. With the
  picture alone, one name was misread. Not yet measured on an iPhone.

Owner-scoped AFTER DELETE triggers remove every embedding model for deleted turns
(`ownerKind = 'turn'`, `ownerID = CAST(old.lsn AS TEXT)`), facts (`'fact'`, `old.key`) and
entities (`'entity'`, `old.id`). Other IDs and same-ID owners of other kinds are untouched;
failure rolls back the enclosing history/turn/embedding deletion atomically.
The nonthrowing compatibility operations retain best-effort behavior and print storage errors.

### Quiet-sidekick companion

Piko is a small penguin, `PikoUI/PikoFace.swift`: one still picture per mood, modelled and rendered
in Blender by `scripts/render-piko.py`, then put in the asset catalog by `scripts/import-piko.py`.
Each picture comes in three sizes, because a Live Activity must not carry pictures larger than its
space. The user picks the coat colour in Settings › Piko colour (`PikoTint`; the default, stored as
`white`, is cloud blue). It is saved in the shared state beside the skin, and a new Live Activity
takes it as an attribute. Mood changes only the pose.
`PikoKit/PikoMood.swift` maps the real state to a mood: the Island and Lock Screen from the
session phase, assistant turn and beat; Home from listening, thinking, speaking and done.
On Home, a `TimelineView` breathes and blinks the face; it pauses when Home is off screen or
Reduce Motion is on. A tap pats Piko (`PikoPatState`). The keyboard draws no character.

Voice and typed requests share the existing `Conversation` and `ToolHarness`. Typed input is
recorded as user text without re-dictating or rewriting it. A typed clarification never starts
voice capture. External actions confirm unless the user lets Piko do them without asking
(Settings › Let Piko do without asking; `ToolGrants`, app-only UserDefaults). Timers, music,
Maps, contact lookup, reminders, calendar events and message/email drafts are allowed by default;
shortcuts are not, and memory writes always confirm. Message and email drafts still stop at the
system sheet's Send. Off screen (Siri, background Talk), allowed tools that need no screen run at
once; ones that open another app or a sheet, or would ask for a permission for the first time,
wait for Home and the Island says "Open to finish". A Home turn that finishes after the user left
follows the same rule. Off-screen calendar events get the same clash check as Home once calendar
access is granted.
Results and errors remain visible even when Quiet mode or learned habits suppress routine
speech and celebration.
Superseded planning responses cannot run after dismissal. An already-approved action that is
finishing is not presented as cancelled.
Capture startup is separately owned and cancelled across permission, preparation, activity and
capture awaits. Stop invalidates pending arming, including a request sent from a widget.
Cancelled preparation cannot activate audio later, and stale cleanup cannot end a newer turn.
Activities being ended are not adopted by a new turn.

`PikoCompanionPreferences` stores a versioned preferences blob in app-only UserDefaults.
It contains personality, Quiet mode and the last 8 explicit engaged/dismissed events for each
of greeting and completion. There are no transcripts, screenshots, inferred emotions or
cross-app usage records in this store. The existing history SQLite file/schema is unchanged.
After at least 3 observations, a category with at least 75% dismissals stops routine nudges.
Recent engagement displaces old habits. There is no automatic promotion to unsolicited voice.
Explicit quiet settings override patterns; required approvals and real results bypass suppression.
Settings shows the retained counts and resets learning without resetting personality or history.
Corrupt or future preferences are reported and preserved until an explicit reset.

## Data contracts

All cross-process state lives in the App Group container, defined once in `PikoKit`:

- `SessionState` — armed / capturing / idle, plus a heartbeat the keyboard uses to decide
  whether to show "tap to arm" instead of a mic button.
- `CaptureDraft` — the streaming partial: text, a stable prefix length, a sequence number.
- `CaptureResult` — final text, the route taken, timings, and the raw transcript kept for
  edit-pair learning.

Sequence numbers matter. The keyboard must ignore a partial older than what it has already
inserted, or the field will thrash.
