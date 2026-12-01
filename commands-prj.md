# コマンド集(1つずつコピペで実行)

`scripts/` のスクリプトを、1コマンドずつに分解したものです。上から順に、1ブロックずつ実行してください。
説明は [SCENARIO.md](SCENARIO.md)、スクリプトで一括実行する場合は [README.md](README.md) を参照してください。

- 実行はすべて **同じターミナル(同じシェル)** で行ってください。「準備」で設定した変数を引き継ぎます。
- 「書込みあり」と書いたブロックは、JFrog Platform にリソースを作成します。すべてプロジェクト `PROJECT_KEY` の中に作られます。
- 後片付けは、最後の「後片付け」を参照してください。

---

## 準備: 変数の設定

`jf config show` で、使うサーバーIDを確認します。

```bash
jf config show
```

作業フォルダへ移動します(コピーした場所に合わせて変更)。

```bash
cd xray-supply-chain-demo
```

変数を設定します。`SERVER_ID` を自分のサーバーIDに、`PROJECT_KEY` を Project Admin 権限を持つプロジェクトのキーに変更してから実行してください。`PREFIX` はプロジェクトキーで始めてください(プロジェクト内のリポジトリ名の制約。既定はプロジェクトキーと同じ)。

```bash
export SERVER_ID=my-jfrog-server
export PROJECT_KEY=my-project
export PREFIX=$PROJECT_KEY
export REPO_LOCAL=$PREFIX-npm-local REPO_REMOTE=$PREFIX-npm-remote REPO_VIRTUAL=$PREFIX-npm
export BUILD_NAME=$PREFIX-app BUILD_NUMBER=1 RB_NAME=$PREFIX-rb
export POLICY_SEC=$PREFIX-sec-high POLICY_LIC=$PREFIX-lic-banned POLICY_OPS=$PREFIX-ops-risk
export WATCH_REPO=$PREFIX-watch-repo WATCH_BUILD=$PREFIX-watch-build WATCH_RB=$PREFIX-watch-rb
export DEMO_ROOT=$PWD
```

REST 用の本文を書き出す一時ファイルを用意します。

```bash
export BODY=$(mktemp)
```

アプリを脆弱な状態にします(再実行のときも、ここから)。

```bash
cp scripts/package.vulnerable.json app/package.json && rm -rf app/node_modules app/package-lock.json app/.npmrc app/.jfrog
```

---

## Act 2: 開発者のローカル監査(書込みなし)

依存をインストールします。

```bash
cd app && npm install --no-audit --no-fund --silent
```

脆弱性とライセンスを確認します(ポリシーなし=すべての既知脆弱性)。**期待: 24件前後**(Critical 2 / High 9 / Medium 11 / Low 2 前後。DB の更新で変動)。

```bash
jf audit --licenses --fail=false --extended-table --server-id=$SERVER_ID
```

SBOM(CycloneDX)を `out/` に出力します。**期待: bom_*.cdx.json など**。

```bash
mkdir -p $DEMO_ROOT/out && jf audit --sbom --format=cyclonedx --output-dir=$DEMO_ROOT/out --fail=false --server-id=$SERVER_ID
```

```bash
ls $DEMO_ROOT/out
```

元のフォルダへ戻ります。

```bash
cd $DEMO_ROOT
```

---

## Act 2b: `--static-sca`(書込みなし)

lock ファイルだけのフォルダへ移動します(`node_modules` は無い)。

```bash
cd lockfile-app && ls
```

(1) npm あり・通常の audit。**期待: 24件前後**。

```bash
jf audit --npm --fail=false --server-id=$SERVER_ID 2>&1 | grep -cE "CVE-[0-9]+-[0-9]+"
```

npm を PATH から外した環境(PM の無い CI)を作ります。

```bash
export NOPM=$(mktemp -d) && ln -sf "$(command -v jf)" "$NOPM/jf"
```

(2) npm なし・通常の audit。**期待: `npm ... executable file not found` のエラー**。

```bash
PATH="$NOPM:/usr/bin:/bin" jf audit --npm --fail=false --server-id=$SERVER_ID 2>&1 | grep -E "Error|not found" | head -2
```

