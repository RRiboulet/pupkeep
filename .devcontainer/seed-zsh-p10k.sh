#!/usr/bin/env bash
# Canonical zsh + Powerlevel10k seeding block.
#
# Byte-faithful copy of the block all four consumer repos' postCreate.sh
# scripts carry (identical in pupkeep, analytics-agent, lol-dataset and
# my-agent-setup as of 2026-12-05); hosted here so the copies can converge
# (spec D4). The common-utils feature creates ~/.zshrc before postCreate runs.
#
# Usage: seed-zsh-p10k.sh <repo .devcontainer dir> [home]
#   <repo .devcontainer dir>  provides shell/p10k.zsh and shell/tmux.conf
#   [home]                    target HOME (default: the running $HOME)
set -euo pipefail

DEV="${1:?usage: seed-zsh-p10k.sh <repo .devcontainer dir> [home]}"
HOME_DIR="${2:-$HOME}"

# --- zsh + Powerlevel10k ---
# The common-utils feature creates ~/.zshrc before postCreate runs.
touch "$HOME_DIR/.zshrc"
grep -qxF 'source /home/vscode/.aliases.zsh' "$HOME_DIR/.zshrc" ||
	echo 'source /home/vscode/.aliases.zsh' >>"$HOME_DIR/.zshrc"
grep -qxF 'source /home/vscode/powerlevel10k/powerlevel10k.zsh-theme' "$HOME_DIR/.zshrc" ||
	echo 'source /home/vscode/powerlevel10k/powerlevel10k.zsh-theme' >>"$HOME_DIR/.zshrc"
grep -qxF '[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh' "$HOME_DIR/.zshrc" ||
	echo '[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh' >>"$HOME_DIR/.zshrc"

cp "$DEV/shell/p10k.zsh" "$HOME_DIR/.p10k.zsh"

# tmux config: used by pi's tmux-backed subagents.
cp "$DEV/shell/tmux.conf" "$HOME_DIR/.tmux.conf"
