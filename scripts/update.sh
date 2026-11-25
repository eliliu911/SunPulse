#!/bin/sh
# In-app update, started by SunPulse (Settings › About or the update banner) as
#   /bin/sh update.sh <app pid> <staged SunPulse.app> <installed SunPulse.app> <agent label> <error file>
# Waits for the app to quit, installs the staged copy next to the old one, swaps them by rename
# (the old one is kept as .old until the new one is in place), re-registers it, stops the old
# sunpulsed job and reopens the app, which registers the agent again for the new build.
# On failure it puts the old version back and leaves
# a message in <error file>, which the app shows on its next launch.
# Only files under the installed app's folder and the staging folder are touched; the database,
# settings, token and password in ~/Library/Application Support/SunPulse are left alone.
set -u
PID="$1"; NEW="$2"; DEST="$3"; LABEL="$4"; ERR="$5"
LOG="$(dirname "$ERR")/update.log"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

log() { echo "$(date '+%Y-%m-%dT%H:%M:%S') $*" >> "$LOG"; }
fail() {
    log "failed: $1"
    printf '%s\n' "$1" > "$ERR"
    if [ ! -d "$DEST" ] && [ -d "$DEST.old" ]; then mv "$DEST.old" "$DEST" && log "rolled back"; fi
    rm -rf "$DEST.new"
    /usr/bin/open "$DEST"
    exit 1
}

case "$DEST" in */SunPulse.app) ;; *) fail "unexpected destination $DEST" ;; esac
case "$NEW" in */SunPulse.app) ;; *) fail "unexpected source $NEW" ;; esac
[ -d "$NEW/Contents" ] || fail "staged copy missing"

log "update from $NEW"
i=0
while kill -0 "$PID" 2>/dev/null; do
    i=$((i + 1)); [ "$i" -gt 300 ] && fail "SunPulse did not quit within 30 s"
    sleep 0.1
done

rm -rf "$DEST.new" "$DEST.old"
/usr/bin/ditto "$NEW" "$DEST.new" || fail "copy to $DEST.new failed"
mv "$DEST" "$DEST.old" || fail "could not move the old version aside"
mv "$DEST.new" "$DEST" || fail "could not put the new version in place"
"$LSREGISTER" -f "$DEST" || log "lsregister failed (ignored)"
# The agent registration still names the old bundle (launchd would answer EX_CONFIG 78), so stop
# the old job here; the reopened app sees the new build number and unregisters / registers the
# agent again (SMAppService can only be driven from the app), which starts the new sunpulsed.
/bin/launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || log "bootout of $LABEL skipped (not loaded)"
# Wait until launchd has really dropped the job, so the reopened app sees "not loaded" and
# registers the new sunpulsed (otherwise it may see the old job shutting down and do nothing).
i=0
while /bin/launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; do
    i=$((i + 1)); [ "$i" -gt 150 ] && { log "$LABEL still listed after 15 s"; break; }
    sleep 0.1
done
rm -rf "$DEST.old" "$(dirname "$NEW")"
rm -f "$ERR"
log "installed"
/usr/bin/open "$DEST"