(3) npm なし・`--static-sca`。**期待: (1) と同じ件数**。

```bash
PATH="$NOPM:/usr/bin:/bin" jf audit --static-sca --fail=false --server-id=$SERVER_ID 2>&1 | grep -cE "CVE-[0-9]+-[0-9]+"
```

```bash
cd $DEMO_ROOT
```

---

## Act 1: リポジトリ・ポリシー・Watch(書込みあり)

ローカル npm リポジトリ(Xray の Indexing 有効)。

```bash
echo "{\"rclass\":\"local\",\"packageType\":\"npm\",\"xrayIndex\":true,\"projectKey\":\"$PROJECT_KEY\"}" > $BODY && jf rt curl "/api/repositories/$REPO_LOCAL?project=$PROJECT_KEY" -X PUT -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

リモート npm リポジトリ(registry.npmjs.org のプロキシ)。

```bash
echo "{\"rclass\":\"remote\",\"packageType\":\"npm\",\"url\":\"https://registry.npmjs.org\",\"xrayIndex\":true,\"projectKey\":\"$PROJECT_KEY\"}" > $BODY && jf rt curl "/api/repositories/$REPO_REMOTE?project=$PROJECT_KEY" -X PUT -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

仮想 npm リポジトリ(上の2つを束ねる)。

```bash
cat > $BODY <<JSON
{"rclass":"virtual","packageType":"npm","projectKey":"$PROJECT_KEY","repositories":["$REPO_LOCAL","$REPO_REMOTE"],"defaultDeploymentRepo":"$REPO_LOCAL"}
JSON
jf rt curl "/api/repositories/$REPO_VIRTUAL?project=$PROJECT_KEY" -X PUT -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

セキュリティポリシー(High 以上でビルド失敗 + ダウンロード/配布ブロック)。

```bash
cat > $BODY <<JSON
{"name":"$POLICY_SEC","type":"security","rules":[{"name":"high-or-above","priority":1,"criteria":{"min_severity":"high"},"actions":{"fail_build":true,"block_release_bundle_distribution":true,"block_download":{"active":true,"unscanned":false}}}]}
JSON
jf xr curl "/api/v2/policies?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

ライセンスポリシー(GPL/AGPL を禁止、Unknown 不許可)。

```bash
cat > $BODY <<JSON
{"name":"$POLICY_LIC","type":"license","rules":[{"name":"banned-copyleft","priority":1,"criteria":{"banned_licenses":["GPL-3.0","AGPL-3.0","GPL-2.0"],"allow_unknown":false,"multi_license_permissive":true},"actions":{"fail_build":false}}]}
JSON
jf xr curl "/api/v2/policies?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

運用リスクポリシー(medium 以上)。

```bash
cat > $BODY <<JSON
{"name":"$POLICY_OPS","type":"operational_risk","rules":[{"name":"eol-or-very-old","priority":1,"criteria":{"op_risk_min_risk":"medium"},"actions":{"fail_build":false}}]}
JSON
jf xr curl "/api/v2/policies?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

リポジトリを対象にした Watch(3つのポリシーを割り当て)。

