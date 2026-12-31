# Release of the Mac app

- One tag, `v<version>`, ships everything: the GitHub release, which the in-app updater and the Homebrew cask
  follow, and the Mac App Store. There is no iOS, no Android, no server and no `CHANGELOG.md`. The host has no
  Xcode: the Tests workflow is the only build before the tag.
- What goes out is what changed under `Dictate/`, `Packages/` and `project.yml` since the last `v*` tag. The App Store
  can be several versions behind: `https://itunes.apple.com/lookup?id=6823997461&country=fr` gives the one on sale.
- **Notes of the GitHub release**: the message of the annotated tag, in English, in the format of the previous tags
  (`git tag -l --format='%(contents)' v1.15.0`): a subject `Dictate <version>`, an empty line, then `New`, `Improved`,
  `Fixed`, those with content only. They cover the changes since the last tag.
- **Notes of the App Store**: `whats_new` in every locale of `scripts/app-store/listing.yml`, through the pull request of
  the release. They cover everything since the version on sale in the App Store, and only what the App Store build
  has: [app-store.md](../app-store.md) lists what it leaves out (reviewers other than Apple Intelligence, updater,
  pasting into other apps). No emoji, 4000 characters at most. Change no other text of the listing, except a
  sentence the release makes false.
- **Before the tag**, `gh variable list` shows `APP_STORE_UPLOAD` at `true`. Otherwise the release would stay on GitHub
  alone: hold it and tell the owner. Hold it too while a version sent earlier is not on sale yet.
- **After the tag**, three things are checked: the GitHub release with its `.dmg` and `.zip`, the steps « Upload to App
  Store Connect » and « Submit for review » of the job « Mac App Store upload » (a skipped step is not a success:
  read its notice), then the version on sale.
- **Sent to Apple** means that the step « Submit for review » succeeded. A tag without it is not in review, and holds
  nothing.
- **A release on GitHub alone**: when nothing since the version on sale is in the App Store build, `whats_new` stays as it
  is in every locale, and the App Store job skips with a notice that says so. The release is then finished
  (`verified`) once the GitHub release is out. The next one tells the App Store everything since the version on sale.
- `whats_new` is rewritten in every locale or in none: the job fails when only some have changed.
- There is no tag for one channel alone. When the App Store job failed and GitHub was published, run the failed job
  again: it sends neither the build nor the submission twice. When the code or the notes must change, release the
  next third number.
