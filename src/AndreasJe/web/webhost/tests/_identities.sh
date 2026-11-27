# tests/_identities.sh — sourced by the end-to-end suites that write portal requests. Their users (ann, bob,
# root) are not in Authentik: the manager reads their groups from a file instead, and the portal's own sync
# timer, which asks Authentik, waits until the suite is done.
# shellcheck shell=bash
export WEBHOST_TEST_IDENTITIES="${LOGS}/identities.json"
printf '%s\n' '{"ann": ["webhost"], "bob": ["webhost"], "root": ["installer"]}' >"${WEBHOST_TEST_IDENTITIES}"
systemctl --user stop webhost-portal-sync.timer
while systemctl --user is-active -q webhost-portal-sync.service; do sleep 2; done
identities_done() { systemctl --user start webhost-portal-sync.timer; }
trap identities_done EXIT