```bash
cat > $BODY <<JSON
{"general_data":{"name":"$WATCH_REPO","description":"demo repo watch","active":true},"project_resources":{"resources":[{"type":"repository","bin_mgr_id":"default","name":"$REPO_LOCAL","filters":[]}]},"assigned_policies":[{"name":"$POLICY_SEC","type":"security"},{"name":"$POLICY_LIC","type":"license"},{"name":"$POLICY_OPS","type":"operational_risk"}]}
JSON
jf xr curl "/api/v2/watches?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

**期待**: 各コマンドが `created successfully` を返す。

---

## Act 3: ビルドの発行と Indexing(書込みあり)

ビルド #1 を発行します。

```bash
cd $DEMO_ROOT/app && rm -rf node_modules .npmrc
```

`jf npm` の接続先を設定します(解決・公開とも仮想リポジトリ)。

```bash
jf npm-config --server-id-resolve=$SERVER_ID --server-id-deploy=$SERVER_ID --repo-resolve=$REPO_VIRTUAL --repo-deploy=$REPO_VIRTUAL --global=false
```

依存を Artifactory 経由でインストールします(Build Info に依存を記録)。

```bash
jf npm install --build-name=$BUILD_NAME --build-number=$BUILD_NUMBER --project=$PROJECT_KEY --no-audit --no-fund
```

環境変数を Build Info に収集します。

```bash
jf rt build-collect-env $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY
```

成果物を公開します。

```bash
jf npm publish --build-name=$BUILD_NAME --build-number=$BUILD_NUMBER --project=$PROJECT_KEY
```

Build Info を発行します。

```bash
jf rt build-publish $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY --server-id=$SERVER_ID
```

ビルドが Xray に登録済みか確認します。**期待: 未登録**。

```bash
jf xr curl "/api/v1/binMgr/default/builds?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID | python3 -c "import sys,json,os;print('登録済み' if os.environ['BUILD_NAME'] in json.load(sys.stdin)['indexed_builds'] else '未登録')"
```

**未登録のままビルドスキャンを実行します。期待: `Build ... is not selected for indexing` / 終了コード 1(これが正しい動作)。**

```bash
jf build-scan $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY --fail=true --server-id=$SERVER_ID; echo "exit code: $?"
```

ビルドを Xray の Indexing 対象に追加します(追加専用の API。他の人の設定は変更されません)。

```bash
echo "{\"names\":[\"$BUILD_NAME\"]}" > $BODY && jf xr curl "/api/v1/binMgr/builds?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

反映を待ちます。

```bash
sleep 15
```

ビルドを対象にした Watch を作成します(登録済みのビルドでないと作れません)。

