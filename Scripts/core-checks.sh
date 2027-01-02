#!/bin/zsh
# Checks the core logic (Scripts/CoreChecks.swift) on the Mac, without a simulator. Used by hand and by GitHub Actions.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
xcrun swiftc -parse-as-library Jelly/Core/{Models,JellyfinClient,PlaybackSupport,ServerDiscovery,IMDbRatings,NetworkProbe,Diagnostics,IntroDetector,Seerr,SeerrAdmin,Servarr,JellyfinAdmin,RemoteSubtitles,Access,Downloads,KidsPIN,SecureStore,EpisodeWatcher,Artwork,ServerMerge,RemoteTimeline,SyncDocument,SyncCenter,HiddenTitles,TrackRules,Replay,SubtitleLane,PreparedEpisode,OfflineViewings,Extras,Bookmark,PlaybackSpeed}.swift \
  Jelly/Shared/LibraryFilters.swift Scripts/CoreChecks.swift -o "$OUT/core-checks"
"$OUT/core-checks"
echo "Kernprüfungen bestanden."
