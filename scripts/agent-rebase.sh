#!/usr/bin/env bash
# Rebase a worktree as the triage agent, so rewritten commits keep the agent
# identity and are signed with the agent key (a plain `git rebase` would
# re-commit as the operator, unsigned).
#
#   scripts/agent-rebase.sh -C <repo-or-worktree> [git rebase args...]
#
# Identity and signing key come from config/config.yaml (agent.commit_*).
# Push afterwards with --force-with-lease to our own fork branch only, then
# re-check that auto-merge is still on (GitHub drops it after a force push).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cfg="$root/config/config.yaml"

get() { sed -n "s/^  $1: *\"\{0,1\}\([^\"]*\)\"\{0,1\} *$/\1/p" "$cfg" | head -1; }
name="$(get commit_name)"
email="$(get commit_email)"
signingkey="$(get commit_signingkey)"
[ -n "$name" ] && [ -n "$email" ] && [ -n "$signingkey" ] || {
    echo "agent-rebase: agent.commit_name/commit_email/commit_signingkey missing in $cfg" >&2
    exit 1
}

[ "${1:-}" = "-C" ] && [ -n "${2:-}" ] || { echo "usage: $0 -C <dir> [git rebase args...]" >&2; exit 2; }
dir="$2"; shift 2

exec git -C "$dir" -c user.name="$name" -c user.email="$email" \
    -c user.signingkey="$signingkey" -c commit.gpgsign=true \
    rebase "$@"