```bash
cat > $BODY <<JSON
{"general_data":{"name":"$WATCH_BUILD","description":"demo build watch","active":true},"project_resources":{"resources":[{"type":"build","bin_mgr_id":"default","name":"$BUILD_NAME"}]},"assigned_policies":[{"name":"$POLICY_SEC","type":"security"},{"name":"$POLICY_LIC","type":"license"}]}
JSON
jf xr curl "/api/v2/watches?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

**再スキャンします。`--rescan=true` が必要です**(登録時に一度スキャン済みで、後から作った Watch が評価されないため)。**期待: 11 件の違反 / 終了コード 3**。

```bash
jf build-scan $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY --rescan=true --fail=true --server-id=$SERVER_ID; echo "exit code: $?"
```

```bash
cd $DEMO_ROOT
```

---

## Act 2c: `jf scan`(Watch 作成後に実行)

依存を同梱した成果物(tar.gz)を作ります。

```bash
export W=$(mktemp -d) && cp lockfile-app/package-lock.json $W/ && cp scripts/package.vulnerable.json $W/package.json && (cd $W && npm ci --ignore-scripts --no-audit --no-fund --silent) && mkdir -p out && tar -czf out/xraydemo-app-with-deps.tgz -C $W . && ls -lh out/xraydemo-app-with-deps.tgz
```

(a) すべての既知脆弱性。初回は Xray Indexer(約1分)を自動ダウンロードします。**期待: 24件前後**。

```bash
jf scan out/xraydemo-app-with-deps.tgz --vuln --licenses --fail=false --server-id=$SERVER_ID 2>&1 | grep -cE "CVE-[0-9]+-[0-9]+"
```

(b) Watch のポリシーで評価します。**期待: 11 件の違反 / 終了コード 3**。

```bash
jf scan out/xraydemo-app-with-deps.tgz --watches $WATCH_BUILD --server-id=$SERVER_ID > out/jf-scan.log 2>&1; echo "exit code: $?"; grep -E "Found .* violations" out/jf-scan.log
```

(c) 比較: `npm pack` した成果物(依存は宣言のみ)。

```bash
(cd app && npm pack --silent --pack-destination $DEMO_ROOT/out >/dev/null 2>&1) && ls out/xraydemo-app-1.0.*.tgz
```

**期待: 0 件**(依存が同梱されていないため)。

```bash
jf scan $(ls out/xraydemo-app-1.0.*.tgz | head -1) --vuln --fail=false --server-id=$SERVER_ID 2>&1 | grep -cE "CVE-[0-9]+-[0-9]+"
```

---

## Act 5: 修正してビルド #2(書込みあり)

依存を最新に更新します。

```bash
cd $DEMO_ROOT/app && npm install lodash@latest minimist@latest node-fetch@latest express@latest --save --no-audit --no-fund --silent
```

成果物が build #1 と重ならないよう、バージョンを変えます(Release Bundle が成果物を参照するため)。

```bash
npm pkg set version=1.0.1
```

ビルド #2 の番号に切り替えます。

```bash
export BUILD_NUMBER=2 && rm -rf node_modules .npmrc
```

`jf npm` の接続先を設定します。

```bash
jf npm-config --server-id-resolve=$SERVER_ID --server-id-deploy=$SERVER_ID --repo-resolve=$REPO_VIRTUAL --repo-deploy=$REPO_VIRTUAL --global=false
```

```bash
jf npm install --build-name=$BUILD_NAME --build-number=$BUILD_NUMBER --project=$PROJECT_KEY --no-audit --no-fund
```

```bash
jf rt build-collect-env $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY
```

```bash
jf npm publish --build-name=$BUILD_NAME --build-number=$BUILD_NUMBER --project=$PROJECT_KEY
```

```bash
jf rt build-publish $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY --server-id=$SERVER_ID
```

スキャンします。**期待: 違反なし / 終了コード 0**。

```bash
jf build-scan $BUILD_NAME $BUILD_NUMBER --project=$PROJECT_KEY --fail=true --server-id=$SERVER_ID; echo "exit code: $?"
```

```bash
cd $DEMO_ROOT
```

---

## Act 6: Release Bundle v2(書込みあり)

署名キーは `--signing-key` を省略(プラットフォームの既定キーを使用)します。自分のキーを使う場合は、各 `jf release-bundle-create` の末尾に `--signing-key=<キー名>` を足してください。

[A] build #1 から 1.0.0 を作成します(Watch 作成前)。

```bash
jf release-bundle-create $RB_NAME 1.0.0 --source-type-builds "name=$BUILD_NAME, id=1, include-deps=true" --project=$PROJECT_KEY --sync=true --server-id=$SERVER_ID
```

Xray の登録状況を確認します。**期待: 未登録 または 登録済み**(プロジェクトの Release Bundle は自動登録されないことが多いですが、実行のたびに変わりました。「未登録」の場合のみ次の手順で登録します)。

```bash
sleep 10; jf xr curl "/api/v1/binMgr/default/release_bundle_v2?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID | python3 -c "import sys,json,os;print('登録済み' if any(os.environ['RB_NAME'] in x for x in json.load(sys.stdin)['indexed_release_bundle_v2']) else '未登録')"
```

### (Optional) 「未登録」と出た場合のみ: 手動で Indexing に登録する

**上の確認で「登録済み」と出た場合は、このセクションは飛ばしてください。**(実行しても、現行の一覧に自分の分を足して送るだけなので害はありません)

登録の API(PUT)は、一覧**全体を置換**します。次の3ステップは「現行の一覧を取得 → 自分の Release Bundle だけを足す → 送信」の手順です。
プロジェクト単位の設定ですが、他のメンバーが登録した分を消さないよう、必ず **1 → 2 → 3 の順** に実行してください。他の人が同時に同じ設定を変更している環境では実行を避けてください。

1. 現行の一覧をバックアップします(元に戻せるように、`out/` に保存)。

```bash
mkdir -p $DEMO_ROOT/out && jf xr curl "/api/v1/binMgr/default/release_bundle_v2?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID > $DEMO_ROOT/out/rbv2-index-backup.json && python3 -c "import json;d=json.load(open('$DEMO_ROOT/out/rbv2-index-backup.json'));print('現在の登録数:',len(d['indexed_release_bundle_v2']))"
```

2. バックアップに自分の Release Bundle だけを足した、新しい一覧を作ります(まだ送信しません)。

```bash
python3 - > $DEMO_ROOT/out/rbv2-index-new.json <<'PY'
import json,os
d=json.load(open(os.environ["DEMO_ROOT"]+"/out/rbv2-index-backup.json")); n="["+os.environ["PROJECT_KEY"]+"-release-bundles-v2]/"+os.environ["RB_NAME"]
idx=d.get("indexed_release_bundle_v2",[]); non=[x for x in d.get("non_indexed_release_bundle_v2",[]) if x!=n]
if n not in idx: idx.append(n)
print(json.dumps({"indexed_release_bundle_v2":idx,"non_indexed_release_bundle_v2":non}))
PY
```

3. 送信する前に、「他の人の分が1件も減っていない」ことを確認します。**期待: `lost: []`(消える登録がない)と、登録数が 1 増える(または同じ)**。

```bash
python3 -c "import json;a=json.load(open('$DEMO_ROOT/out/rbv2-index-backup.json'))['indexed_release_bundle_v2'];b=json.load(open('$DEMO_ROOT/out/rbv2-index-new.json'))['indexed_release_bundle_v2'];print('before',len(a),'after',len(b),'lost:',sorted(set(a)-set(b)))"
```

4. 問題がなければ送信します。

```bash
jf xr curl "/api/v1/binMgr/default/release_bundle_v2?projectKey=$PROJECT_KEY" -X PUT -H 'Content-Type: application/json' -d @$DEMO_ROOT/out/rbv2-index-new.json -s --server-id=$SERVER_ID
```

5. 反映を待って、登録されたことを確認します。**期待: 登録済み**。

```bash
sleep 5; jf xr curl "/api/v1/binMgr/default/release_bundle_v2?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID | python3 -c "import sys,json,os;print('登録済み' if any(os.environ['RB_NAME'] in x for x in json.load(sys.stdin)['indexed_release_bundle_v2']) else '未登録')"
```

元に戻す場合は、バックアップの内容をそのまま送信します(`out/rbv2-index-backup.json` から `indexed_release_bundle_v2` と `non_indexed_release_bundle_v2` だけを取り出した形が必要です)。迷う場合は `bash scripts/99-cleanup.sh` が自分の分だけを差し引きます。

Release Bundle を対象にした Watch を作成します。

```bash
cat > $BODY <<JSON
{"general_data":{"name":"$WATCH_RB","description":"demo RB v2 watch","active":true},"project_resources":{"resources":[{"type":"releaseBundleV2","bin_mgr_id":"default","name":"$RB_NAME"}]},"assigned_policies":[{"name":"$POLICY_SEC","type":"security"},{"name":"$POLICY_LIC","type":"license"}]}
JSON
jf xr curl "/api/v2/watches?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

