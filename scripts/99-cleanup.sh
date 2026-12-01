#!/usr/bin/env bash
# $PREFIX- 付きの作成物のみ削除。
source "$(dirname "$0")/env.sh"
BODY=$(mktemp)

for W in $WATCH_REPO $WATCH_BUILD $WATCH_RB; do
  jf xr curl /api/v2/watches/$W -X DELETE -s --server-id=$SERVER_ID; echo
done

for P in $POLICY_SEC $POLICY_LIC $POLICY_OPS; do
  jf xr curl /api/v2/policies/$P -X DELETE -s --server-id=$SERVER_ID; echo
done

for V in 1.0.0 1.1.0 2.1.0; do
  jf release-bundle-delete-local $RB_NAME $V --quiet --server-id=$SERVER_ID 2>/dev/null
done

for ID in $(cat "$DEMO_ROOT/out/report-ids.txt" 2>/dev/null); do
  jf xr curl /api/v1/reports/$ID -X DELETE -s --server-id=$SERVER_ID; echo
done

jf rt curl /api/v2/security/permissions/$PERMISSION_NAME -X DELETE -s --server-id=$SERVER_ID
jf rt curl /api/security/groups/$GROUP_NAME -X DELETE -s --server-id=$SERVER_ID

mkdir -p "$DEMO_ROOT/out"
jf xr curl /api/v1/binMgr/default/builds -s --server-id=$SERVER_ID > "$DEMO_ROOT/out/builds-index-backup.json"
python3 - > $BODY <<'PY'
import json,os
d=json.load(open(os.environ["DEMO_ROOT"]+"/out/builds-index-backup.json")); n=os.environ["BUILD_NAME"]
print(json.dumps({"indexed_builds":[x for x in d["indexed_builds"] if x!=n],
                  "non_indexed_builds":sorted(set(d.get("non_indexed_builds",[]))|{n})}))
PY
jf xr curl /api/v1/binMgr/default/builds -X PUT -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID; echo

jf xr curl /api/v1/binMgr/default/release_bundle_v2 -s --server-id=$SERVER_ID > "$DEMO_ROOT/out/rbv2-index-backup2.json"
python3 - > $BODY <<'PY'
import json,os
d=json.load(open(os.environ["DEMO_ROOT"]+"/out/rbv2-index-backup2.json")); n="[release-bundles-v2]/"+os.environ["RB_NAME"]
print(json.dumps({"indexed_release_bundle_v2":[x for x in d["indexed_release_bundle_v2"] if x!=n],
                  "non_indexed_release_bundle_v2":d.get("non_indexed_release_bundle_v2",[])}))
PY
jf xr curl /api/v1/binMgr/default/release_bundle_v2 -X PUT -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID; echo

jf rt curl "/api/build/$BUILD_NAME?deleteAll=1" -X DELETE -s --server-id=$SERVER_ID; echo

for R in $REPO_VIRTUAL $REPO_REMOTE $REPO_LOCAL; do
  jf rt curl /api/repositories/$R -X DELETE -s --server-id=$SERVER_ID; echo
done

rm -f $BODY
rm -rf "$DEMO_ROOT/out" "$DEMO_ROOT/app/node_modules"
