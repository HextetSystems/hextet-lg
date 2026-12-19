# Gitea Actions

Gitea is the only CI and release execution platform and is authoritative for
source and releases. GitHub remains a passive source mirror and receives a
verified copy of each release plus the GHCR image. GitHub Actions and
Dependabot are retired; Renovate is operated centrally and discovers this repo.

## Runner and CI

Enable Actions and provide the `debian-13` runner used by the other modernized
repositories. It needs Docker with Buildx, package installation rights, and
network access to pinned GitHub Actions, Go modules, GoReleaser, govulncheck,
Docker Hub, and the test fixture images. Every CI/release job installs required
CLI packages and checks command availability before use; jq is explicitly
installed in each job that uses it, including release-only asset scripts. The
Docker jobs also check Buildx and daemon access before building. CI runs formatting/module checks,
build, vet, normal and race tests, govulncheck, release-script regression tests,
GoReleaser validation, then builds and smoke-tests one linux/amd64 image.

## Release flow

A pushed `vMAJOR.MINOR.PATCH[-prerelease]` tag must point to a commit reachable
from `main`. GoReleaser builds linux/amd64 and linux/arm64 standalone archives
and publishes them with SHA-256 checksums to Gitea. A dependent job downloads
and verifies the Gitea linux/amd64 archive and its tag commit, assembles one
amd64 Distroless image from that exact executable, verifies its SHA-256 against
the archive, and runs the container smoke test. The same image is tagged and
pushed to the Gitea registry and GHCR. Another dependent job copies the Gitea
assets unchanged to a draft GitHub release, verifies their hashes, and then
publishes it. No job pushes a branch or rebuilds release binaries.

## Credentials and settings to verify

Organization Actions secrets `REGISTRY_USERNAME` and `REGISTRY_TOKEN` are used
for Gitea package write access. `GH_RELEASE_TOKEN` must have `Contents: write`
on `HextetSystems/hextet-lg`. GHCR publication also needs an account username
and token with `write:packages`; the workflow expects `GHCR_USERNAME` and
`GHCR_TOKEN`. Confirm repository/org Actions secret visibility before the first
release. A Gitea release job additionally needs the built-in `GITEA_TOKEN` to
create releases and upload `.tar.gz` and `.txt` assets. Keep GitHub Actions
disabled on the mirrored repository so it cannot run legacy workflows.

## Release candidate acceptance

For the first candidate, wait for passing Gitea CI on `main`, then tag an
annotated `vX.Y.Z-rc.N` without moving an existing tag. Verify the Gitea
archives and checksums, matching GitHub release assets, and the amd64 image in
both registries. Pull the Gitea image and verify its digest, version output,
image labels, nonroot identity, CA bundle, native healthcheck (including
`healthcheck --backends`), dual-stack listeners, backend TLS/DNS fixtures,
ASN cache persistence, read-only root, dropped capabilities, no-new-privileges,
and SIGTERM shutdown. Run the candidate against a staging deployment using the
same config and data paths as production. Promote by cutting a stable tag from
the accepted commit; do not move the candidate tag.

## Production registry migration and rollback

The production Ansible consumer is currently GHCR-based, digest-pinned, and
uses UID 65532-compatible read-only mounts. It runs the native binary health
check during candidate validation and reports backend health with
`/hextet-lg healthcheck --backends`. Migration is an operator change in
Ansible: change only the image registry/release digest and add Docker registry
authentication for the Gitea package if it is private. Use a least-privilege
read-only package token stored in the existing secret/Vault mechanism; never
put credentials in inventory, Compose, or repository files. Verify Docker's
host login context used by the Ansible pull task can authenticate to the new
registry. Keep the prior GHCR digest available through the acceptance period.

Deploy first to staging, then canary production with the same immutable digest.
The existing Ansible flow validates a candidate before replacing the running
container, so a failed candidate should leave the prior service untouched. If
post-switch checks fail, restore the recorded GHCR digest in Ansible and rerun
the deployment. Do not delete the old image or change production as part of
this repository change. Registry parity, credentials, and the candidate
digest must be confirmed before the operator changes Ansible.
