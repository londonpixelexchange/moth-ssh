# The public key is supplied on stdin over a dedicated SSH exec channel.
set -eu
umask 077
export LC_ALL=C
IFS= read -r key
case "$HOME" in /*) ;; *) exit 1 ;; esac
cd "$HOME"
[ ! -L .ssh ]
[ -d .ssh ] || mkdir -m 700 .ssh
cd .ssh
mkdir .moth-install.lock
trap 'rmdir .moth-install.lock' EXIT
file=authorized_keys
[ ! -L "$file" ]
if [ -e "$file" ]; then
    [ -f "$file" ] && [ -r "$file" ] || exit 1
    # Match the key itself even when the entry carries restrictions or a comment.
    # Never turn an existing restricted key into an unrestricted one.
    present=$(awk -v key="$key" '
        BEGIN { split(key, k, " ") }
        /^[[:space:]]*#/ { next }
        { for (i=1; i<NF; ++i) if ($i==k[1] && $(i+1)==k[2]) { print "yes"; exit } }
    ' "$file")
    if [ "$present" = yes ]; then
        printf '%s\n' 'MOTH-PRESENT'
        exit 0
    fi
else
    (set -C; : > "$file")
fi
# Preserve all existing bytes, including a final line without a newline.
prefix=
if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then
    prefix='
'
fi
printf '%s%s\n' "$prefix" "$key" >> "$file"
printf '%s\n' 'MOTH-ADDED'
