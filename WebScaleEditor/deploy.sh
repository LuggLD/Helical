#!/usr/bin/env bash
# Upload the Web Scale Editor to a server over SSH (rsync).
#
# Usage: WebScaleEditor/deploy.sh [--save] [<hostname> <remote-path>]
#   e.g. WebScaleEditor/deploy.sh example.com /var/www/html/scale-editor
#
# Server, path and username can be saved in deploy.conf next to this script
# (git-ignored; see deploy.conf.example), so a plain `deploy.sh` is enough:
#   host=example.com
#   path=/var/www/html/scale-editor
#   user=jan
# Arguments on the command line override the file. --save writes host, path
# and the username you entered to it, once the upload has succeeded.
#
# Deploys the files as committed at HEAD (not uncommitted edits), so what
# goes up always matches a known commit.
#
# Credentials: the script asks for the username itself, offering the saved
# one as the default (press Enter to accept it). The password is never read
# by this script: ssh prompts for it directly on the terminal, so it isn't
# stored in a variable, written to disk (deploy.conf included), shown in the
# process list or recorded in shell history.

set -euo pipefail

# Files the page needs at runtime (see index.html).
FILES=(index.html app.js core.js style.css)

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CONFIG="$SCRIPT_DIR/deploy.conf"

usage() {
  echo "Usage: $0 [--save] [<hostname> <remote-path>]" >&2
  echo "  With no hostname/path, they are read from $CONFIG." >&2
  exit 2
}

SAVE=0
args=()
for a in "$@"; do
  case $a in
    --save) SAVE=1 ;;
    -h|--help) usage ;;
    -*) echo "Unknown option: $a" >&2; usage ;;
    *) args+=("$a") ;;
  esac
done

HOST=""
REMOTE_PATH=""
SAVED_USER=""

# Read the config as plain key=value lines (never executed as shell code).
if [[ -f $CONFIG ]]; then
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
    key=${line%%=*}; val=${line#*=}
    key=${key//[[:space:]]/}
    val=${val#"${val%%[![:space:]]*}"}; val=${val%"${val##*[![:space:]]}"}
    case $key in
      host) HOST=$val ;;
      path) REMOTE_PATH=$val ;;
      user) SAVED_USER=$val ;;
      *) echo "Warning: ignoring unknown key '$key' in $CONFIG" >&2 ;;
    esac
  done < "$CONFIG"
fi

case ${#args[@]} in
  0) ;;
  2) HOST=${args[0]}; REMOTE_PATH=${args[1]} ;;
  *) usage ;;
esac

if [[ -z $HOST || -z $REMOTE_PATH ]]; then
  echo "Error: no hostname/path given and none saved in $CONFIG." >&2
  usage
fi

if [[ ! $HOST =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]]; then
  echo "Error: give a bare hostname such as example.com (no user@ or :path)." >&2
  exit 2
fi
# Restricted to plain path characters so it is safe on the remote shell
# command line without quoting (rsync versions differ in how they pass it).
if [[ ! $REMOTE_PATH =~ ^~?[A-Za-z0-9._/-]+$ || $REMOTE_PATH == -* ]]; then
  echo "Error: remote path may contain only letters, digits, . _ - / (optionally starting with ~)." >&2
  exit 2
fi

if [[ ! -t 0 ]]; then
  echo "Error: this script prompts for credentials, so run it from an interactive terminal." >&2
  exit 1
fi

REPO_ROOT=$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)
SUBDIR=$(git -C "$SCRIPT_DIR" rev-parse --show-prefix)   # e.g. "WebScaleEditor/"
COMMIT=$(git -C "$REPO_ROOT" rev-parse --short HEAD)
BRANCH=$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD)

# Warn about edits that will NOT be deployed.
paths=()
for f in "${FILES[@]}"; do paths+=("$SUBDIR$f"); done
if ! git -C "$REPO_ROOT" diff --quiet HEAD -- "${paths[@]}"; then
  echo "Warning: uncommitted changes in these files will not be uploaded:" >&2
  git -C "$REPO_ROOT" diff --stat HEAD -- "${paths[@]}" >&2
fi

# Export the committed files into a private temp dir.
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
git -C "$REPO_ROOT" archive --format=tar HEAD -- "${paths[@]}" \
  | tar -x -C "$STAGE" --strip-components="$(tr -cd / <<<"$SUBDIR" | wc -c | tr -d ' ')"

echo "Deploying Web Scale Editor @ $COMMIT ($BRANCH)"
echo "  to $HOST:$REMOTE_PATH"
echo "  files: ${FILES[*]}"
echo

if [[ -n $SAVED_USER ]]; then
  read -r -p "Username for $HOST [$SAVED_USER]: " SSH_USER
  SSH_USER=${SSH_USER:-$SAVED_USER}
else
  read -r -p "Username for $HOST: " SSH_USER
fi
if [[ -z $SSH_USER || $SSH_USER == -* || $SSH_USER == *[[:space:]@:]* ]]; then
  echo "Error: invalid username '$SSH_USER'." >&2
  exit 1
fi

# The remote directory is created if missing, in the same SSH connection
# as the transfer, so the password is asked only once.

# Force password / keyboard-interactive auth so ssh prompts for the password
# instead of silently using a key or agent.
SSH_CMD="ssh -o PubkeyAuthentication=no -o PreferredAuthentications=keyboard-interactive,password"

rsync -rtvz \
  -e "$SSH_CMD" \
  --rsync-path="mkdir -p $REMOTE_PATH && rsync" \
  "$STAGE"/ "$SSH_USER@$HOST:$REMOTE_PATH/"

echo
echo "Done: $COMMIT deployed to $HOST:$REMOTE_PATH"

# Saved only after a successful upload, so deploy.conf holds settings that work.
if [[ $SAVE -eq 1 ]]; then
  ( umask 077
    printf '# Web Scale Editor deploy target (written by deploy.sh --save)\nhost=%s\npath=%s\nuser=%s\n' \
      "$HOST" "$REMOTE_PATH" "$SSH_USER" > "$CONFIG" )
  echo "Saved host, path and username to $CONFIG"
fi
