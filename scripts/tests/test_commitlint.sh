#!/bin/sh
# Validate positive and negative commit message controls against the installed rules.
set -eu
cd "$(git rev-parse --show-toplevel)"
valid() {
  printf '%s\n' "$1" | node_modules/.bin/commitlint
}
invalid() {
  if printf '%s\n' "$1" | node_modules/.bin/commitlint >/dev/null 2>&1; then
    printf 'Unexpectedly accepted: %s\n' "$1" >&2; exit 1
  fi
}
valid 'fix(core): 修复二维鞍点判定'
valid 'feat(lab): PDF 输出校验'
invalid 'fix(core): fix saddle'
invalid 'fix(core): 修复错误。'
invalid 'fix(core): 修复错误;'
invalid 'fix(core): 一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十一'
invalid '修复错误'
printf 'Commitlint: all 7 controls behaved as expected\n'
# Long automated dependency subjects never pass the normal team configuration.
long='chore(deps): 更新 bump @commitlint/config-conventional from 21.2.4 to 21.2.5 in the node-compatible group'
invalid "$long"
printf '%s\n' "$long" | node_modules/.bin/commitlint --config commitlint.dependabot.config.mjs
if printf '%s\n' 'chore(deps): bump dependency without Chinese' | node_modules/.bin/commitlint --config commitlint.dependabot.config.mjs >/dev/null 2>&1; then
  echo 'Bot config accepted an English-only subject' >&2; exit 1
fi
