# Performance audit

- The waits that matter, in order: from the key released to the text pasted, from the key pressed to
  the recording, launch, opening the settings, statistics and meeting windows, and the cost at rest.
- The app sends no timing (`tracesSampleRate` is 0). Sentry project `dictate-macos` only reports
  hangs of two seconds or more.
- The Parakeet model is absent from the runners, so its tests skip themselves: no gain is claimed on
  transcription itself. FluidAudio has its own weekly watch on a Mac that holds the model.
- Turning traces on, or sending any new measure, is the owner's decision.
