# Code audit

- The areas that fit this app: concurrency and the main actor, the dictation path from the key to
  the pasted text, the audio recorder, the in-app updater, the command-line reviewers, meetings.
- The host has no Xcode: the Tests workflow of the pull request builds and tests the change.
- The Mac App Store build is sandboxed, and CI does not build it on a pull request. A change to
  files, processes or permissions says what it does there.
- A visible change stays an open pull request for the owner. A release is a `v*` tag, the owner's.
