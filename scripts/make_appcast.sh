#!/bin/zsh
# Signs a DMG and writes the signed update listing that Wally reads. Called by build.sh --dmg.
#   scripts/make_appcast.sh <dmg> <version> <build> <output.xml>
# Uses the "wally" key in the login keychain. For tests: WALLY_KEY_FILE (another key), WALLY_DOWNLOAD (another address).
set -euo pipefail
cd "$(dirname "$0")/.."
DMG="$1" VERSION="$2" BUILD="$3" OUT="$4"
SIGN=(.build/artifacts/sparkle/Sparkle/bin/sign_update --account wally)
[[ -n "${WALLY_KEY_FILE:-}" ]] && SIGN=(.build/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file "$WALLY_KEY_FILE")
URL="${WALLY_DOWNLOAD:-https://github.com/LakshyaSingh/Wally/releases/download/v$VERSION}/$(basename "$DMG")"

# The notes must be about this version: they are shown in the update window.
grep -q "Wally $VERSION\$" RELEASE_NOTES.md || { echo "error: RELEASE_NOTES.md isn't about Wally $VERSION"; exit 1; }
SIGNATURE="$($SIGN "$DMG")"   # sparkle:edSignature="…" length="…"
cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Wally</title>
        <item>
            <title>Wally $VERSION</title>
            <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
            <sparkle:version>$BUILD</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
            <description sparkle:format="markdown"><![CDATA[
$(tail -n +2 RELEASE_NOTES.md)
]]></description>
            <enclosure url="$URL" type="application/octet-stream" $SIGNATURE />
        </item>
    </channel>
</rss>
XML
$SIGN "$OUT" >/dev/null
$SIGN --verify "$OUT" >/dev/null
echo "Made $PWD/$OUT"
