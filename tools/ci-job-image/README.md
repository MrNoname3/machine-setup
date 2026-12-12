# ci-job-image — the CI runners' ubuntu-latest image

The image the [ci-runner](../../roles/ci-runner/README.md) role's runners run
`ubuntu-latest` jobs in: Ubuntu 26.04 with node for the JavaScript actions and
Python 3.15 ([Containerfile](Containerfile), its header says what is in it).
`.github/workflows/ci-job-image.yml` builds it on the GitHub mirror and from
`main` pushes it to ghcr.io; the role's README, *The job image*, covers the
tags, going back and the cleanup.
