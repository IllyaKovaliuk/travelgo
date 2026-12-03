#!/usr/bin/env bash
# App Store readiness scan. Run before EVERY submission: ./scripts/appstore_check.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/NomadTerminal/Sources"
fail=0; warn=0
ok(){ printf "  [PASS] %s\n" "$1"; }
wn(){ printf "  [WARN] %s\n" "$1"; warn=$((warn+1)); }
er(){ printf "  [FAIL] %s\n" "$1"; fail=$((fail+1)); }
has(){ grep -rqiI "$1" "$2" 2>/dev/null; }

PLIST=$(find "$ROOT" -name "Info.plist" -not -path "*/Pods/*" -not -path "*/.build/*" | head -1)
PROJ=$(find "$ROOT" -name "project.yml" -o -name "project.pbxproj" | head -1)
PRIV=$(find "$ROOT" -name "PrivacyInfo.xcprivacy" -not -path "*/Pods/*" | head -1)
ENTS=$(find "$ROOT" -name "*.entitlements")

echo "== Permissions / purpose strings =="
for k in NSLocationWhenInUseUsageDescription NSCameraUsageDescription NSPhotoLibraryUsageDescription; do
  # Only where Info.plist keys actually live — not docs or this script.
  if grep -rqI "$k" "$ROOT" --include="*.plist" --include="project.yml" 2>/dev/null; then
    v=$(grep -rI -A1 "$k" "$ROOT" --include="*.plist" --include="project.yml" | grep -i "string\|: " | head -1)
    echo "$v" | grep -qiE "TODO|TBD|xxx|placeholder|^\s*$" && er "$k present but empty/placeholder" || ok "$k set"
  fi
done
has "NSLocationAlwaysAndWhenInUseUsageDescription" "$ROOT" && wn "ALWAYS/background location declared — biggest 5.1.1 reject magnet. Cut it unless the live-convoy feature ships this build."
( echo "$ENTS"; echo "$PLIST" ) | xargs grep -liI "UIBackgroundModes\|location" 2>/dev/null | grep -q . && wn "Background location mode declared — confirm it is actually needed."

echo "== Export compliance =="
has "ITSAppUsesNonExemptEncryption" "$ROOT" && ok "Encryption flag set" || wn "ITSAppUsesNonExemptEncryption missing — add it to skip the export-compliance prompt."

echo "== Privacy manifest =="
[ -n "$PRIV" ] && ok "PrivacyInfo.xcprivacy present" || er "No PrivacyInfo.xcprivacy — required; declare precise location, user content, identifiers."
# SPM checks packages out under DerivedData, not the repo.
find "$ROOT" "$HOME/Library/Developer/Xcode/DerivedData" -ipath "*mapbox*" -name "PrivacyInfo.xcprivacy" 2>/dev/null | grep -q . && ok "Mapbox privacy manifest found" || wn "Mapbox SDK privacy manifest not found — verify SDK version ships one."

echo "== Account deletion (5.1.1 v) =="
has "delete_my_account\|deleteAccount\|Видалити акаунт\|Delete account" "$SRC" && ok "Account deletion wired in UI/code" || er "No account-deletion entry found."

echo "== UGC (Guideline 1.2) =="
has "report(" "$SRC" && has "block" "$SRC" && ok "Report + Block present" || er "Report and/or Block missing in UGC code."
has "EULA\|Terms of Service\|Умови\|zero.tolerance\|objectionable" "$ROOT" && ok "Terms/EULA reference found" || wn "No EULA/zero-tolerance clause found — 1.2 needs it for UGC."

echo "== Release hygiene =="
code(){ grep -rnI --include="*.swift" -E "$1" "$SRC" | grep -vE '^[^:]+:[0-9]+:\s*//'; }
c=$(code "\bprint\(|NSLog\(" | wc -l | tr -d ' '); [ "$c" -gt 0 ] && wn "$c debug print/NSLog calls in source" || ok "No debug prints"
code "TODO|FIXME|lorem ipsum" | grep -q . && wn "TODO/FIXME/placeholder left in source" || ok "No TODO/placeholder markers"
code "localhost|127\.0\.0\.1|http://|staging|\.dev/" | grep -q . && er "Dev/staging/insecure URL in source — must be prod HTTPS." || ok "No dev/staging URLs"
code "service_role|sk_live|sb_secret_|BEGIN PRIVATE KEY" | grep -q . && er "Possible hardcoded secret/service key in source." || ok "No obvious hardcoded secrets"

echo "== Localization sanity =="
CAT="$ROOT/NomadTerminal/Resources/Localizable.xcstrings"
if [ -f "$CAT" ]; then
  missing=$(python3 -c '
import json,sys
c=json.load(open(sys.argv[1]))["strings"]
langs=["uk","es","de","fr","it","pl"]
import re
words=lambda k: re.search(r"[A-Za-z]{2}", re.sub(r"%(\d\$)?(lld|ld|d|@|f|\.\d+f)", "", k))
bad=[k for k,v in c.items() if words(k) and v.get("extractionState")!="stale" and v.get("shouldTranslate",True) and any(l not in v.get("localizations",{}) for l in langs)]
print(len(bad)); [print("    ",k) for k in bad[:10]]
' "$CAT")
  n=$(echo "$missing" | head -1)
  [ "$n" -gt 0 ] && { wn "$n catalog strings missing a translation (uk/es/de/fr/it/pl):"; echo "$missing" | tail -n +2; } || ok "Every catalog string translated in all 7 languages"
fi
# Made-up content in a shipped build is a 2.3 / 5.2 reject.
code "(= |\? )Route\.mock" | grep -q . && er "Mock routes reachable in the shipped app (Route.mock)." || ok "No mock content in the feed"

echo "== IAP paywall completeness =="
has "restorePurchases\|AppStore.sync\|restore" "$SRC" && ok "Restore purchases present" || wn "No restore-purchases found — required on the paywall."

echo
echo "== RESULT:  $fail FAIL,  $warn WARN =="
[ "$fail" -gt 0 ] && echo "NOT ready: fix all FAIL first." || echo "No hard blockers from the scanner — finish the manual checklist in APP_STORE_READINESS.md."
exit 0
