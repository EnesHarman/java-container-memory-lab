#!/usr/bin/env bash
# Optional: scenario 5a as a Kubernetes Pod (kind). Shows restarts and "Reason: OOMKilled, Exit Code: 137".
# Set KEEP_CLUSTER=1 to keep the kind cluster afterwards.
source "$(dirname "$0")/lib.sh"
save_output k8s
CLUSTER=oomkill-lab
K="kubectl --context kind-$CLUSTER"

kind get clusters 2>/dev/null | grep -qx $CLUSTER || run kind create cluster --config k8s/kind-config.yaml
# Wait for the node, so the events don't start with a "FailedScheduling: untolerated taint" warning.
run $K wait --for=condition=Ready node --all --timeout=120s
run kind load docker-image $IMAGE:latest --name $CLUSTER
$K delete pod no-leak-80 --ignore-not-found >/dev/null
run $K apply -f k8s/pod-no-leak-80.yaml

echo "waiting for the first restarts..."
for _ in $(seq 1 90); do
  restarts=$($K get pod no-leak-80 -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null)
  [ "${restarts:-0}" -ge 2 ] && break
  sleep 2
done
echo

run $K get pod no-leak-80
echo
echo "\$ $K describe pod no-leak-80   (container section)"
$K describe pod no-leak-80 | sed -n '/^Containers:/,/^Conditions:/p'
echo "--- events ---"
$K describe pod no-leak-80 | sed -n '/^Events:/,$p'
echo

run $K delete pod no-leak-80 --wait=false
[ "${KEEP_CLUSTER:-0}" = 1 ] || run kind delete cluster --name $CLUSTER
