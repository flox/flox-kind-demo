# GitHub Actions runner on the Flox shim: design

Date: 2026-12-21. Status: draft, waiting for approval.

## Intent

An earlier proof of concept showed that GitHub Actions jobs can use a
host `/nix/store` instead of pulling images. The next step is ARC
(Actions Runner Controller) with the Flox containerd shim, first on kind.
This demo gets a local runner example so anyone can see a GitHub Actions
job run from a Flox environment, with no image built for it.

## Goals

- `just runner` installs ARC into the existing `flox-shim` kind cluster
  and registers a runner scale set on the user's own private repo.
- The runner pod runs on the `flox` runtime class, so every step of a job
  sees the environment's tools.
- An example workflow proves the tools came from Flox.
- `just up` stays as it is, so the demo still works without a GitHub repo.

## Non-goals

- Container mode (`kubernetes`) and a per-job choice of environment. That
  is the next step (approach B below).
- Managed clusters.
- Job isolation beyond plain ARC. The job runs in the runner pod, as uid
  1001, one job per pod.

## Anti-goals

- A runner registered on a public repo. Fork pull requests would run code
  on the laptop, so the demo never targets `flox/flox-kind-demo` itself.
- A personal FloxHub token readable by job code.

## Approaches

- **A. Runner pod on the `flox` runtime (chosen).** The stock
  `ghcr.io/actions/actions-runner` image with `runtimeClassName: flox` and
  the `flox.dev/environment` annotation. The shim activates the
  environment for the runner and everything it starts. Fewest moving
  parts; earlier feasibility notes call it the simplest route.
- **B. Container mode.** The runner pod runs normally and the k8s hook
  starts a job pod on the `flox` runtime. Closer to the PoC's isolation
  and opens per-job environments, but every workflow needs a
  `container: image:`, a work volume, and a cold node must beat the
  prepare timeout. Kept as the next step.
- **C. Fully imageless runner.** The runner itself from a Flox
  environment on a minimal image. Most unknowns (self-update, bundled
  node, ARC's expected paths). Rejected for a first demo.

## Decisions

- **Repo:** the user's own private repo, read from `GITHUB_REPO_URL`
  (`https://github.com/<owner>/<repo>`). `just runner` stops with an
  error when it is unset.
- **GitHub login:** `gh auth token`, stored as the secret ARC's
  `githubConfigSecret` reads. Only the controller and listener read it;
  runner pods get a one-time registration and never see it. The README
  gets a security note like the FloxHub one: the token reaches every repo
  the `gh` login can, and it stays inside the local cluster.
- **ARC:** the two Helm charts
  `oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller`
  and `.../gha-runner-scale-set`, one pinned version for both. The
  controller and listener run on the normal runtime. Helm is added to the
  demo's Flox environment.
- **Scale set:** named `flox-runners` (the `runs-on:` label), min 0 and
  max 2 runners, `runtimeClassName: flox`, annotation
  `flox.dev/environment`, `ACTIONS_RUNNER_REQUIRE_JOB_CONTAINER=false`,
  no container mode. Its values live in `arc-runner.yaml`.
- **Environment (my call):** a small public environment in
  `envs/gha-runner` with `hello`, `jq` and `git`, pushed as
  `garbas/gha-runner` like `garbas/claude-sandbox`, with a
  `just push-runner-env` recipe. Activation mode `run`, to keep `LD_AUDIT`
  out of the runner's own node and .NET.
- **No FloxHub token in the runner pod (my call):** the environment is
  public, so the `floxhub-token` secret is not mounted. The shim gives
  that token to every process in the pod, and job code would read it.
- **Example workflow:** `examples/flox-runner.yml`, for the user to copy
  into their repo's `.github/workflows/`. It runs on `flox-runners` and
  does `actions/checkout`, `which hello jq`, `hello`, and
  `env | grep -i flox`, showing the tools resolve under `/nix/store`.
- **Teardown:** `just runner-down` uninstalls the scale set and the
  controller. `just down` already deletes the whole cluster.

## Open risks, settled by a spike before the README is written

1. The activated environment reaches every step through `run.sh`, the
   Listener and the Worker.
2. The shim pulls a public environment with no token mounted.
3. The shim's non-root support (containerd-shim-flox 1.2.0, in
   `ghcr.io/flox/flox-kind:latest`) works for uid 1001.
4. The runner's own node (for `actions/checkout`) still works inside the
   activated environment.

If 1 or 4 fails, stop and come back before changing approach.

## Left to the builder

- Exact chart version, resource requests, and recipe output text.
- README wording, inside the decisions above.
