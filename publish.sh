#!/bin/sh
# Builds a new channel list release from channellist/ into dist/.
# Usage: ./publish.sh [complete.tar] [--push]
#   complete.tar  import this bouquet editor export into channellist/ first
#   --push        also commit and push to GitHub
set -eu
cd "$(dirname "$0")"

die() { echo "ERROR: $*" >&2; exit 1; }

push=0 import=
for a in "$@"; do
    case $a in
        --push) push=1 ;;
        -*) die "unknown option $a" ;;
        *) import=$a ;;
    esac
done

if [ -n "$import" ]; then
    [ -f "$import" ] || die "$import not found"
    rm -rf .import && mkdir .import
    trap 'rm -rf .import' EXIT
    tar -xf "$import" -C .import
    [ -s .import/etc/enigma2/lamedb ] || die "no lamedb in $import"
    mkdir -p channellist
    # Replace the old list so that deleted bouquets disappear too
    rm -f channellist/lamedb channellist/lamedb5 channellist/*bouquet*.tv channellist/*bouquet*.radio
    rm -rf channellist/tuxbox
    for f in .import/etc/enigma2/*; do [ ! -f "$f" ] || cp "$f" channellist/; done
    if [ -d .import/etc/tuxbox ]; then
        mkdir channellist/tuxbox
        cp .import/etc/tuxbox/*.xml channellist/tuxbox/
    fi
fi

[ -s channellist/lamedb ] || die "channellist/lamedb is missing"
[ -s channellist/bouquets.tv ] || die "channellist/bouquets.tv is missing"

# Satellite, cable and terrestrial transponder lists
if [ -f channellist/tuxbox/satellites.xml ]; then
    grep -q '</satellites>' channellist/tuxbox/satellites.xml || die "satellites.xml is damaged"
else
    echo "WARNING: no tuxbox/satellites.xml, the boxes keep their own" >&2
fi

# IPTV bouquets often contain a username/password in the stream URL.
# Links to the box itself (127.0.0.1) are fine.
if grep -oiE 'https?(%3a|:)//[^/]*' channellist/*bouquet* /dev/null 2>/dev/null |
    grep -viE '//127\.0\.0\.1((%3a|:)[0-9]+)?$' | cut -d: -f1 | sort -u | grep .; then
    [ "${ALLOW_URLS:-0}" = 1 ] || die "the files above contain stream URLs, which may hold credentials. Check them, then run with ALLOW_URLS=1"
fi

# Version = YYYYMMDDNN, always higher than the previous one
old=0
[ ! -f dist/latest.txt ] || read -r old _ < dist/latest.txt
version="$(date +%Y%m%d)01"
[ "$version" -gt "$old" ] || version=$((old + 1))

file="channellist-$version.tar.gz"
mkdir -p dist
cd channellist
set --
for f in lamedb lamedb5 bouquets.tv bouquets.radio userbouquet.*.tv userbouquet.*.radio \
         subbouquet.*.tv subbouquet.*.radio blacklist whitelist encoding.conf tuxbox/*.xml; do
    [ ! -f "$f" ] || set -- "$@" "$f"
done
tar -czf "../dist/$file" "$@"
cd ../dist
sum=$(sha256sum < "$file" | cut -d' ' -f1)
echo "$version $file $sum" > latest.txt

# Keep the three newest archives (older ones stay in the git history)
ls channellist-*.tar.gz | sort -r | tail -n +4 | while read -r f; do rm -f "$f"; done
cd ..
echo "Built version $version"

if [ "$push" = 1 ]; then
    git add -A channellist dist
    git commit -m "Channel list $version"
    git push
fi
