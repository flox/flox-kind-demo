# GitHub Actions runner on the Flox shim: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use
> superpowers:subagent-driven-development or superpowers:executing-plans to
> implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for
> tracking.

**Goal:** `just runner` adds an ARC runner scale set on the `flox` runtime
to the kind demo, registered on the user's own private repo.

**Architecture:** ARC's two Helm charts install into the `flox-shim` kind
cluster. The scale set's runner pod uses the stock runner image with
`runtimeClassName: flox`, so the shim activates a public Flox environment
for the runner and every step. An example workflow proves the tools came
from Flox.

**Tech Stack:** kind, containerd-shim-flox, ARC
(`gha-runner-scale-set` 0.15.1), Helm, just, Flox.

**Spec:** `docs/superpowers/specs/2026-12-21-arc-runner-design.md`

## Global Constraints

- Scale set name and `runs-on:` label: `flox-runners`; min 0, max 2.
- Repo from `GITHUB_REPO_URL`; GitHub login from `gh auth token`.
- Runner pod: `runtimeClassName: flox`, `flox.dev/environment:
  garbas/gha-runner`, `flox.dev/activate-mode: run`,
  `ACTIONS_RUNNER_REQUIRE_JOB_CONTAINER=false`, no container mode.
- No `floxhub-token` mount in the runner pod.
- Environment `envs/gha-runner`: `hello`, `jq`, `git`; pushed as
  `garbas/gha-runner`.
- `just up` unchanged in behaviour.
- Markdown: 80 characters per line, spaced table separators.
- Never register a runner on `flox/flox-kind-demo` (public).

## Review Focus

- `GITHUB_REPO_URL` unset or `gh` logged out: `just runner` stops before
  touching the cluster, with a message naming what is missing.
- `just runner` run twice: second run upgrades in place, no error.
- `just runner` before `just up`: fails with a clear kubectl error, not a
  half install.
- `just runner-down` with nothing installed: exits 0.
- A job that checks the tools on a cold node: pod start includes the
  environment pull; the workflow must not time out on it.

---

### Task 1: Runner environment and Helm

**Files:**
- Create: `envs/gha-runner/.flox/` (via `flox init`)
- Modify: `.flox/env/manifest.toml` (add `kubernetes-helm`)
- Modify: `Justfile` (add `push-runner-env`)

- [ ] **Step 1:** `flox init -d envs/gha-runner`, then
  `flox install -d envs/gha-runner hello jq git`. Set
  `[options] activate.mode = "run"` in its manifest.
- [ ] **Step 2:** add `helm.pkg-path = "kubernetes-helm"` to the demo
  manifest.
- [ ] **Step 3:** add recipe `push-runner-env` running
  `flox push -d envs/gha-runner --owner garbas`, next to
  `push-sandbox-env`.
- [ ] **Step 4: Verify.**
  Run: `flox activate -d envs/gha-runner -- sh -c 'hello && jq --version'`
  and `flox activate -- helm version --short`.
  Expected: `Hello, world!`, a jq version, a `v3`/`v4` helm version.
- [ ] **Step 5:** `just push-runner-env`.
  Expected: `garbas/gha-runner` visible in `flox search` or
  `flox pull -r garbas/gha-runner` from a scratch dir works logged out.
- [ ] **Step 6: Commit.**

### Task 2: ARC install recipes and values

**Files:**
- Create: `arc-runner.yaml` (scale set Helm values)
- Modify: `Justfile` (add `runner`, `runner-down`)

**Interfaces:**
- Consumes: `garbas/gha-runner` from Task 1.
- Produces: namespaces `arc-systems` (controller) and `arc-runners`
  (scale set); Helm releases `arc` and `flox-runners`; secret
  `github-token` in `arc-runners` with key `github_token`.

- [ ] **Step 1: Write the failing check.** `GITHUB_REPO_URL= just runner`.
  Expected now: FAIL, "Justfile does not contain recipe `runner`".