[C] Watch 作成後に、build #1(違反あり)から 1.1.0 を作成します。

```bash
jf release-bundle-create $RB_NAME 1.1.0 --source-type-builds "name=$BUILD_NAME, id=1, include-deps=true" --project=$PROJECT_KEY --sync=true --server-id=$SERVER_ID
```

build #2(修正後)から 2.1.0 を作成します。

```bash
jf release-bundle-create $RB_NAME 2.1.0 --source-type-builds "name=$BUILD_NAME, id=2, include-deps=true" --project=$PROJECT_KEY --sync=true --server-id=$SERVER_ID
```

Xray のスキャンを待ちます。

```bash
sleep 45
```

バージョン別の違反数を確認します。**期待: `1.1.0` が 11 件。`2.1.0` は出ない。`1.0.0` は出る場合と出ない場合がある**(Watch 作成前に作った分は評価されないことがある)。

```bash
echo "{\"filters\":{\"watch_name\":\"$WATCH_RB\"},\"pagination\":{\"limit\":100}}" > $BODY && jf xr curl "/api/v1/violations?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID | python3 -c "import sys,json,re,collections;v=json.load(sys.stdin).get('violations',[]);print('total',len(v),dict(collections.Counter(re.search(r'-rb:([0-9.]+)',x['violation_details_url']).group(1) for x in v)))"
```

---

## Act 7: レポート(書込みあり: レポート作成のみ)

脆弱性レポート(直近2ビルド、Critical/High)を作成します。出力される `report_id` を控えてください。

