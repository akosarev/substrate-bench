#!/bin/bash
# Actor entrypoint: serve the task inbox on port 8700.
# The image holds no credential. Every auth value below is a placeholder that the egress
# gateway replaces on the way out (see egress-policy.yaml).
set -uo pipefail
CA=/run/ate/egress-trust-bundle/trust-bundle.pem
export NODE_EXTRA_CA_CERTS=$CA GIT_SSL_CAINFO=$CA SSL_CERT_FILE=$CA CURL_CA_BUNDLE=$CA REQUESTS_CA_BUNDLE=$CA
export CLAUDE_CODE_OAUTH_TOKEN=placeholder GH_TOKEN=placeholder
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1
# A question can stay open for hours or days. Let one Bash tool call (the `ask` helper) wait that
# long: 7 days in milliseconds.
export BASH_DEFAULT_TIMEOUT_MS=604800000 BASH_MAX_TIMEOUT_MS=604800000
export npm_config_cache=/work/.cache/npm
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin CLAUDE_BIN=/usr/local/bin/claude
export WORK=/work
echo "[agent] uid=$(id -u)"
echo "[agent] inbox on :8700"
# tini is PID 1: it reaps orphaned processes, and -g forwards signals to the whole group.
exec /usr/bin/tini -s -g -- python3 /usr/local/bin/inbox.py
