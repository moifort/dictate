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

### First runs, without Meet (2026-12-16, macOS 27.2)

`say` on the speakers, nobody talking, 15 s per mode:

- Tap: hears the output in both modes.
- `raw`: microphone 17.5 dB above its silent level while the speakers play.
- `vp`: 2.4 dB, echo mostly gone. Voice processing also lowers the output
  by about 8 dB, ducking set to its minimum.
- `vp` microphone: 9 channels, all identical; channel 0 is enough.
- With `vp`, the output device gains input streams: the tap's buffer is the
  last of the aggregate device's buffer list, not the first. Touching
  `mainMixerNode` makes `engine.start()` fail with -10875.

### During a Meet call on speakers (2026-12-16, output volume 13 %)

60 s per mode: 20 s the other participant alone, 20 s the user alone,
20 s silence.

- `raw`: (1) yes, the tap hears the other participant (peaks -2 dBFS).
  (2) yes, the microphone hears the user (-30 to -44 dBFS) while Meet holds
  it; it comes as 3 channels then. No echo: while the other participant
  speaks, the microphone sits at -87 dB RMS, under the room's noise, as if
  Meet's own voice processing reached our input too. To confirm louder.
- `vp`: the tap goes silent (two runs, 56 of 60 s at digital zero) while the
  other participant speaks: our own voice processing takes Meet's output out
  of the global tap. Not usable as is.
- `raw` again at 69 % output volume: the echo is there. While the other
  participant speaks (system -25 dB RMS), the microphone rises to -62 to
  -67 dB RMS, 10 dB above its floor and about as loud as the user's own
  voice in the same run (-65 to -70 dB RMS). The 3 channels differ: the raw
  microphone array, not Meet's processed signal. At 13 % the echo was only
  under the noise floor.

**Answers.** (1) yes. (2) yes, with Meet in Chrome. (3) no: our voice
processing hides Meet from the tap, and without it the microphone carries
the other participants at the user's own level. Next: the text
de-duplication fallback, or acoustic echo cancellation that uses the tap as
its reference (WebRTC AEC3 style), since the exact far-end signal is there.

**Decision: text de-duplication** (2026-12-16). Validated by
`scripts/spikes/MeetingDedup` on the 69 % run: Parakeet transcribes the echo
in full on the microphone track (the other participant's 18 words), and
dropping each microphone word that matches a system word starting within
1.5 s removes all 18 and keeps all 17 of the user's. Matching needs numbers
spelled out (Parakeet writes "2" on one track, "deux" on the other), case,
accents and punctuation folded, and a similarity of 0.75 (edit distance).
The echo's words start 0.1 to 0.3 s before the original's in the timings,
so the window can shrink. Untested: double-talk, where a word both sides
say at once ("oui") would be lost on the user's side.

- The aggregate device's buffer list changes during a run (1 then 2
  buffers): the script writes each to `system-<index>.caf` and copies the
  loudest to `system.caf`.

## Plan once the spike passes

1. Done: `MeetingRecorder` in DictateKit. Raw microphone (`QueueCapture`)
   and a mono global tap that leaves Dictate's own sounds out, each to a
   16 kHz mono 16-bit file (about 115 MB an hour). The tap delivers nothing
   while no app plays (the output device stops, the aggregate with it), and
   the microphone opens about 0.5 s after the tap: both writers place each
   buffer by its host time and write the gaps as silence, so the two tracks
   share one timeline (checked: same length, words within 0.1 s).
   `scripts/spikes/MeetingDedup` also has `MeetingRecord` to try it.
2. Done: recording state in `DictationController`: the key shows the paused
   message; the pill shows the recording and its duration, with stop.
3. Done: Meet detection from the front tab's URL and title (browsers only,
   not in the App Store build), offered once per meeting code.
4. Done: `MeetingTranscriber` in DictateKit, run by `MeetingTranscription`
   once a call stops; it writes `transcription.txt` in the call's folder.
   - Both tracks go through `AsrManager.transcribe(url:)`, disk-backed past
     its threshold, on a second copy of Parakeet freed afterwards, so
     dictation never waits behind an hour of audio.
   - System words under 0.5 confidence are dropped: on the 69 % Meet call
     the faint return of the user's voice on the output came out as English
     words at 0.05 to 0.37, the participants at 0.96 and up.
   - Echo off the microphone's words (`MeetingTranscript.removingEcho`).
   - FluidAudio's offline diarizer (VBx, 21 MB of models fetched on first
     use) numbers the other voices in the order they first speak; a word
     goes to the turn holding it, else the nearest.
   - Echo the text matching misses (misheard on one track: "comptes" for
     "points") goes by its level: on the 15:05 call the echo reached the
     microphone about 45 dB under the system track, the user's words over
     a silent system. Each call's gap comes from the echo found by text;
     a word under a loud system and within 6 dB of that gap is echo
     (`LevelEnvelope`, 20 ms frames read in chunks). 5 more echo words gone
     on that call, 3 on the 14:53 one, none of the user's.
   - Both sides interleave by time; a speaker change or 2 s of silence
     starts a new `[00:12:03] Moi : …` line. Three words or fewer said over
     someone who goes on are an aside, set after that speech.
   - The 60 s Meet call: 2.5 s on the M1 Pro, every echo word gone, the
     user's words all kept. `MeetingTranscribe` in the spike package runs
     it on any call folder.
   - Open question: a Meet call in Safari left the output track silent
     (2026-12-16 13:21). Safari plays the call through Apple's voice
     processing (`VPAUAggregateAudioDevice` in the WebKit GPU process); an
     ordinary Safari video, and voice processing in another process, are
     captured. Chrome calls are. Untested: a tap on the WebKit GPU
     processes only during a Safari call.
5. Results window: the actions above, Claude CLI one-shot, Markdown export.
6. Long-form quality check on real French meetings (seams between the
   15 s windows, see FluidAudio's `Documentation/ASR/LongTranscription.md`).
