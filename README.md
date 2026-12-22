<p align="center">
  <img src="assets/cover.png" alt="interPilot cover" width="860" />
</p>

<p align="center">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-1f242d?style=flat-square" />
  <img alt="macOS 14.2+ arm64" src="https://img.shields.io/badge/macOS-14.2%2B%20arm64-1f242d?style=flat-square" />
  <img alt="Swift 5.10" src="https://img.shields.io/badge/Swift-5.10-1f242d?style=flat-square" />
  <img alt="100% Offline" src="https://img.shields.io/badge/runtime-100%25%20offline-1f242d?style=flat-square" />
</p>

**interPilot** is a native macOS app for live technical interviews. It runs completely offline on Apple Silicon with Swift, AppKit, SwiftUI, and Metal. Every model and inference binary ships inside the `.app` bundle, so there are no cloud calls, no virtual audio drivers like BlackHole, and no Electron overhead.

## Why I built this

Most live interview tools fall into two traps. Cloud tools stream private call audio off your machine and lag behind the conversation. Local scripts that turn on Apple's `VoiceProcessingIO` quietly duck YouTube, browser tabs, and call volume down while running.

I also wanted four practical behaviors that existing tools got wrong:

- Do not answer when I am the one talking, but keep what I said in memory for follow-ups.
- Keep call and video volume at 100% without installing virtual audio drivers.
- Handle Indian, British, European, and American English accents accurately in real time.
- Let me repeat a misheard question out loud, or let the interviewer add constraints mid-question, and refresh the full answer right away.

## What it does

