#!/usr/bin/env bash
# Uploads the committed site over SFTP. Called by .github/workflows/deploy-ionos.yml.
#
# Files on the server that were never in this repository are left alone. Files
# that were deleted from the repository are deleted from the server too.
set -euo pipefail

for name in SFTP_HOST SFTP_USER LFTP_PASSWORD SFTP_KNOWN_HOSTS REMOTE_DIR; do
  if [ -z "${!name:-}" ]; then
    echo "::error::$name is not set. See the notes at the top of deploy-ionos.yml."
    exit 1
  fi
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '%s\n' "$SFTP_KNOWN_HOSTS" > "$work/known_hosts"

# Repository files that are not part of the website.
not_site=(':!.github' ':!.vscode' ':!.gitignore' ':!README.md' ':!style-guide.md' ':!*.java')

mkdir "$work/site"
git archive HEAD -- . "${not_site[@]}" | tar -x -C "$work/site"
# Fresh timestamps make lftp send every file, so a same-size edit is never missed.
find "$work/site" -type f -exec touch {} +

remote="${REMOTE_DIR%/}"
dry=""
[ "${DRY_RUN:-false}" = "true" ] && dry="--dry-run"

{
  echo "set cmd:fail-exit yes"
  echo "set net:max-retries 3"
  echo "set net:timeout 30"
  echo "set sftp:auto-confirm no"
  echo "set sftp:connect-program \"ssh -a -x -p ${SFTP_PORT:-22} -o UserKnownHostsFile=$work/known_hosts -o StrictHostKeyChecking=yes\""
  echo "open --user \"$SFTP_USER\" --env-password \"sftp://$SFTP_HOST\""
  # Stops the run if the folder does not exist, rather than creating a wrong one.
  echo "cd \"${remote:-/}\""
  echo "mirror --reverse --verbose --no-perms $dry \"$work/site\" ."
} > "$work/commands"

# Paths deleted at some point in history and absent now.
git log --no-renames --diff-filter=D --name-only --format= -z -- . "${not_site[@]}" |
  sort -zu |
  while IFS= read -r -d '' path; do
    [ -n "$path" ] && [ ! -e "$work/site/$path" ] || continue
    case "$path" in *[\"\\]*|*$'\n'*) echo "Skipping unusual name: $path"; continue ;; esac
    if [ -n "$dry" ]; then
      echo "Would delete if present: $path"
    else
      echo "rm -f \"$path\"" >> "$work/commands"
    fi
  done

lftp -f "$work/commands"
[ -n "$dry" ] && echo "Dry run: nothing was changed." || echo "Uploaded to $SFTP_HOST."
