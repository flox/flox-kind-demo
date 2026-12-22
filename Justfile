# Flox Kind Demo Justfile

# Show available recipes
__default:
    @just --list

# Stand up the complete demo environment
up:
    # Fail fast before standing anything up: the shim needs a FloxHub token
    # (see below) and a logged-out user should not get a half-built cluster.
    @flox auth token > /dev/null 2>&1 || (echo "ERROR: Not authenticated to FloxHub. Run 'flox auth login' first." && exit 1)
    # colima's default 2 GiB VM runs out of memory with two kind nodes and
    # an agent sandbox; the OOM killer takes the VM's sshd, and with it the
    # Docker socket the host reaches the VM through.
    colima start --cpu 4 --memory 8
    docker pull ghcr.io/flox/flox-kind:latest
    kind create cluster --config=Cluster.yaml --name flox-shim
    kubectl apply -f RuntimeClass.yaml
    # Pods cannot reach Docker's DNS through the kind node (it answers the
    # node, not pod traffic), so names outside the cluster, such as
    # api.anthropic.com for the agent sandboxes, would not resolve.
    # CoreDNS asks public resolvers instead.
    kubectl -n kube-system get configmap coredns -o yaml | sed 's|forward \. /etc/resolv.conf|forward . 1.1.1.1 8.8.8.8|' | kubectl apply -f -
    kubectl -n kube-system rollout restart deployment/coredns
    kubectl -n kube-system rollout status deployment/coredns --timeout=2m
    # Copy the host login into a secret that the pods mount at
    # /var/run/secrets/flox.dev so the shim can pull the environments.
    flox auth token | kubectl create secret generic floxhub-token --from-file=floxhub-token=/dev/stdin --dry-run=client -o yaml | kubectl apply -f -
    # agent-sandbox, and the namespace agent-sandbox-k8s launches agents in.
    kubectl apply -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v1.0.8/sandbox.yaml
    kubectl -n agent-sandbox-system rollout status deployment/agent-sandbox-controller --timeout=5m
    kubectl create namespace agent-sandbox --dry-run=client -o yaml | kubectl apply -f -
    @echo "Waiting for the deployments to be ready. This could take a while..."
    # redis first: quotes exits when it cannot reach redis, and the shim
    # takes a while to start redis's environment on a fresh node. Started
    # together, quotes restarts until then, rollout status can return in
    # between, and the port-forward below dies with the pod it points at.
    kubectl apply -f redis.yaml
    kubectl rollout status deployment/redis --timeout=8m
    kubectl apply -f quotes.yaml
    kubectl rollout status deployment/quotes --timeout=8m
    flox services start
    @echo ""
    @echo "Demo environment is ready!"
    @echo "Try: kubectl get pods"
    @echo "Or:  k9s"
    @echo "Or: curl localhost:3000/quotes/0"

# Push the environment the agent sandboxes run (garbas/claude-sandbox)
push-sandbox-env:
    flox push -d envs/claude-sandbox --owner garbas

# Push the environment the GitHub Actions runner pods run (garbas/gha-runner)
push-runner-env:
    flox push -d envs/gha-runner --owner garbas

# Shut down and clean up everything
down:
    -flox services stop
    kind delete cluster --name flox-shim
    colima stop

arc_version := "0.15.1"
arc_charts := "oci://ghcr.io/actions/actions-runner-controller-charts"

# Install ARC and the `flox-runners` scale set for GITHUB_REPO_URL
runner:
    # Stop before touching the cluster when the repo or the GitHub login
    # is missing.
    @test -n "${GITHUB_REPO_URL:-}" || (echo "ERROR: Set GITHUB_REPO_URL to your private repo, e.g. https://github.com/<owner>/<repo>." && exit 1)
    @gh auth token > /dev/null 2>&1 || (echo "ERROR: Not logged in to GitHub. Run 'gh auth login' first." && exit 1)
    # Act only on the demo's kind cluster: these namespace names are ARC's
    # defaults, and a real cluster may already use them.
    @test "$(kubectl config current-context 2>/dev/null)" = kind-flox-shim || { echo "ERROR: kubectl context is not kind-flox-shim. Run 'just up' first, or 'kubectl config use-context kind-flox-shim'."; exit 1; }
    # A runner on a public repo would run fork pull requests on this
    # machine, next to the FloxHub token in the cluster.
    # REST, not GraphQL: gh's GraphQL calls hit a secondary rate limit
    # more often.
    @private=$(gh api --method GET "repos/${GITHUB_REPO_URL#https://github.com/}" --jq .private) || { echo "ERROR: Could not look up $GITHUB_REPO_URL with your gh login."; exit 1; }; test "$private" = true || (echo "ERROR: $GITHUB_REPO_URL is not a private repo. Refusing to register a runner on it." && exit 1)
    kubectl create namespace arc-systems --dry-run=client -o yaml | kubectl apply -f -
    kubectl create namespace arc-runners --dry-run=client -o yaml | kubectl apply -f -
    # ARC registers runners with your gh login. Only the controller and
    # the listener read this secret; runner pods get a one-time
    # registration instead. tr strips the newline gh prints: it would
    # end up in the HTTP Authorization header and break it.
    gh auth token | tr -d "\n" | kubectl -n arc-runners create secret generic github-token --from-file=github_token=/dev/stdin --dry-run=client -o yaml | kubectl apply -f -
    helm upgrade --install arc {{arc_charts}}/gha-runner-scale-set-controller --version {{arc_version}} --namespace arc-systems --wait
    helm upgrade --install flox-runners {{arc_charts}}/gha-runner-scale-set --version {{arc_version}} --namespace arc-runners -f arc-runner.yaml --set githubConfigUrl="$GITHUB_REPO_URL" --wait
    # The controller starts the listener after the scale set registers.
    @for i in $(seq 60); do kubectl -n arc-systems get pods -l app.kubernetes.io/component=runner-scale-set-listener -o name | grep -q . && break; sleep 3; done
    kubectl -n arc-systems wait --for=condition=Ready pod -l app.kubernetes.io/component=runner-scale-set-listener --timeout=3m
    @echo ""
    @echo "Runner scale set ready. In $GITHUB_REPO_URL use:"
    @echo "  runs-on: flox-runners"
    @echo "Example workflow: examples/flox-runner.yml"

# Remove the scale set and ARC
runner-down:
    # Act only on the demo's kind cluster: these namespace names are ARC's
    # defaults, and a real cluster may already use them.
    @test "$(kubectl config current-context 2>/dev/null)" = kind-flox-shim || { echo "ERROR: kubectl context is not kind-flox-shim. Run 'just up' first, or 'kubectl config use-context kind-flox-shim'."; exit 1; }
    -helm uninstall flox-runners --namespace arc-runners --wait --ignore-not-found
    -helm uninstall arc --namespace arc-systems --wait --ignore-not-found
    kubectl delete namespace arc-runners arc-systems --ignore-not-found
