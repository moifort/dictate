# Dependencies

- FluidAudio is excluded in `renovate.json`: a weekly watch on a Mac tests it with the real model.
  Never raise it here.
- Sentry is declared in `project.yml` and pinned in the root `Package.resolved`. Change both, version
  and revision, and leave the other pins and the DictateKit manifests alone. When `originHash` or
  anything else needs Xcode to regenerate it, leave the pull request open and say so.
- The host has no Xcode: the Tests workflow of the pull request is the only build. The Release, Website and
  Renovate workflows and the steps that save a cache do not run on a pull request: a major version of
  an action used there stays open for the owner.
