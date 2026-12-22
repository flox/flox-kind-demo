# Flox containerd Shim Demo Environment w/ Kind

This repository contains the configuration files needed to create a [Kind](https://kind.sigs.k8s.io/) (Kubernetes in Docker) cluster with Flox runtime support. This cluster can be used to quickly try out the Flox shim locally.

## Prerequisites

Before starting the demo you need:

- [Flox installed](https://flox.dev/docs/install-flox/) on your machine.
- A FloxHub login: `flox auth login`.

The workloads run from Flox environments (`flox/redis`,
`flox/quotes-app`) that the shim pulls from FloxHub at container start.
`just up` copies your host FloxHub token into a Kubernetes secret
(`floxhub-token`) that each pod mounts at `/var/run/secrets/flox.dev`, so
the in-cluster shim can authenticate the pull. If you are not logged in,
`just up` stops with an error.

> **Security note:** `flox auth token` prints your personal FloxHub
> session token, which carries your full FloxHub access. `just up` stores
> it in a secret inside the local Kind cluster. The shim mounts that
> secret into each pod and injects it as `FLOX_FLOXHUB_TOKEN` in the app
> process, so anything running in the `redis`/`quotes` containers — or
> anyone who can `kubectl exec` into them — can read it. `just down`
> deletes the cluster and the secret with it. Do not run this demo
> against a shared or remote cluster, and do not paste the token anywhere
> persistent.

## Setup Instructions

### Start the Demo Environment

The provided Flox environment provides all the tools needed for the demo
(colima, kind, just, k9s, kubectl, helm).
To start the demo environment, run:

```bash
flox activate
just up
```

This will:
- Start a Colima VM
- Create a Kind cluster named `flox-shim` with the provided configuration
- Apply the Flox RuntimeClass configuration
- Create the `floxhub-token` secret from your FloxHub login
- Deploy the sample application
- Forward port 3000 to the deployed application
- Display helpful next steps

The cluster will have:
- 1 control-plane node using `ghcr.io/flox/flox-kind:latest`
- 1 worker node using `ghcr.io/flox/flox-kind:latest`

The deployment creates:
- A `redis` pod running from `flox/redis` with a corresponding `Service`
- A pod running `quotes-app` that writes some initial quotes to the `redis` at startup, then uses it to serve quotes

Once `just up` completes, fetch something from the running application by
running:
```bash
curl localhost:3000/quotes/0
```

## Cluster Management

### Using k9s (Recommended)

Launch k9s for an interactive cluster dashboard:

```bash
k9s
```

With k9s you can:
- Navigate pods, deployments, and services with arrow keys
- View logs by pressing `l` on a selected pod
- Describe resources by pressing `d`
- Delete resources by pressing `ctrl+d`

### Using kubectl

Check that your deployment is running:

```bash
kubectl get pods
kubectl logs deployment/quotes
```

## Launch Claude in an agent sandbox

`just up` also installs [agent-sandbox](https://agent-sandbox.sigs.k8s.io/)
v1.0.8 and creates the `agent-sandbox` namespace. With the
`agent-sandbox-k8s` package, `flox-agent` runs Claude in a fresh
`Sandbox` there: a pod on the `flox` runtime class, running as uid 1000,
with the public FloxHub environment `garbas/claude-sandbox`
(`envs/claude-sandbox`) as everything inside it.

Non-root pods need containerd-shim-flox 1.2.0 or later, which the node
image `ghcr.io/flox/flox-kind:latest` ships.

Install `agent-sandbox-k8s` from the catalog:

```bash
flox install agent-stacks/agent-sandbox-k8s
```

To forward your Claude login, set `CLAUDE_CODE_OAUTH_TOKEN` (make one with
`claude setup-token`) or `ANTHROPIC_API_KEY`. Then, from a project folder:

```bash
flox-agent launch --sandbox k8s --sandbox-options \
  '{"environment": "garbas/claude-sandbox", "forwardLogin": true,
    "copyWorkspaceBack": true}' claude
```

The project folder (without `.git`) is copied into the pod, Claude runs
there with your terminal attached, and when it exits `/workspace` is
copied back over the folder and the sandbox is deleted. The copy back
replaces the folder's contents: files Claude deleted are deleted, and
edits you made locally during the session are lost. If the copy back
fails, the folder is left as it was (or the copy is saved and its path
printed) and the sandbox is kept, with the commands to recover it.

The `ttl` (4h by default) ends a session still in use too; set a longer
one for long sessions.

| Option | Default | Does |
| ------ | ------- | ---- |
| `environment` | launch env | FloxHub env, `owner/name[:generation]` |
| `context` | current | kube context |
| `namespace` | `agent-sandbox` | namespace |
| `copyWorkspace` | `true` | copy the project into `/workspace` |
| `copyWorkspaceBack` | `false` | copy `/workspace` back at exit |
| `forwardLogin` | `false` | pass the Claude login into the pod |
| `forwardFloxhubToken` | `false` | pass your `flox auth token` |
| `ttl` | `4h` | when the cluster deletes a left-behind sandbox |

Without `environment`, the environment you launch from is used, pinned to
its current generation; it must be pushed to FloxHub with no local
changes. A private environment needs `forwardFloxhubToken`, and the
token is then readable by the agent: the shim gives it to every process
in the pod.

Sandboxes left behind, say after closing the laptop, are deleted at their
`ttl`. To see or delete them now:

```bash
kubectl -n agent-sandbox get sandbox -l app.kubernetes.io/managed-by=agent-sandbox-k8s
kubectl -n agent-sandbox delete sandbox -l app.kubernetes.io/managed-by=agent-sandbox-k8s
```

To change the sandbox environment, edit `envs/claude-sandbox` and run
`just push-sandbox-env`.

## Run a GitHub Actions runner

`just runner` adds a GitHub Actions runner to the cluster with
[ARC](https://github.com/actions/actions-runner-controller) (Actions
Runner Controller). The runner pod runs on the `flox` runtime class with
the public environment `garbas/gha-runner` (`envs/gha-runner`: `hello`,
`jq`, `git`). The shim starts the runner inside `flox activate`, so every
step of a job has those tools on `PATH` without a custom image or an
install step.

You need:

- A private GitHub repo of your own. Never use a public one: see the
  security note below.
- A GitHub login: `gh auth login`.
- The cluster from `just up`.

Register a runner scale set on your repo:

```bash
GITHUB_REPO_URL=https://github.com/<owner>/<repo> just runner
```

This installs the ARC controller (namespace `arc-systems`) and a runner
scale set named `flox-runners` (namespace `arc-runners`), with no runners
until a job asks for one and at most two. Then copy
`examples/flox-runner.yml` into your repo as
`.github/workflows/flox-runner.yml` and push. The job runs on
`runs-on: flox-runners` and checks that `hello`, `jq` and `git` come from
the Flox environment, that `actions/checkout` works, and that no FloxHub
token reaches the job.

Timings on a laptop (Apple silicon, colima):

| Run | Push to green | Shim pull and activate | Job |
| --- | ------------- | ---------------------- | --- |
| Cold node | about 1m40s | about 35s | 8s |
| Warm node | 28s | about 6s | 7s |

Most of the cold time is pulling the stock runner image
(`ghcr.io/actions/actions-runner`, 380 MB). The tools come from Flox;
the runner itself still comes from that image.

Remove the runner and ARC:

```bash
just runner-down
```

ARC's custom resource definitions stay in the cluster; `just down`
removes everything.

> **Security note:** `just runner` refuses a repo that is not private. A
> self-hosted runner on a public repo would run pull requests from forks
> on your machine. ARC registers runners with your `gh auth token`, which
> reaches every repo your GitHub login can. `just runner` stores it in
> the `github-token` secret inside the local Kind cluster; only the ARC
> controller and listener read it, and runner pods get a one-time
> registration instead. The runner pod does not mount the FloxHub token,
> because the shim would hand it to every process, job steps included.
> `just runner-down` and `just down` delete the secret.

## Cleanup

To remove the Kind cluster:

```bash
just down
```
