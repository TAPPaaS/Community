#!/usr/bin/env bash
# calrs install. The container, its data directory and its user come from calrs.nix,
# so there is nothing of its own to do once: install runs update.
set -euo pipefail

# shellcheck source=/home/tappaas/bin/common-install-routines.sh
. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

. ./update.sh
