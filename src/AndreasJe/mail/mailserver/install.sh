#!/usr/bin/env bash
# TAPPaaS Module: mailserver — Installation
#
# cluster:vm and templates:nixos have created and built the VM before this runs.
# Everything else is the same as an update, so this sources update.sh.
#
# Usage: ./install.sh <vmname>

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

. "$(dirname "${BASH_SOURCE[0]}")/update.sh" "${1:-mailserver}"

info "${GN}✓${CL} mailserver installation completed"
