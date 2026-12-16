# Meeting recording

Record a Google Meet call, then turn it into a transcript, minutes or
anything a prompt asks for. Option B of the proposal: recording, automatic
detection of Meet, speakers told apart.

## Decisions

- **Two tracks.** The microphone is "Me"; the Mac's output (Core Audio
  process tap, macOS 14.2+) is the other participants. Diarization runs on
  the output track only, to tell those apart ("Participant 1, 2…", renamed
  by the user).
- **Dictation is off while recording.** Pressing the dictation key shows,
  in the pill, that dictation is paused during a meeting recording, and
  nothing else happens.
- **Speakers, not headphones**, is the usual setup: the microphone hears the
  other participants too. Echo is removed (see Spike), otherwise the
  transcript would carry their words twice, once under "Me".
- **No consent prompt** at the start of a recording.
- **Detection.** When the active tab is `meet.google.com`, Dictate offers to
  record; it never starts on its own.
- **After the stop**, Parakeet transcribes both tracks on the Mac, then a
  window offers: timestamped transcript (no LLM), minutes (decisions,
  actions with owner and due date, open points), short summary, follow-up
  email, custom prompt saved as a template. The result is Markdown, saved
  under `~/Documents/Dictate/Meetings/` and copied to the clipboard.
- **LLM.** Sonnet through the `claude` CLI and the user's subscription, one
  process per job (no warm process, a long timeout); an hour is about 13k
  tokens, sent in one piece. API keys as for dictation otherwise. Apple
  Intelligence's context is too short for an hour: not offered here.
- **Mac App Store build.** The sandbox keeps the `claude` CLI out of reach
  (`Dictate/App/Distribution.swift`), and a subscription token may only be
  used by Claude Code itself: API keys only there.
- Not done: live transcript during the call.

## Spike (before any app code)

`scripts/spikes/meeting-audio.swift` answers, during a real call on
speakers:

1. Does the process tap hear the other participants?
2. Does the microphone still hear the user while Meet holds it (`raw`), or
   does macOS mute it for other apps, as it does for Meet in Safari?
3. With Apple's voice processing (`vp`), is the user audible, and are the
   other participants' voices gone from the microphone track?

If (3) fails, fall back to text: transcribe both tracks and drop the words
of the microphone track that repeat, at the same time, words of the output
track.

## Plan once the spike passes

1. `MeetingRecorder` in DictateKit: tap + microphone to two files on disk
   (an hour of float samples does not belong in memory).
2. Recording state in `DictationController`: the key shows the paused
   message; the pill shows the recording and its duration, with stop.
3. Meet detection from the active tab URL (`ActiveWindow`).
4. Transcription of the files (`AsrManager.transcribe(url:)`, disk-backed
   past its threshold), diarization of the output track, merge by
   timestamp into `[00:12:03] Me: …` lines.
5. Results window: the actions above, Claude CLI one-shot, Markdown export.
6. Long-form quality check on real French meetings (seams between the
   15 s windows, see FluidAudio's `Documentation/ASR/LongTranscription.md`).
