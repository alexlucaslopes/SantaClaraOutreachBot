#!/bin/bash
# Starts the outreach agent in one of two modes.
#   ./run-agent.sh research "find contacts in the IT department"
#   ./run-agent.sh manage   "add the approved contacts"
#
# research: can use the web. Can only write to proposed.csv.
# manage:   no web. Works on copies of the contact files and drafts. This
#           script shows Alex every change to contacts.csv or ruled_out.csv
#           and asks before applying it. Unless the answer is y, the copies
#           are thrown away and the real files never change.
cd "$(dirname "$0")" || exit 1
CLAUDE="${CLAUDE_CODE_EXECPATH:-claude}"
MODE="$1"; REQUEST="$2"
if [ -z "$REQUEST" ]; then echo "Usage: $0 research|manage \"your request\""; exit 1; fi

ask() { local a; printf '%s [y/N] ' "$1"; read -r a; echo; [ "$a" = "y" ]; }

run_agent() {  # $1 = tools, $2 = allowed, $3 = blocked, $4 = prompt
  "$CLAUDE" -p "$4" --tools "$1" --allowedTools "$2" --disallowedTools "$3" \
    --strict-mcp-config < /dev/null
}

# --- Backup before every run ---
BACKUP="backups/$(date +%Y-%m-%d_%H%M%S)_$$"
mkdir -p "$BACKUP" || exit 1
for f in contacts.csv ruled_out.csv; do
  if [ -f "$f" ]; then cp "$f" "$BACKUP/" || exit 1; fi
done

# --- Research mode ---
if [ "$MODE" = "research" ]; then
  run_agent "WebSearch,WebFetch,Read,Edit,Write" \
    "WebSearch,WebFetch,Read(./**),Edit(./proposed.csv)" \
    "Edit(./contacts.csv),Edit(./ruled_out.csv)" \
    "MODE: research. $REQUEST"
  echo; echo "Review proposed.csv, delete any rows you don't want, then run manage."
  exit
fi
if [ "$MODE" != "manage" ]; then echo "Mode must be research or manage."; exit 1; fi

# --- Manage mode ---
# The agent works inside working/, on copies. It can't reach the real files.
WORK="working"
rm -rf "$WORK"; mkdir "$WORK" || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' INT TERM
for f in contacts.csv ruled_out.csv; do
  if [ -f "$BACKUP/$f" ]; then cp "$BACKUP/$f" "$WORK/" || exit 1; fi
done
if [ -d drafts ]; then cp -R drafts "$WORK/" || exit 1; fi

NOTE="There are no approved proposals."; APPROVED=no
if [ -f proposed.csv ]; then
  cp proposed.csv "$BACKUP/" || exit 1
  echo "Proposed changes:"; cat "$BACKUP/proposed.csv"; echo
  if ask "Approve these proposals?"; then
    APPROVED=yes; NOTE="Alex approved every row in proposed.csv."
    cp "$BACKUP/proposed.csv" "$WORK/" || exit 1
  fi
fi

WHERE="Work only on the copies of the contact files and drafts in this folder: $PWD/$WORK. The originals in the folder above are off limits."
( cd "$WORK" && run_agent "Read,Edit,Write" \
  "Read(./**),Edit(./contacts.csv),Edit(./ruled_out.csv),Edit(./drafts/**)" \
  "Edit(./proposed.csv)" "MODE: manage. $NOTE $WHERE $REQUEST" ) || exit 1

# Show every change to either contact file.
NEEDS_OK=no
for f in contacts.csv ruled_out.csv; do
  if ! diff -qN "$BACKUP/$f" "$WORK/$f" >/dev/null; then
    NEEDS_OK=yes; echo; echo "Would change in $f (+ new version, - old version):"
    diff -U0 -N "$BACKUP/$f" "$WORK/$f" | tail -n +3 | grep -v '^@@'
  fi
done
if [ "$NEEDS_OK" = yes ]; then
  echo
  if ! ask "Apply these changes to your real files?"; then
    echo "Nothing was applied. Your real files never changed."; exit 1
  fi
fi

# Stop if the real files were edited by hand while the agent was working.
for f in contacts.csv ruled_out.csv; do
  if ! diff -qN "$BACKUP/$f" "$f" >/dev/null; then
    echo "$f changed while the agent was working, so nothing was applied."; exit 1
  fi
done

# Apply: replace the real files with the approved copies.
for f in contacts.csv ruled_out.csv; do
  if [ -f "$WORK/$f" ]; then mv "$WORK/$f" "$f" || exit 1; fi
done
if [ -d "$WORK/drafts" ]; then mkdir -p drafts && cp -R "$WORK/drafts/." drafts/ || exit 1; fi
if [ "$APPROVED" = yes ]; then rm proposed.csv; fi

# --- Notion copy: only after Alex typed y, and only from the real contacts.csv ---
if [ "$NEEDS_OK" = yes ] && [ -f contacts.csv ]; then
  echo; echo "Updating Notion cards from contacts.csv..."
  "$CLAUDE" -p "MODE: notion. Make the Notion cards match contacts.csv." \
    --tools "Read" --mcp-config notion-mcp.json --strict-mcp-config \
    --allowedTools "Read(./contacts.csv),mcp__notion__notion-search,mcp__notion__notion-fetch,mcp__notion__notion-create-pages,mcp__notion__notion-update-page" \
    < /dev/null || echo "Notion update failed. contacts.csv is still correct."
fi
echo "Done. Backup of the previous files: $BACKUP"
