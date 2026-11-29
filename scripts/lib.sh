# Shared helpers, sourced by every scenario script.
set -u
cd "$(dirname "$0")/.."
IMAGE=jvm-oomkill-lab
mkdir -p results

# Send everything this script prints to the terminal AND to results/<scenario>.txt
save_output() {
  exec > >(tee "results/$1.txt") 2>&1
}

# Print the exact command (to stderr, so it survives a >/dev/null on the command), then run it.
run() {
  local cmd="\$" arg
  for arg in "$@"; do
    case "$arg" in *" "*) cmd+=" '$arg'" ;; *) cmd+=" $arg" ;; esac
  done
  echo "$cmd" >&2
  "$@"
}

# Wait for a container to exit (unless "nowait"), then show the last log lines, exit code,
# OOMKilled flag and a one-line verdict. Also appends a line to results/summary.txt
# (skipped when NO_SUMMARY=1).
report() {
  local name=$1 lines=${2:-12} mode=${3:-wait}
  [ "$mode" = nowait ] || docker wait "$name" >/dev/null
  echo "--- last $lines log lines ---"
  docker logs --tail "$lines" "$name" 2>&1
  echo "--- result ---"
  echo "\$ docker inspect -f '{{.State.ExitCode}} {{.State.OOMKilled}}' $name"
  local code oom status
  read -r code oom status < <(docker inspect -f '{{.State.ExitCode}} {{.State.OOMKilled}} {{.State.Status}}' "$name")
  echo "$code $oom"
  echo ">>> $(verdict "$code" "$oom" "$status")"
  [ "${NO_SUMMARY:-0}" = 1 ] || printf '%-26s exit=%-4s OOMKilled=%-6s %s\n' "$name" "$code" "$oom" "$status" >> results/summary.txt
  echo
}

verdict() {
  local code=$1 oom=$2 status=$3
  if [ "$status" = running ]; then
    echo "STILL RUNNING: the process fits in its memory limit"
  elif [ "$oom" = true ]; then
    echo "OOMKilled: the kernel sent SIGKILL (137 = 128 + 9). No Java exception, no stack trace."
  elif [ "$code" = 0 ]; then
    echo "exited normally"
  else
    echo "the JVM exited by itself (exit $code): look for an OutOfMemoryError in the logs above"
  fi
}

# Wait until the container either dies or has logged "steady t=<n>s". Returns 1 if it died.
wait_steady() {
  local name=$1 n=${2:-20}
  for _ in $(seq 1 120); do
    [ "$(docker inspect -f '{{.State.Running}}' "$name")" = true ] || return 1
    docker logs "$name" 2>&1 | grep -q "steady t=${n}s" && return 0
    sleep 1
  done
  return 0
}

# Remove containers from a previous or current run (no --rm, so we can inspect them first).
cleanup() {
  docker kill "$@" >/dev/null 2>&1
  docker rm "$@" >/dev/null 2>&1
  true
}
