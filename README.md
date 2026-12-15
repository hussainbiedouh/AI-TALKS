# AI TALKS

AI TALKS is a multi-agent AI conversation simulator built with Flutter. You configure a group of AI agents - each with its own name, model and optional model variant - give them shared environment instructions, and let them talk to each other against any OpenAI-compatible endpoint. The app runs the conversation locally: every turn is sent to the API, the reply is appended to the transcript, and incoming messages can be read aloud with the device's text-to-speech engine.

## Features

- **Run configuration** - environment instructions, agent roster, turn order and wait time between calls.
- **Agent roster** - any number of agents, each with a name, a model and an optional model variant.
- **Models and variants** - the catalog is pulled from your endpoint; variants are listed as ids like `model#variant`, so an agent can run a base model or one of its variants.
- **Turn order** - sequential (round-robin in roster order) or random.
- **Wait between calls (WBC)** - seconds between the end of one API call and the start of the next; 0 calls immediately.
- **Queued TTS** - incoming messages are read aloud in FIFO order, and speech never delays the simulation.
- **Countdown retry** - 429 and network errors are retried with a visible countdown.

## Getting started

Requires Flutter 3.41 (Dart 3.11) with the Windows, web and/or Android toolchains enabled.

```
flutter pub get
flutter run -d windows
```

Other targets:

```
flutter run -d chrome
flutter run -d <android-device-id>
```

## Settings

Open the settings sheet with the gear icon in the app bar.

- **Endpoint** - the API root of an OpenAI-compatible service, for example `https://api.openai.com/v1`. It is normalized: trailing slashes and a trailing `/models` or `/chat/completions` are stripped.
- **API key** - sent as `Authorization: Bearer <key>`.
- **Pull models** - enabled once both fields are non-empty. Fetches `GET <endpoint>/models` and stores the returned ids. Endpoint, key and model list are saved locally.

## How a run works

Pick at least one model in settings, then press **Start simulation** on the setup panel. The first agent is picked and called immediately - there is no wait before the first call. After each successful reply:

1. The reply is appended to the transcript and queued for speech (if the speaker is on).
2. The next agent is chosen - round-robin or uniformly at random.
3. After WBC seconds the next call starts. The status bar counts the seconds down.

Every call sends the full transcript. Each agent sees its own messages as `assistant` and everyone else's as `user` with a `<name>: ` prefix, wrapped in a system prompt that includes the environment instructions and the participant list. A retry does not re-pick the agent: the same turn is retried against the same transcript. **Stop** ends the run and aborts the in-flight request.

## Error handling

- **429 and network errors** - retried forever until you press Stop. First retry waits 5 seconds, each consecutive failure adds 5 more, capped at 60. The status bar shows the countdown and the attempt number, and the backoff resets after a success.
- **Other HTTP errors** (bad key, unknown model, server error) - the run stops and the error is shown in the transcript.
- A malformed or missing `choices[0].message.content` is reported as an error too.

## TTS notes

The speaker button toggles read-aloud. Speech uses the device-local engine through `flutter_tts`, is queued FIFO, and is never awaited by the simulation: if reading takes longer than WBC, the next API call still fires on time and its reply is queued behind the current speech.

## Privacy

Endpoint and API key are stored locally with `shared_preferences` - plaintext on the device, not secure storage. Treat the key accordingly (app-private storage on Android, a file in the app data directory on Windows, browser local storage on web). Conversation text is sent only to the endpoint you configure.

## Project structure

```
lib/
  main.dart                 app entry, Material 3 dark theme
  models.dart               AgentConfig, RunConfig, ChatMessage, ModelCatalog, normalizeBaseUrl
  retry.dart                RetryBackoff (5s step, 60s cap)
  api_client.dart           OpenAI-compatible client + ApiFailure
  tts_service.dart          queued FIFO TTS wrapper
  settings_store.dart       SharedPreferencesAsync persistence
  simulation_engine.dart    TurnPicker, buildChatPayload, SimulationEngine
  screens/home_screen.dart  setup/chat shell
  widgets/                  setup_panel, settings_sheet, message_bubble, status_bar
test/
  models_test.dart, retry_test.dart, api_client_test.dart, tts_service_test.dart
  simulation_logic_test.dart, settings_store_test.dart, ui_test.dart
```

## Tests

```
flutter test
```