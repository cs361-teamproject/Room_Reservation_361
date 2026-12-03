#!/usr/bin/env bash
# Shortcut for the Locust load test. Opens the web UI at http://localhost:8089
#
#   ./loadtest.sh                 prod, every task
#   ./loadtest.sh list            prod, room list only
#   ./loadtest.sh read            prod, list + detail (no DB writes)
#   ./loadtest.sh list write      prod, several tasks
#   ./loadtest.sh local read      local backend (npm run dev) instead of prod
#   ./loadtest.sh read --step     step load 10 -> 30 -> 50 users, 2 min each, stops by itself
#   ./loadtest.sh read --step=10,30,80   custom steps
#   ./loadtest.sh read --headless -u 20 -r 2 -t 1m    anything else starting with - goes to locust
#
# Tasks: all | read | list | detail | write
set -euo pipefail
cd "$(dirname "$0")"

PROD_URL=https://tx8a057t1i.execute-api.ap-southeast-1.amazonaws.com/dev
PROD_CLIENT_ID=25l008tmddljjbdvf1v45k6gm1  # roomres-loadtest app client (not a secret)
LOCAL_URL=http://localhost:3000
LOCAL_USERS=6709616541,6709000002,lecturer

target=prod
tags=()
extra=()
for arg in "$@"; do
  case "$arg" in
    prod|local) target=$arg ;;
    all) ;;
    read) tags+=(list detail) ;;
    list|detail|write) tags+=("$arg") ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    --step) export LOADTEST_STEPS=10,30,50 ;;
    --step=*) export LOADTEST_STEPS=${arg#--step=} ;;
    -*) extra+=("$arg") ;;
    *)
      # value of a locust flag, e.g. the 20 in "-u 20"
      if [ ${#extra[@]} -gt 0 ]; then extra+=("$arg"); else echo "unknown: $arg (try ./loadtest.sh --help)"; exit 1; fi ;;
  esac
done

if [ ! -x loadtest/.venv/bin/locust ]; then
  echo "Locust not installed. Run: python3 -m venv loadtest/.venv && loadtest/.venv/bin/pip install locust"
  exit 1
fi

if [ "$target" = prod ]; then
  if [ ! -f loadtest/users.prod.txt ]; then
    echo "Missing loadtest/users.prod.txt (username:password per line, ask the team for the password)"
    exit 1
  fi
  export AUTH_MODE=cognito COGNITO_CLIENT_ID=$PROD_CLIENT_ID LOADTEST_USERS_FILE=loadtest/users.prod.txt
  host=$PROD_URL
else
  export AUTH_MODE=dev LOADTEST_USERS=$LOCAL_USERS
  host=$LOCAL_URL
fi

tag_args=()
[ ${#tags[@]} -gt 0 ] && tag_args=(--tags "${tags[@]}")
echo "target=$target  tasks=${tags[*]:-all}${LOADTEST_STEPS:+  steps=$LOADTEST_STEPS users (${LOADTEST_STEP_SECONDS:-120}s each, press START, user fields are ignored)}"
if [ "$target" = prod ] && { [ ${#tags[@]} -eq 0 ] || [[ " ${tags[*]} " == *" write "* ]]; }; then
  echo "note: write is on, [LOADTEST] bookings go into the prod DB (clean up afterwards, see loadtest/README.md)"
fi

exec loadtest/.venv/bin/locust -f loadtest/locustfile.py --host "$host" "${tag_args[@]}" "${extra[@]}"