```bash
cat > $BODY <<JSON
{"name":"$PREFIX-vuln-report","resources":{"builds":{"names":["$BUILD_NAME"],"number_of_latest_versions":2}},"filters":{"severity":["Critical","High"]}}
JSON
jf xr curl "/api/v1/reports/vulnerabilities?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

控えた `report_id` を設定します(`1234` を置き換え)。

```bash
export REPORT_ID=1234
```

完了を確認します。**期待: `"status":"completed"`**。

```bash
jf xr curl "/api/v1/reports/$REPORT_ID?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID
```

CSV(zip)でエクスポートします。

```bash
mkdir -p out && jf xr curl "/api/v1/reports/export/$REPORT_ID?projectKey=$PROJECT_KEY&file_name=$PREFIX-vuln-report&format=csv" -s -o out/$PREFIX-vuln-report.zip --server-id=$SERVER_ID && ls -l out/$PREFIX-vuln-report.zip
```

ライセンスレポートも同様に作成します。

```bash
cat > $BODY <<JSON
{"name":"$PREFIX-license-report","resources":{"builds":{"names":["$BUILD_NAME"],"number_of_latest_versions":2}},"filters":{}}
JSON
jf xr curl "/api/v1/reports/licenses?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID
```

---

## Act 8: SBOM の Xray 情報付加(書込みなし)

Act 2 で作った CycloneDX に、Xray の脆弱性・ライセンス情報を付加します。

```bash
cd out && F=$(ls bom_*.cdx.json | head -1) && jf sbom-enrich "$F" --server-id=$SERVER_ID > "enriched-$F" && ls -l "enriched-$F"; cd $DEMO_ROOT
```

---

## Act 9: RBAC(Project Admin 版。コマンドは無し)

グループ・権限ターゲット(`/api/security/groups`、`/api/v2/security/permissions`)の作成は**プラットフォーム管理者**の操作です。Project Admin では作れないため、ここでは UI で見せます。

*Administration → Projects → `PROJECT_KEY` → Members / Roles*
- **Roles**: カスタムロールを作成し、必要な権限(リポジトリ/ビルドの読み取り、Xray の Manage Policies / Watches / Reports など)だけを付与します。
- **Members**: 既存のユーザーまたはグループに、そのロールを割り当てます。

プラットフォーム管理者で実行する場合は、`scripts/10-rbac-platform-admin.sh` が API でグループと権限ターゲットを作成します。

---

## Act 0: 用語を実物で見る(読み取りのみ。いつでも)

Indexing 済みのリポジトリ。

```bash
jf xr curl "/api/v1/binMgr/default/repos?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID | python3 -c "import sys,json,os;p=os.environ['PREFIX'];print([r['name'] for r in json.load(sys.stdin)['indexed_repos'] if r['name'].startswith(p)])"
```

Indexing 済みのビルド。

```bash
jf xr curl "/api/v1/binMgr/default/builds?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID | python3 -c "import sys,json,os;p=os.environ['PREFIX'];print([b for b in json.load(sys.stdin)['indexed_builds'] if b.startswith(p)])"
```

Indexing 済みの Release Bundle。

```bash
jf xr curl "/api/v1/binMgr/default/release_bundle_v2?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID | python3 -c "import sys,json,os;p=os.environ['PREFIX'];print([b for b in json.load(sys.stdin)['indexed_release_bundle_v2'] if p in b])"
```

ポリシー(例: セキュリティ)。

```bash
jf xr curl "/api/v2/policies/$POLICY_SEC?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID
```

Watch(例: ビルド)。

```bash
jf xr curl "/api/v2/watches/$WATCH_BUILD?projectKey=$PROJECT_KEY" -s --server-id=$SERVER_ID
```

Watch ごとの違反件数(例: ビルド Watch)。

```bash
echo "{\"filters\":{\"watch_name\":\"$WATCH_BUILD\"},\"pagination\":{\"limit\":1}}" > $BODY && jf xr curl "/api/v1/violations?projectKey=$PROJECT_KEY" -X POST -H 'Content-Type: application/json' -d @$BODY -s --server-id=$SERVER_ID | python3 -c "import sys,json;print(json.load(sys.stdin).get('total_violations'))"
```

---

## 後片付け

共有の Indexing 設定を「自分の分だけ」差し引く処理(取得 → 差し引き → 送信)が含まれるため、コマンドを1つずつ手で打つより、スクリプトを推奨します。

```bash
bash scripts/99-cleanup.sh
```
