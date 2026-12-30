# Sentry errors

- The Sentry project is `dictate-macos`, organization `polyforms`. Releases read `dictate@<version>+<build>`.
- What an event holds, and what is never sent: "Error reporting" in
  [DEVELOPMENT.md](../DEVELOPMENT.md).
- The host has no Xcode. The Tests workflow of the pull request is the only build: merge once it is
  green, never before.
- A fix reaches people with the next `v*` tag, which belongs to the owner. Mark the issue
  `resolvedInNextRelease` after the merge, and never create a tag.
- A hang that no test can reproduce is reported as unproven until a released version that carries
  the fix stops reporting it.