- [ ] **Step 2:** write `arc-runner.yaml`: `runnerScaleSetName:
  flox-runners`, `minRunners: 0`, `maxRunners: 2`,
  `githubConfigSecret: github-token`, and `template` with the pod
  metadata annotations and `spec.runtimeClassName` from Global
  Constraints, one container `runner`, image
  `ghcr.io/actions/actions-runner:latest`, command
  `["/home/runner/run.sh"]`, env
  `ACTIONS_RUNNER_REQUIRE_JOB_CONTAINER=false`.
- [ ] **Step 3:** recipe `runner`, in this order: fail unless
  `GITHUB_REPO_URL` is set; fail unless `gh auth token` works; create
  namespaces; apply secret `github-token` from `gh auth token` (dry-run |
  apply, as `up` does for FloxHub); `helm upgrade --install arc` controller
  chart 0.15.1 in `arc-systems` with `--wait`; `helm upgrade --install
  flox-runners` scale set chart 0.15.1 in `arc-runners` with
  `-f arc-runner.yaml --set githubConfigUrl=$GITHUB_REPO_URL`; wait for the
  listener pod in `arc-systems`; print the `runs-on: flox-runners` hint.
- [ ] **Step 4:** recipe `runner-down`: `helm uninstall` both releases with
  `--ignore-not-found`, delete both namespaces with `--ignore-not-found`.
- [ ] **Step 5: Verify.**
  Run: `GITHUB_REPO_URL= just runner`.
  Expected: exit 1, message names `GITHUB_REPO_URL`.
  Run: `helm template x oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set --version 0.15.1 -f arc-runner.yaml --set githubConfigUrl=https://github.com/o/r | grep -E 'runtimeClassName|flox.dev/'`.
  Expected: `runtimeClassName: flox` and both annotations.
- [ ] **Step 6: Commit.**

### Task 3: Example workflow and end-to-end spike

**Files:**
- Create: `examples/flox-runner.yml`

**Interfaces:**
- Consumes: `just runner` from Task 2.

- [ ] **Step 1:** write `examples/flox-runner.yml`: `on: [push,
  workflow_dispatch]`, one job `runs-on: flox-runners`, steps:
  `actions/checkout@v4`; `which hello jq git` and fail unless each path
  starts with `/nix/store`; `hello`; `env | grep -i '^FLOX_ENV'`; fail if
  `FLOX_FLOXHUB_TOKEN` is set.
- [ ] **Step 2:** `colima start` and `just up` (or reuse a running
  cluster), then create a scratch private repo with
  `gh repo create --private`, and run
  `GITHUB_REPO_URL=https://github.com/<owner>/<repo> just runner`.
  Expected: listener pod Running in `arc-systems`.
- [ ] **Step 3:** push the example workflow to the scratch repo's default
  branch; watch with `gh run watch`.
  Expected: job green; log shows `/nix/store/...-hello-*/bin/hello`,
  `Hello, world!`, checkout succeeded (the runner's node works).
  Record the run id and runner pod start time (cold node).
- [ ] **Step 4:** re-run the workflow once.
  Expected: green; record warm start time.
- [ ] **Step 5:** run `just runner` again (idempotence) and
  `just runner-down` twice (second must exit 0).
- [ ] **Step 6:** if steps fail to see the env or checkout fails, stop
  and report: the spec says come back before changing approach.
- [ ] **Step 7: Commit** the example.

### Task 4: README

**Files:**
- Modify: `README.md`

- [ ] **Step 1:** add section "Run a GitHub Actions runner" after the
  agent sandbox section: prerequisites (`gh auth login`, a private repo),
  `GITHUB_REPO_URL=... just runner`, copy `examples/flox-runner.yml`,
  what the run shows, the cold/warm times from Task 3, `just runner-down`.
- [ ] **Step 2:** security note: never point it at a public repo (fork
  PRs run on your machine); the `gh` token reaches every repo your login
  can and stays in the local cluster; only the controller and listener
  read it; no FloxHub token reaches jobs.
- [ ] **Step 3: Verify.** `awk 'length>80' README.md` prints nothing new.
- [ ] **Step 4: Commit.**
