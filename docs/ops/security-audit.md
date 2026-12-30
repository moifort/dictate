# Security audit

- Two builds: Developer ID (no sandbox) and Mac App Store (sandboxed, `APP_STORE` in the code,
  without the updater and the cloud reviewers of dictation). Say which one a finding concerns.
- Where to look, without stopping there: `Dictate/Update`, `Dictate/System`, `Dictate/Enhancer`,
  `Dictate/Corpus`, `Dictate/App` (uninstaller, migration, error reports), the meetings in
  `Dictate/Core`, the model downloads in DictateKit and `Dictate/Transcriber`, `.github/workflows` and
  `.github/actions`.
- What the app promises its users is in `site/privacy.html`: check the code against it.
- The findings go in the private report. This repository is public.
