# Native Audio Bridge — Data Flow

## Overview

The Native Audio Bridge is a macOS CLI tool that captures microphone audio, performs on-device speech recognition, detects a hot word, and dispatches the captured command to an output destination (webhook, JSONL file, or both).

## Architecture Diagram

```
┌─────────────────────────────────────────────────────────────────┐
│                    AUDIO INPUT                                   │
│                   AIRHUG 21 Mic                                   │
│                   (device ID 88)                                 │
└──────────────┬──────────────────────────────────────────────────┘
               │
               ▼
┌─────────────────────────────────────────────────────────────────┐
│              AudioEngine (custom wrapper)                        │
│                                                                  │
│  AVAudioEngine tap on inputNode                                  │
│  ┌─────────────────────────────────────────┐                    │
│  │ installTap(onBus: 0, format: native)    │                    │
│  └────────┬────────────────────────────────┘                    │
│           │                                                      │
│     ┌─────┴──────┐                                                │
│     │            │                                                │
│     ▼            ▼                                                │
│  onRawBuffer   processAudioBuffer                                 │
│  (native       (converts to 16kHz                                 │
│   format)       mono Float32)                                     │
└─────┬──────────┬─────────────────────────────────────────────────┘
      │          │
      ▼          ▼
┌──────────┐  ┌──────────────┐
│  Speech   │  │ CommandBuffer│
│Recognizer │  │ (if capturing)│
└────┬─────┘  └──────┬───────┘
     │               │
     ▼               ▼
┌──────────────────────────────────────────────────────┐
│              SFSpeechRecognizer                        │
│  (Apple on-device, partial results enabled)           │
│                                                       │
│  recognitionTask { result, error in                   │
│    result.bestTranscription.formattedString           │
│    → onPartialResult(transcript)                      │
│    result.isFinal → onFinalResult(transcript)         │
│  }                                                    │
└──────────────────────┬───────────────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────────────┐
│            HotWordDetector                            │
│                                                       │
│  process(transcript) →                               │
│    1. Exact match: transcript.contains("hey claw")    │
│    2. Sliding window: last 2 partial transcripts      │
│       joined, check if contains "hey claw"            │
│                                                       │
│  State: idle → listening (on match)                   │
│  Fires: onHotWordDetected callback                    │
└──────────────────────┬───────────────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────────────┐
│  onHotWordDetected →                                  │
│    StateManager: idle → listening                    │
│    CommandBuffer.startCapture()                       │
│                                                       │
│  Now CommandBuffer collects 16kHz audio chunks       │
│  Silence detection runs (100ms timer)                 │
│  When RMS < threshold for silenceTimeoutMs:           │
│    → onSilenceDetected fires                          │
└──────────────────────┬───────────────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────────────┐
│  onSilenceDetected →                                 │
│    StateManager: listening → processing               │
│    transcript = speechRecognizer.currentTranscript     │
│    commandBuffer.stopCapture()                        │
│                                                       │
│  CommandProcessor.preparePayload(transcript):         │
│    - sanitize: trim, lowercase, collapse whitespace  │
│    - Returns DispatchPayload {                        │
│        message: "what's the weather",                │
│        name: "AudioBridge",                           │
│        agentId: "audio-bridge",                       │
│        wakeMode: "now"                                │
│      }                                                │
│                                                       │
│  StateManager: processing → dispatching              │
└──────────────────────┬───────────────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────────────┐
│              OutputManager                            │
│                                                       │
│  Mode: webhook  → WebhookDispatcher                   │
│    POST to webhookURL                                 │
│    Authorization: Bearer ***               │
│    Body: JSON(DispatchPayload)                        │
│    Retry: 3 attempts, exponential backoff             │
│                                                       │
│  Mode: jsonlFile → append to JSONL file               │
│    One JSON object per line: {"message":"...","name":│
│    "AudioBridge","agentId":"audio-bridge","wakeMode":  │
│    "now"}                                              │
│    Uses NSFileCoordinator for thread-safe writes      │
│                                                       │
│  Mode: both → parallel webhook + file                 │
│                                                       │
│  StateManager: dispatching → idle                     │
│  HotWordDetector.reset()                               │
└──────────────────────────────────────────────────────┘
```

