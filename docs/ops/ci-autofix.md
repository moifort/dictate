# CI repair

- The host has no Xcode: the Tests workflow of the pull request is the only build.
- On `main` only: the Release build cache in `test.yml`, the saving of the Debug cache, the Website
  and the Renovate workflows. A repair there is proved by the run that follows the merge.
- The Release workflow runs on a `v*` tag, the owner's. Never create, move or rerun one that publishes:
  report its failure with the correction.