- **Multi-interviewer panel tracking:** `InterviewerPanelTracker` clusters remote `WeSpeaker CAM++` voice embeddings in real time with no extra setup. When two or more panelists speak, the app flushes speaker changes so back-to-back voices never merge into one prompt, keeps separate panelists from overwriting unrelated active cards, ignores panel handoff small-talk (such as "over to you" or "you're on mute"), and labels turns as `[INT 1]`, `[INT 2]`.
- **Voiceprint filtering (local enrollment):** A 3-sentence setup wizard stores a normalized `WeSpeaker CAM++` embedding at `~/Library/Application Support/interPilot/voiceprint.bin`. You can test live cosine similarity against a configurable threshold (default `0.58`). Speech from your mic, or system audio matching your voiceprint, is labeled `[Candidate]`, saved to memory, and ignored for answer generation.
- **Dual 16 kHz audio capture without ducking:** Interviewer audio comes from Core Audio Process Taps (`AudioHardwareCreateProcessTap`) with an automatic fallback to audio-only `ScreenCaptureKit`. Microphone capture uses standard `AVAudioEngine` input with `VoiceProcessingIO` off by default, so macOS never lowers YouTube or call volume. Software bleed checks correlate active system audio with your voiceprint.
- **Multi-accent speech recognition:** Bundles `whisper.cpp` (Metal + CoreML) with `ggml-small-q5_1.bin` as default (plus `base.en-q5_1` and `tiny.en-q5_1` in Settings). Audio preprocessing removes DC offset, boosts quiet speech, and pads 80 ms boundaries. A compact technical prompt (under Whisper's 223-token cap) and `AccentTranscriptNormalizer` fix common homophones (`item potency` to `idempotency`, `spring boat` to `Spring Boot`, `post grace` to `PostgreSQL`, `J D K`/`J R E`/`J V M`, context-gated `coffee` to `Kafka`, `cash` to `cache`, `catching` to `caching`, and `gre`/`jie` to `JRE`) and annotate Indian scale units (`50 lakh` to `50 lakh (5,000,000)`).
- **First-person answers, gap connection & clean topic resets:** Every answer speaks in singular first-person candidate voice (`I will...`, `I would...`, `I use...`), including introductions, self-rating, and manager-round questions. Paused multi-sentence scenario setup chunks connect automatically into one complete question instead of answering only the last sentence, while short pronoun follow-ups (like `"Can we overload it?"`) retain their immediate subject. Transition cues like `"let's move ahead"` or `"move to manager round"` clear stale context and remove the previous voice card so topics never mix.
- **Candidate repeat correction:** If you miss a question and repeat or clarify it out loud, `CandidateQuestionCorrectionDetector` recognizes the clarification, replaces the active question in place, shows a `Corrected` badge, and re-streams the answer. Normal declarative answers stay ignored.
- **Interviewer add-on reload:** If an interviewer adds scale figures, constraints, or a follow-up clause within 25 seconds before you start answering, `InterviewerContinuationMerger` appends it to the active question, shows a `+N Fact(s)` badge, cancels the partial stream, and generates one cohesive answer for the combined prompt.
- **Local Metal LLM with zero-echo humanised output:** Bundles `llama-server` and `Qwen2.5-Coder-1.5B-Instruct (Q4_K_M)` on a local ephemeral loopback port (`-ngl 99 -fa on -c 4096`) with repetition penalties (`frequency_penalty = 0.28`, `presence_penalty = 0.15`). Measured warm time-to-first-token on an 8 GB Apple M2 is `71 ms` to `105 ms`. `PromptBuilder` and `AnswerHumanizer.humanizeVoiceAnswer` follow `AIScientists-Dev/academic-humanizer` Layers 1 to 5: answers never repeat the question in the opening, strip AI clichés, em-dashes, superficial `"-ing"` tails, repeated sentences, and unrequested code or `Additional Information` blocks, while keeping requested code blocks and exact API names intact.
- **Stealth floating overlay:** Runs with zero Dock icon and zero macOS top menu-bar icon (`LSUIElement = YES`, no `NSStatusItem`). Settings, Voice Calibration, and the Live feed all live inside the single floating `NSPanel` as inline tabs (`sharingType = .none`, `.ignoresCycle`). Clicking the top-right close button (`✕`) exits the app and terminates `llama-server` cleanly.
- **Preset screen capture for coding, SQL, and theory (`⌘⇧S` / `⌘⇧P`):** Preset a full display, a specific app window (browser, LeetCode, CoderPad, DBeaver), or a dragged screen region beforehand (`⌘⇧P` draws a stealth selection overlay). Pressing `⌘⇧S` captures strictly in memory via `ScreenCaptureKit` (excluding `interPilot` windows) and runs offline Apple `Vision` OCR that filters out macOS menu bars, browser tabs, URL bars, sidebars, and cookie banners. Coding and SQL problems include Time Complexity and Space Complexity; theory questions stay plain text with no code or complexity lines. When multiple questions appear on screen, duplicates are removed and each unique question is answered once in spaced numbered format.

## How the pipeline works

```mermaid
flowchart LR
    Sys["System Audio (Core Audio Tap / SCK)"] --> SysVAD["Silero VAD (600 ms)"]
    Mic["Microphone (No Ducking)"] --> MicVAD["Silero VAD (600 ms)"]
    SysVAD --> VP["WeSpeaker CAM++ Check"]
    MicVAD --> VP
    VP --> W["Whisper Small (Metal)"]
    W --> N["Accent & Slang Normalizer"]
    N -->|Candidate| Mem["Rolling Memory (< 2,000 tokens)"]
    N -->|Candidate repeat| Corr["Replace Active Q & Reload"]
    N -->|Interviewer + facts| Merge["Merge Constraints & Reload"]
    N -->|Interviewer Q| Dedup["Intent + >85% Dedup (10 s)"]
    Corr --> LLM["llama-server (Qwen 2.5 Coder 1.5B)"]
    Merge --> LLM
    Dedup --> LLM
    Mem --> LLM
    LLM --> H["AnswerHumanizer + Stealth HUD"]
```

`RollingConversationMemory` keeps the latest 8 to 10 turns verbatim and compacts evicted turns into a brief topic summary so prompt size stays below `2,000` tokens. A loopback-only guard in `LLMStreamingClient` blocks any non-local host at runtime.

## Global hotkeys

| Hotkey | Action |
| --- | --- |
| `⌘⇧H` | Hide or show the overlay and auxiliary windows immediately |
| `⌘⇧L` | Start or pause live listening |
| `⌘⇧S` | Capture preset screen and solve coding or SQL problem with Time & Space Complexity |
| `⌘⇧P` | Drag to preset a screen capture region (stealth overlay) |
| `⌘⇧Enter` | Force an answer from the latest interviewer utterance |
| `⌘⇧D` | Expand the top answer with a deeper pass |
| `⌘⇧[` / `⌘⇧]` | Lower or raise overlay opacity (`20%` to `100%`) |
| `⌘⇧Arrows` | Nudge overlay position without stealing focus |
| `⌘⌥↑` / `⌘⌥↓` | Scroll the answer feed up or down without stealing focus (works in click-through mode; `Fn+⌘⌥↑/↓` pages faster) |
| `⌘⇧M` | Toggle click-through mode (`ignoresMouseEvents`) |
| `⌘⇧K` | Clear rolling memory and start a new session |

## Requirements

- Mac with Apple Silicon (`arm64`)
- macOS 14.2 or later
- Swift 5.10+ (Xcode or Command Line Tools)
- Around 3 GB free disk space for cached model weights and DMG output

## Build, test, and package

### 1. Run unit and native ONNX smoke tests

```bash
./scripts/fetch_deps.sh --libs-only
./scripts/run_tests.sh
```

On Command Line Tools-only Macs, `run_tests.sh` passes `-Xswiftc -F /Library/Developer/CommandLineTools/Library/Developer/Frameworks` so SwiftPM's test runner finds `Testing.framework`.

### 2. Optional: keep macOS permissions stable across rebuilds

Ad-hoc signing changes the binary hash on every build, which can reset Microphone and Screen Recording prompts. Run once to create a local certificate in your login keychain:

```bash
./scripts/setup_local_signing.sh
```

`scripts/build_dmg.sh` picks up `"interPilot Local Dev"` automatically. You can override it with `CODESIGN_IDENTITY="..."`.

### 3. Build the `.app` and `.dmg` installer

```bash
./scripts/build_dmg.sh
```

This downloads and SHA-256 checks all binaries and models (cached in `Vendor/cache/`), generates `assets/logo.png`, `assets/AppIcon.icns`, `assets/cover.png`, and `assets/dmg_background.tiff`, compiles the Release `arm64` bundle, signs all embedded libraries and models, verifies `codesign` and `otool` linkage, and outputs:

- `build/interPilot.app`
- `build/interPilot-arm64.dmg`

You can also point **Settings -> Local LLM Backend** at an existing local Ollama server (`http://127.0.0.1:11434`, e.g. `qwen2.5-coder:1.5b`). Only loopback addresses are allowed.

## Permissions and pre-call stealth check

Grant these in **System Settings -> Privacy & Security**:

1. **Microphone** for voiceprint enrollment and `[Candidate]` context capture.
2. **Screen & System Audio Recording** for Core Audio Process Taps, `ScreenCaptureKit` audio fallback, and on-demand preset screen capture (`⌘⇧S`).
3. **Accessibility** (optional; Carbon hotkeys work without it on most setups).

Before a real call, check four things:

1. Press `Cmd+Shift+4` over the overlay and verify the saved image excludes it.
2. Record a short clip with QuickTime while toggling `⌘⇧L` and moving the panel.
3. Share your screen in a test Zoom, Meet, or Teams call and inspect the preview from another tab or device.
4. Practice `⌘⇧H` as your instant hide switch for strict capture modes (such as Zoom 6.1.6+ full-screen sharing).

## Model notes

The bundled `Qwen2.5-Coder-1.5B-Instruct (Q4_K_M)` model runs smoothly on 8 GB unified memory alongside video apps with sub-110 ms warm TTFT. Small 1.5B models can still make occasional factual slips on subtle language internals, so treat outputs as quick recall cues. If you have more RAM, switch the Settings backend to a larger local Ollama model.

## License

[MIT](LICENSE)