## Component Reference

| Component | File | Purpose |
|-----------|------|---------|
| `AudioEngine` | `AudioEngine.swift` | Wraps `AVAudioEngine`, installs tap on input node, splits audio into raw buffer (for speech recognizer) and converted 16kHz mono (for command buffer) |
| `SpeechRecognizer` | `SpeechRecognizer.swift` | Wraps `SFSpeechRecognizer`, feeds raw audio buffers, emits partial/final transcripts via callbacks |
| `HotWordDetector` | `HotWordDetector.swift` | Pattern-matches partial transcripts against configured hot word. Uses exact match + sliding 2-transcript window. Manages idle/listening state |
| `CommandBuffer` | `CommandBuffer.swift` | Collects 16kHz audio chunks while capturing. RMS-based silence detection with configurable threshold and timeout |
| `CommandProcessor` | `CommandProcessor.swift` | Sanitizes transcript, wraps in `DispatchPayload` with agent metadata |
| `StateManager` | `StateManager.swift` | Thread-safe state machine: idle → listening → processing → dispatching → idle |
| `OutputManager` | `OutputManager.swift` | Routes payload to webhook, JSONL file, or both based on config |
| `WebhookDispatcher` | `WebhookDispatcher.swift` | HTTP POST with Bearer auth, 3 retries with exponential backoff |
| `ConfigurationManager` | `ConfigurationManager.swift` | Flat-key YAML config parser with env var overrides |

## State Machine

```
idle ──(hot word detected)──→ listening
                                 │
                                 │ (silence detected after
                                 │  silenceTimeoutMs of
                                 │  audio below threshold)
                                 ▼
                             processing
                                 │
                                 │ (payload prepared,
                                 │  output dispatched)
                                 ▼
                             dispatching
                                 │
                                 │ (output succeeded/failed,
                                 │  reset hot word detector)
                                 ▼
                               idle
```

## Output Payload Format

The dispatch payload sent to webhook or JSONL file:

```json
{
  "message": "whats the weather",
  "name": "AudioBridge",
  "agentId": "audio-bridge",
  "wakeMode": "now"
}
```

- `message` — sanitized user command (lowercased, whitespace-collapsed)
- `name` — bridge identifier (default: "AudioBridge")
- `agentId` — agent endpoint identifier (default: "audio-bridge")
- `wakeMode` — wake mode indicator (default: "now")

## What Is NOT in the Pipeline

- **No audio feedback** — no beep or chime when hot word is detected or command is captured
- **No response playback** — no mechanism to speak a response back through the speaker
- **No conversation state** — fire-and-forget. After dispatch, resets to idle and waits for next hot word
- **No transcript persistence** — partial transcripts are ephemeral, used only for hot word matching. Only the final dispatch payload is saved (if JSONL mode is enabled)
- **No speaker diarization** — all audio is treated as a single speaker

## Integration Plans

### Hermes Agent Integration (JSONL Monitor Gateway)

Instead of the OpenClaw webhook, a Hermes-side monitor can watch the JSONL output file and forward commands to the agent. This approach:

- Avoids network round-trips for local runs
- No webhook token management
- Hermes controls the polling cadence and retry logic
- Bridge stays focused on audio capture and transcription

The bridge runs in `jsonlFile` mode, writing one JSON line per recognized command. A Hermes cron job or watcher script reads new lines and dispatches them as agent messages.

### Audio Feedback

Audio feedback (beep/chime) should be added at two points:
1. **Hot word detected** — confirm the bridge heard the wake word
2. **Command dispatched** — confirm the command was captured and sent

This may be a separate playback component rather than embedded in the audio capture bridge, depending on whether response playback is also needed.