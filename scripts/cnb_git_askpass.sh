#!/usr/bin/env bash
set -euo pipefail

case ${1:-} in
    Username*)
        printf '%s\n' "${CNB_TOKEN_USER_NAME:?CNB_TOKEN_USER_NAME is required}"
        ;;
    Password*)
        printf '%s\n' "${CNB_TOKEN:?CNB_TOKEN is required}"
        ;;
    *)
        printf 'error: unsupported Git credential prompt: %s\n' "${1:-<empty>}" >&2
        exit 1
        ;;
esac
