# Dictate

[![Latest release](https://img.shields.io/github/v/release/moifort/dictate?label=release)](https://github.com/moifort/dictate/releases/latest)
[![macOS 27, Apple Silicon](https://img.shields.io/badge/macOS-27%20%C2%B7%20Apple%20Silicon-black?logo=apple)](#get-it)
[![Homebrew](https://img.shields.io/badge/brew-moifort%2Ftap%2Fdictate-orange?logo=homebrew)](#get-it)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**Hold `control`, speak, release: your words appear wherever you are typing.**

Dictate is push-to-talk dictation for the Mac. It works in any app — mail,
notes, chat, code editor, terminal — and turns what you say into clean,
ready-to-send text.

<p align="center">
  <img src="docs/assets/demo.gif" width="800" alt="Dictating an email in Mail: holding control shows a pill with the voice waves, releasing shows a spinner while the AI reviews the sentence, then the clean text appears at the cursor">
</p>

## What it does

- **Push-to-talk on `control`** (or `fn`, in Settings). Hold the key while you
  speak, release it when you are done. No window to open, no button to click.
  No waiting either: hold the key again while the last sentence is still being
  cleaned up and keep talking. Sentences land in the order you said them.
- **Text lands at the cursor.** The sentence is typed into whatever field has
  focus. If none does, it waits in the clipboard, ready to paste. In the
  Claude app, Return is pressed for you and the message is sent. Pick the apps
  where that happens, or turn it off, in Settings → Dictation.
- **Easier reading.** By default, the reviewer removes fillers and simplifies
  wordy sentences while keeping your meaning and tone. “Well, um, that works
  well for me” becomes “That works well for me.” Turn off **Simplify sentences**
  in Settings → Review to keep your phrasing. The reviewer still fixes
  punctuation, capitalization, false starts and misheard technical terms.
- **Follows your self-corrections.** Say the wrong word, then "pardon" (or
  "sorry", "no", "I mean") and the right one: only the correction is written.
  "Tuesday, sorry, Wednesday" becomes "Wednesday". A real "sorry" stays.
- **Formatting by voice.** Say "colon", "new line", "bullet list", "in bold",
  "heading" or "in parentheses" (in French: « deux points », « à la ligne »,
  « liste à puces », « en gras », « titre principal », « entre parenthèses »)
  and the reviewer writes the punctuation, the line breaks and the Markdown.
  Used in a sentence ("the bug is on line 12"), these words stay as words.
  Turn it off in Settings → Review.
- **Emojis by voice.** Say "emoji rocket" or "smiley crying with laughter" and
  🚀 or 😂 lands in the text. Just mentioning one ("send me a smiley") stays
  words. Turn it off in Settings → Review.
- **Adapts to where you are.** The tone of the cleanup follows the app: a bit
  more polished in a mail, direct in a chat, raw and technical in a code editor
  or a terminal.
- **Private by design.** Speech is transcribed on your Mac with Parakeet; the
  audio never leaves it. The cleanup can use your own subscription through the
  official CLI when installed and signed in — Claude (Haiku 4.5, no thinking
  pass, via Claude Code or the Claude app), OpenAI (via Codex CLI with a
  ChatGPT subscription) or Gemini (Flash-Lite via Gemini CLI with a Google
  account) — or else Apple Intelligence's on-device model, so nothing leaves
  the Mac. No subscription? Paste an API key for Claude, OpenAI (GPT-5.4 nano,
  no reasoning) or Gemini (3.5 Flash-Lite): each runs its fastest model, and
  the key stays in the keychain. Until you pick, Dictate takes the first it
  finds: Claude, OpenAI, Gemini, then Apple Intelligence. Pick another in
  Settings, or turn the cleanup off entirely. If a subscription gets signed
  out, the pill says so, Apple Intelligence steps in and the menu signs it back
  in with one click; a reply that strays from what you said is dropped for the
  raw transcript. Crashes and errors are reported to Sentry without any of your
  text, paths or keys; turn the reports off in Settings → General.
- **Your language, your words.** Pick the dictation language among 25
  European languages and add your own
  vocabulary — names, jargon, product terms — so they come out spelled right.
  The app itself speaks the same 25 languages, following your Mac's language,
  and falls back to English for any other.
- **Discreet.** A small pill at the bottom of the screen shows that Dictate is
  listening, then working, and disappears. While you speak, a spinner beside
  the waves tells that earlier sentences are still on their way. When it
  heard nothing, a crossed-out speaker says so; a press of under a second
  passes silently. It records from the microphone selected in macOS; AirPods
  and other Bluetooth headsets take a couple of seconds to switch to their
  call profile, and the pill only turns to listening once they can hear you.
  Only the microphone is opened, so headphones used just for listening are
  left alone; during a FaceTime or Meet call, macOS keeps the microphone for
  the call and Dictate hears nothing.
- **Your calls, transcribed.** Record a Google Meet call from the menu, or in
  one click when Dictate spots one in the browser. Your microphone is you, the
  Mac's sound is the others: both are transcribed on the Mac, each voice told
  apart, the speakers' echo removed, into timed lines (`[00:12:03] Me: …`).
  Dictation pauses meanwhile. A window then names the participants (Claude
  suggests the names said during the call) and turns the call into the
  minutes, a summary, the follow-up email or anything you ask, with Sonnet;
  the result is saved as Markdown in Documents › Dictate › Meetings and
  copied. A call in Safari is not heard yet: use Chrome.
- **Your numbers.** A statistics window charts words, dictations, speaking
  pace and the delay before the text appears, by day, week or year. The
  delay chart comes first; when Apple Intelligence stood in for Claude
  during the period, it shows one model at a time, median included. Below
  it, the time you saved: what the same words would have taken to type at
  40 words per minute, less the time spent speaking and waiting.

## Get it

The website, [dictate.polyforms.co](https://dictate.polyforms.co/),
shows what a dictation looks like and links to the latest download.

Download the latest `Dictate-<version>.dmg` from
[Releases](https://github.com/moifort/dictate/releases/latest), open it, drag
Dictate onto Applications and launch it. A short setup walks you through the
permissions. Dictate then keeps itself up to date.

Or, with [Homebrew](https://brew.sh):

```bash
brew install --cask moifort/tap/dictate
```

Requires macOS 27 on Apple Silicon.

## License

Dictate is made by Polyforms and released under the [MIT License](LICENSE).
