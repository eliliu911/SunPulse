#!/bin/sh
# In-app update, started by SunPulse (Settings › About or the update banner) as
#   /bin/sh update.sh <app pid> <staged SunPulse.app> <installed SunPulse.app> <agent label> <error file>
# Waits for the app to quit, installs the staged copy next to the old one, swaps them by rename
# (the old one is kept as .old until the new one is in place), re-registers it, stops the old
# sunpulsed job and reopens the app, which registers the agent again for the new build.
# The old version stays as .old until the new app reports healthy (it writes update-ok once its own
# sunpulsed answers with the new version); without that within 3 minutes the new version is
# stopped and the old one put back, and the failed build is remembered so it is not auto-installed
# again. On any failure it puts the old version back and leaves a message in <error file>, which
# the app shows on its next launch.
# Only files under the installed app's folder and the staging folder are touched; the database,
# settings, token and password in ~/Library/Application Support/SunPulse are left alone.
set -u
PID="$1"; NEW="$2"; DEST="$3"; LABEL="$4"; ERR="$5"
DIR="$(dirname "$ERR")"
LOG="$DIR/update.log"
PENDING="$DIR/update-pending"; OK="$DIR/update-ok"; FAILED_BUILD="$DIR/update-failed-build"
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
stop_agent() {
    /bin/launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
    i=0
    while /bin/launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; do
        i=$((i + 1)); [ "$i" -gt 150 ] && break
        sleep 0.1
    done
}
NEW_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DEST/Contents/Info.plist" 2>/dev/null || echo unknown)"
rm -f "$OK" "$ERR"
printf '%s\n' "$NEW_BUILD" > "$PENDING"
log "installed build $NEW_BUILD; waiting for its health check (old version kept as .old)"
/usr/bin/open "$DEST"
i=0
while [ ! -f "$OK" ]; do
    i=$((i + 1)); [ "$i" -gt 1800 ] && break # 3 minutes of waking time
    sleep 0.1
done
if [ -f "$OK" ]; then
    rm -f "$OK" "$PENDING" "$FAILED_BUILD"
    rm -rf "$DEST.old" "$(dirname "$NEW")"
    log "healthy; old version removed"
    exit 0
fi

# Rollback: stop the new app and its sunpulsed, put the old version back, reopen it.
rm -f "$PENDING"
log "build $NEW_BUILD did not report healthy within 3 minutes; rolling back"
EXE="$DEST/Contents/MacOS/SunPulse"
/usr/bin/pkill -f "^$EXE( |\$)" 2>/dev/null
i=0
while /usr/bin/pgrep -f "^$EXE( |\$)" >/dev/null 2>&1; do
    i=$((i + 1)); [ "$i" -gt 100 ] && { /usr/bin/pkill -9 -f "^$EXE( |\$)"; break; }
    sleep 0.1
done
stop_agent
if [ -d "$DEST.old" ]; then
    rm -rf "$DEST.failed"
    mv "$DEST" "$DEST.failed" && mv "$DEST.old" "$DEST" && rm -rf "$DEST.failed" && log "rolled back"
    "$LSREGISTER" -f "$DEST" || log "lsregister failed (ignored)"
fi
rm -rf "$(dirname "$NEW")"
printf '%s\n' "$NEW_BUILD" > "$FAILED_BUILD"
printf '%s\n' "新版本（$NEW_BUILD）3 分钟内后台服务没有正常运行，之后不会再自动安装这个版本 / build $NEW_BUILD did not get its background service running within 3 minutes and will not be installed automatically again" > "$ERR"
/usr/bin/open "$DEST"
exit 1
