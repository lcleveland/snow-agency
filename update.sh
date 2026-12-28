#!/usr/bin/env bash
# Usage: ./update.sh <paperclipai version>
# Bumps nix/package.json, regenerates the lock, rehashes the FOD and checks it.
set -euo pipefail
cd "$(dirname "$0")"

ver=${1:?usage: ./update.sh <version>}
case $ver in *beta* | *canary* | *nightly*) echo "refusing pre-release $ver" >&2; exit 1 ;; esac

scratch=$PWD/.scratch/update
rm -rf "$scratch" && mkdir -p "$scratch"
export TMPDIR=$scratch npm_config_cache=$scratch/cache HOME=$scratch

# Until the new hash is written, a failure restores these files so the tree never keeps lib.fakeHash.
mkdir "$scratch/backup" && cp nix/package.json nix/package-lock.json nix/package.nix "$scratch/backup/"
trap 'cp "$scratch"/backup/* nix/ && echo "update failed; restored nix/package.json, package-lock.json, package.nix" >&2' EXIT

# 1. Bump the wrapper package.
jq --arg v "$ver" '.version = $v | .dependencies.paperclipai = $v' nix/package.json > "$scratch/package.json"
mv "$scratch/package.json" nix/package.json

# 2. Regenerate the lock with a real install (not --package-lock-only) using the pinned npm.
node=$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#nodejs_24)/bin/node
npm=$(nix build --no-link --print-out-paths .#paperclip.deps.npm)
mkdir "$scratch/npm" "$scratch/lock"
tar -xzf "$npm" -C "$scratch/npm" --strip-components=1
cp nix/package.json "$scratch/lock/"
(cd "$scratch/lock" && "$node" "$scratch/npm/bin/npm-cli.js" install --ignore-scripts --no-audit --no-fund)
cp "$scratch/lock/package-lock.json" nix/package-lock.json

# 3. Rehash the FOD (prune and shims are inside it, so they are hashed too).
sed -i 's|outputHash = .*;|outputHash = lib.fakeHash;|' nix/package.nix
# The build must fail with a hash mismatch; any other failure is reported with its log.
out=$(nix build --no-link .#paperclip.deps 2>&1) && { echo "FOD build succeeded with lib.fakeHash?" >&2; exit 1; }
hash=$(sed -n 's/^ *got: *//p' <<<"$out")
[ -n "$hash" ] || { printf 'FOD build failed without a hash mismatch:\n%s\n' "$out" >&2; exit 1; }
sed -i "s|outputHash = lib.fakeHash;|outputHash = \"$hash\";|" nix/package.nix
trap - EXIT
echo "FOD hash: $hash"

# 4. Reproducibility.
nix build --no-link .#paperclip.deps --rebuild
nm=$(nix build --no-link --print-out-paths .#paperclip.deps)/node_modules

# 5. No glibc ELF or codex binary may survive the prune.
bad=$(find "$nm" -type f \( -path '*/@anthropic-ai/*' -o -path '*/@openai/*' -o -path '*/@github/*' -o -path '*/opencode-linux-*' \) \
  -exec sh -c 'for f; do
    case ${f##*/} in codex) echo "$f"; continue ;; esac
    [ "$(head -c4 "$f" | od -An -tx1 | tr -d " ")" = 7f454c46 ] && grep -qa /lib64/ld-linux "$f" && echo "$f"
  done; true' sh {} +)
[ -z "$bad" ] || { printf 'unpruned vendored binaries:\n%s\n' "$bad" >&2; exit 1; }

# 6. Bundled vs nixpkgs versions (ACP/CLI skew).
nixver() { nix eval --raw --inputs-from . "nixpkgs#$1.version"; }
find "$nm" -path '*/@anthropic-ai/claude-agent-sdk/package.json' -exec jq -r '"claude-code: bundled \(.claudeCodeVersion) (\(input_filename))"' {} + | sed "s|$nm/||"
echo "claude-code: nixpkgs $(nixver claude-code)"
find "$nm" -path '*/@openai/codex/package.json' -exec jq -r '"codex: bundled \(.version) (\(input_filename))"' {} + | sed "s|$nm/||"
echo "codex: nixpkgs $(nixver codex)"

# 7. The pinned Hermes must support the ephemeral system prompt.
hermes=$(nix flake archive --json | jq -r '.inputs["hermes-agent"].path')
grep -rqF HERMES_EPHEMERAL_SYSTEM_PROMPT "$hermes" ||
  { echo "pinned hermes-agent lacks HERMES_EPHEMERAL_SYSTEM_PROMPT; bump its tag in flake.nix" >&2; exit 1; }
echo "hermes-agent: HERMES_EPHEMERAL_SYSTEM_PROMPT present"
echo "Done. Paperclip bumps usually need a hermes-agent tag bump too."
