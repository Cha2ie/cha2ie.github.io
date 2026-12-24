#!/usr/bin/env bash
# Uploads the committed site over FTPS. Called by .github/workflows/deploy-ionos.yml.
#
# Files on the server that were never in this repository are left alone. Files
# that were deleted from the repository are deleted from the server too.
set -euo pipefail

for name in FTPS_HOST FTPS_USER LFTP_PASSWORD REMOTE_DIR; do
  if [ -z "${!name:-}" ]; then
    echo "::error::$name is not set. See the notes at the top of deploy-ionos.yml."
    exit 1
  fi
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Repository files that are not part of the website.
not_site=(':!.github' ':!.vscode' ':!.gitignore' ':!README.md' ':!style-guide.md' ':!*.java')

mkdir "$work/site"
git archive HEAD -- . "${not_site[@]}" | tar -x -C "$work/site"
# Fresh timestamps make lftp send every file, so a same-size edit is never missed.
find "$work/site" -type f -exec touch {} +

remote="${REMOTE_DIR%/}"
dry=""
[ "${DRY_RUN:-false}" = "true" ] && dry="--dry-run"

connect() {
  echo "set cmd:fail-exit yes"
  echo "set net:max-retries 3"
  echo "set net:timeout 30"
  # Never send the password or files unencrypted, or to a server with a bad certificate.
  echo "set ftp:ssl-force yes"
  echo "set ftp:ssl-protect-data yes"
  echo "set ssl:verify-certificate yes"
  echo "open --user \"$FTPS_USER\" --env-password \"ftp://$FTPS_HOST:${FTPS_PORT:-21}\""
  # "cls" fails, and so stops the run, if this is not the folder that holds the site.
  # The folder is relative to where the user starts after login. On IONOS that is
  # not the top of the server, so "cd /" would leave the user's own web space.
  echo "cd \".${remote:+/${remote#/}}\""
  echo "cls -1 index.html"
}

# Succeeds if folder $1 on the server passes command $2.
probe() {
  (remote="$1"; connect | sed '$d'; echo "$2") > "$work/probe"
  lftp -f "$work/probe" > /dev/null 2>&1
}

# Says what this user can see, to find out why the site is not there. The logs
# are public, so other folders on the server are counted and not named.
describe_server() {
  login() { connect | sed '/^cd /,$d'; }
  { login; echo "cd ."; echo "pwd"; } > "$work/probe"
  echo "Start folder: $(lftp -f "$work/probe" 2>&1 | sed 's|^ftp://[^/]*||; s|^$|/|')"
  { login; echo "cls -1 -a"; } > "$work/probe"
  lftp -f "$work/probe" > "$work/listing" 2>&1 || echo "The start folder could not be listed."
  echo "Entries in the start folder: $(grep -vcxE '\.{1,2}/?' "$work/listing" || true)"
  echo "Site files there: $(cd "$work/site" && ls -dp -- * | grep -xFf - "$work/listing" | paste -sd ' ' || true)"
  { login; echo "find -d 4 ."; } > "$work/probe"
  timeout 180 lftp -f "$work/probe" > "$work/listing" 2>/dev/null || echo "The search below is incomplete."
  echo "Folders with an index.html: $(grep -ci '/index\.html$' "$work/listing" || true), of which named after Compitel:"
  grep -i 'compitel.*/index\.html$' "$work/listing" | head -20 || true
}

# An FTPS user sees paths relative to its own start folder, so the full path of
# the site can be wrong for that user. A dry run looks for the site at each
# shorter version of the path and says which value to use. It prints only parts
# of IONOS_REMOTE_DIR, because the logs of a public repository are public.
if [ -n "$dry" ] && ! probe "$remote" "cls -1 index.html"; then
  # Reports a failed login or connection as itself, not as a wrong folder.
  (remote=""; connect | sed '$d') > "$work/probe"
  lftp -f "$work/probe"
  found=""
  tail="$remote"
  while [ -n "$tail" ]; do
    tail="${tail#/}"
    case "$tail" in */*) tail="/${tail#*/}" ;; *) tail="" ;; esac
    if probe "$tail" "cls -1 index.html"; then found="${tail:-/}"; break; fi
    if probe "$tail" "pwd"; then echo "Exists, but has no index.html: ${tail:-/}"; fi
  done
  if [ -z "$found" ]; then
    echo "::error::No index.html in ${remote:-/} or in any shorter version of that path."
    describe_server
    exit 1
  fi
  echo "::warning::The site is not at ${remote:-/} for this user. Set IONOS_REMOTE_DIR to: $found"
  remote="${found%/}"
fi

# Catches an old copy of the site in a folder the domain does not use.
if [ -n "$dry" ] && [ -n "${LIVE_URL:-}" ]; then
  if ! curl -fsS --max-time 30 -o "$work/live" "$LIVE_URL/index.html"; then
    echo "::warning::Could not fetch $LIVE_URL/index.html to compare it with this folder."
  else
    { connect; echo "get index.html -o \"$work/remote_index\""; } > "$work/probe"
    lftp -f "$work/probe" > /dev/null
    if cmp -s "$work/live" "$work/remote_index"; then
      echo "This folder's index.html is identical to $LIVE_URL/index.html."
    else
      echo "::error::This folder's index.html differs from $LIVE_URL/index.html, so it may not be the live site's folder."
      exit 1
    fi
  fi
fi

{
  connect
  echo "mirror --reverse --verbose --overwrite --no-perms $dry \"$work/site\" ."
} > "$work/commands"

# Paths deleted at some point in history and absent now. Windows ignores case in
# file names, so a file that was only renamed from A.png to a.png must stay.
(cd "$work/site" && find . -type f | sed 's|^\./||' | tr '[:upper:]' '[:lower:]') > "$work/current"
git log --no-renames --diff-filter=D --name-only --format= -z -- . "${not_site[@]}" |
  sort -zu |
  while IFS= read -r -d '' path; do
    [ -n "$path" ] && ! printf '%s\n' "$path" | tr '[:upper:]' '[:lower:]' | grep -qxFf - "$work/current" || continue
    case "$path" in *[\"\\]*|*$'\n'*) echo "Skipping unusual name: $path"; continue ;; esac
    if [ -n "$dry" ]; then
      echo "Would delete if present: $path"
    else
      echo "rm -f \"$path\"" >> "$work/commands"
    fi
  done

lftp -f "$work/commands"
if [ -n "$dry" ]; then
  echo "Dry run: nothing was changed."
  exit 0
fi

# An FTPS upload can be cut short without an error, so compare sizes with the
# server and send again whatever does not match.
size_check="mirror --reverse --verbose --overwrite --no-perms --ignore-time"
for attempt in 1 2 3 4 5; do
  { connect; echo "$size_check --dry-run \"$work/site\" ."; } > "$work/check"
  lftp -f "$work/check" | sed '1{/^index\.html$/d}' > "$work/mismatched"
  if [ ! -s "$work/mismatched" ]; then
    echo "Uploaded to IONOS. Every file on the server has the right size."
    exit 0
  fi
  echo "Check $attempt found incomplete files, sending them again:"
  grep '^Transferring' "$work/mismatched" || cat "$work/mismatched"
  { connect; echo "$size_check \"$work/site\" ."; } > "$work/resend"
  lftp -f "$work/resend" > /dev/null
done
echo "::error::Some files are still incomplete on the server after 5 attempts."
exit 1
