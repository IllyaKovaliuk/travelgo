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
  if has "$k" "$ROOT"; then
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
find "$ROOT" -path "*Mapbox*" -name "PrivacyInfo.xcprivacy" | grep -q . && ok "Mapbox privacy manifest found" || wn "Mapbox SDK privacy manifest not found — verify SDK version ships one."

echo "== Account deletion (5.1.1 v) =="
has "delete_my_account\|deleteAccount\|Видалити акаунт\|Delete account" "$SRC" && ok "Account deletion wired in UI/code" || er "No account-deletion entry found."

echo "== UGC (Guideline 1.2) =="
has "report(" "$SRC" && has "block" "$SRC" && ok "Report + Block present" || er "Report and/or Block missing in UGC code."
has "EULA\|Terms of Service\|Умови\|zero.tolerance\|objectionable" "$ROOT" && ok "Terms/EULA reference found" || wn "No EULA/zero-tolerance clause found — 1.2 needs it for UGC."

echo "== Release hygiene =="
c=$(grep -rI --include="*.swift" -E "\bprint\(|NSLog\(" "$SRC" | wc -l | tr -d ' '); [ "$c" -gt 0 ] && wn "$c debug print/NSLog calls in source" || ok "No debug prints"
grep -rI --include="*.swift" -E "TODO|FIXME|placeholder|lorem" "$SRC" | grep -q . && wn "TODO/FIXME/placeholder left in source" || ok "No TODO/placeholder markers"
grep -rI --include="*.swift" -E "localhost|127\.0\.0\.1|http://|staging|\.dev/" "$SRC" | grep -q . && er "Dev/staging/insecure URL in source — must be prod HTTPS." || ok "No dev/staging URLs"
grep -rI --include="*.swift" -E "service_role|sk_live|secret|BEGIN PRIVATE KEY" "$SRC" | grep -q . && er "Possible hardcoded secret/service key in source." || ok "No obvious hardcoded secrets"

echo "== Localization sanity =="
for s in "Download over Wi-Fi only" "voted" "CLOSES" "HOME SET"; do
  has "$s" "$SRC" && wn "English UI string '$s' in a Ukrainian app — localize it."
done

echo "== IAP paywall completeness =="
has "restorePurchases\|AppStore.sync\|restore" "$SRC" && ok "Restore purchases present" || wn "No restore-purchases found — required on the paywall."

echo
echo "== RESULT:  $fail FAIL,  $warn WARN =="
[ "$fail" -gt 0 ] && echo "NOT ready: fix all FAIL first." || echo "No hard blockers from the scanner — finish the manual checklist in APP_STORE_READINESS.md."
exit 0
