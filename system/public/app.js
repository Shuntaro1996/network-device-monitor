// =========================================================================
// 【初心者向けの簡単な解説】
// このファイルは、監視画面の「動きやロジック（JavaScript）」を制御する脳にあたるプログラムです。
// HTML（骨組み）やCSS（装飾）に命を吹き込み、動きのある動的なシステムにします。
// 
// 主な仕事（役割）：
// 1. 【定期データの取得】: サーバー（Server.ps1）から数秒おきに最新のPING遅延時間や
//    通信量のデータを取得し、画面上の数値やステータス表示を自動で更新します。
// 2. 【動的グラフの描画】: 蓄積された遅延データをもとに、時間経過に伴う変化を示す
//    なめらかな折れ線グラフ（Chart.jsライブラリ）を描画します。
// 3. 【ネットワーク図の構築】: 機器同士の接続関係（トポロジー）を解析し、
//    ドラッグで動かせる円状のネットワーク構成マップ（vis.jsライブラリ）を動的に組み立てます。
// 4. 【アラート通知の発動】: 取得した遅延時間がユーザーの設定値（例: 100ms）を超えた際に、
//    ブラウザの右上に赤い「警告トースト」を表示したり、デスクトップ通知で管理者に知らせます。
// 5. 【ファイルの処理】: CSVファイルやJSONファイルを読み取って機器登録データを復元したり、
//    現在の設定をローカルPCにファイル保存（エクスポート）する機能の窓口になります。
//
// 【このファイルの地図】全体が DOMContentLoaded の 1 つの関数の中にあります。次の見出しで検索してください。
//   Toast Notification System ... 右上の通知 (showToast)
//   Remote Management Form Controls ... 機器の登録画面の、リモート操作の入力欄
//   Operation Guide & Glossary Modal Setup ... 操作ガイド
//   Log Retention Presets & Manual Cleanup ... ログの保存日数と手動削除
//   fetchStatus / updateDeviceData ... 監視データの定期取得と、画面への反映 (画面の更新の中心)
//   initTopology / updateTopologyStatus ... 構成図
//   Iperf Server Mode Logic ... 帯域測定
//   SNMP Detailed Modal Logic ... SNMP 詳細の画面
//   Export / Import Devices ... 機器一覧の JSON / CSV の入出力
//   Bulk Action Bar ... 複数の機器の一括操作
//   MTR / History Logic ... 経路の診断と過去のグラフ
//   8 Major Features Implementation ... 監査ログ、OBR の無線履歴、Syslog、コンフィグの控えなど
//   Milestone 2 ... リモート実行と、機器のログ取得
//
// 【変更するときの注意】
// - サーバーから来た値を innerHTML に入れるときは、必ず escapeHTML() を通してください。
// - 機器の IP アドレスを要素の id に使うときは、点をハイフンに変えています (safeIpId)。
// - 更新の間隔が短いので、fetchStatus から呼ばれる処理を重くすると画面全体が遅くなります。
// =========================================================================

// ページの部品がそろってから画面の処理を始める。部品の取得や、ボタンの処理の登録は、ほとんどがこの中にある
document.addEventListener('DOMContentLoaded', () => {
    // Discovery Scan Logic
    const scanStartIp = document.getElementById('scan-start-ip');
    const scanEndIp = document.getElementById('scan-end-ip');
    const scanStartBtn = document.getElementById('scan-start-btn');
    const scanStatus = document.getElementById('scan-status');
    const scanResultsContainer = document.getElementById('scan-results-container');
    const scanResultsList = document.getElementById('scan-results-list');
    const scanAddSelectedBtn = document.getElementById('scan-add-selected-btn');

    let scannedIps = [];
    let scannedHosts = {};   // スキャンで分かった機器の情報 (IP アドレスがキー)

    if (scanStartBtn) {
        // 「スキャン開始」: 入力された範囲を /api/scan で調べ、応答した機器を一覧に出す
        scanStartBtn.addEventListener('click', async () => {
            const start = scanStartIp.value.trim();
            const end = scanEndIp.value.trim();
            if (!start || !end) {
                alert('開始IPと終了IPを入力してください。');
                return;
            }

            scanStartBtn.disabled = true;
            scanStartBtn.textContent = 'スキャン中...';
            scanStatus.style.display = 'block';
            scanStatus.textContent = 'ネットワークをスキャン中... (時間がかかる場合があります)';
            // 一覧の表示と非表示は hidden クラスで切り替える
            // (style.css の .hidden は !important なので、style.display を変えても表示されない)
            scanResultsContainer.classList.add('hidden');
            scanResultsList.innerHTML = '';
            scannedIps = [];

            try {
                const res = await fetch(`/api/scan?start=${encodeURIComponent(start)}&end=${encodeURIComponent(end)}`);
                if (res.ok) {
                    const data = await res.json();
                    if (data.activeIps && data.activeIps.length > 0) {
                        scannedIps = data.activeIps;
                        scanStatus.textContent = `${scannedIps.length} 台の稼働中の機器が見つかりました。`;
                        scanResultsContainer.classList.remove('hidden');
                        // 機器の情報 (名前・機器番号・種類の説明)。取れない項目は空になる
                        scannedHosts = {};
                        (data.hosts || []).forEach(host => { scannedHosts[host.ip] = host; });

                        scannedIps.forEach(ip => {
                            const isAlreadyAdded = devices.some(d => d.ip === ip);
                            const host = scannedHosts[ip] || {};
                            const details = [host.name, host.mac].filter(Boolean).join(' / ');
                            const div = document.createElement('div');
                            div.style.cssText = `
                                padding: 4px 8px;
                                background: ${isAlreadyAdded ? 'var(--lift-05)' : 'rgba(59, 130, 246, 0.2)'};
                                border: 1px solid ${isAlreadyAdded ? 'transparent' : 'rgba(59, 130, 246, 0.4)'};
                                border-radius: 4px;
                                font-size: 0.8rem;
                                display: flex;
                                align-items: center;
                                gap: 6px;
                                opacity: ${isAlreadyAdded ? '0.5' : '1'};
                            `;
                            // 機器の名前や説明は機器側で自由に決められる値なので、必ず escapeHTML を通す
                            div.innerHTML = `
                                <input type="checkbox" value="${escapeHTML(ip)}" ${isAlreadyAdded ? 'disabled' : 'checked'}>
                                <div style="min-width:0; overflow-wrap:anywhere;">
                                    <div><strong>${escapeHTML(ip)}</strong>${isAlreadyAdded ? ' <span style="font-size:0.72rem;">(登録済み)</span>' : ''}</div>
                                    ${details ? `<div>${escapeHTML(details)}</div>` : ''}
                                    <div style="color:var(--text-muted);">${escapeHTML(host.kind || '不明')}</div>
                                </div>
                            `;
                            scanResultsList.appendChild(div);
                        });
                    } else {
                        scanStatus.textContent = '稼働中の機器は見つかりませんでした。';
                    }
                } else {
                    scanStatus.textContent = 'スキャン中にエラーが発生しました。';
                }
            } catch (err) {
                console.error('Scan error:', err);
                scanStatus.textContent = '通信エラーが発生しました。';
            } finally {
                scanStartBtn.disabled = false;
                scanStartBtn.textContent = 'スキャン開始';
            }
        });
    }

    if (scanAddSelectedBtn) {
        // 検索結果で選んだ機器を /api/devices/bulk でまとめて登録する。グループは Scanned、コミュニティ名は public で始める
        scanAddSelectedBtn.addEventListener('click', async () => {
            const selectedIps = Array.from(scanResultsList.querySelectorAll('input:checked')).map(cb => cb.value);
            if (selectedIps.length === 0) return;

            const newDevices = selectedIps.map(ip => ({
                ip: ip,
                // 機器の名前が分かっていれば、その名前で登録する
                name: (scannedHosts[ip] && scannedHosts[ip].name) || ip,
                group: 'Scanned',
                community: 'public',
                enabled: true
            }));

            try {
                const res = await fetch('/api/devices/bulk', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(newDevices)
                });
                if (res.ok) {
                    // 200 でも、中身に問題がある行は飛ばされている (飛ばした数は skipped)。追加できた台数だけを知らせる
                    const result = describeBulkSkipped(await res.json().catch(() => null));
                    const added = selectedIps.length - result.skipped;
                    if (added > 0) showToast('info', '機器の追加', `${added} 台の機器を追加しました。`, 3000);
                    if (result.message) alert(result.message);
                    await fetchDevices();
                    scanResultsContainer.classList.add('hidden');
                } else {
                    alert('機器の追加に失敗しました。');
                }
            } catch (err) {
                console.error('Bulk add error:', err);
            }
        });
    }
    // Utility function to escape HTML special characters
    // 画面に入れる値の HTML の特殊文字を置き換えて、スクリプトとして動かないようにする
    // 値がないもの (null, undefined, 空文字, false) は空文字を返す。数値の 0 は有効な値なので "0" にする
    // (0 まで消すと、件数や遅延が 0 のときに画面が空欄になる。テストは tests/app-functions.check.js)
    function escapeHTML(str) {
        if (!str && str !== 0) return '';
        return str.toString()
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/'/g, '&#039;');
    }

    // 【画面の部品を出す・隠す】
    // 目的: index.html で最初から隠してある部品 (class="hidden") を、確実に出したり隠したりする。
    // 入力: el = 部品 (null のときは何もしない)、shown = true で出す / false で隠す
    // なぜ class で切り替えるのか: style.css の .hidden は「display: none !important」で、
    //   !important は el.style.display = 'flex' のような書き方より強い。そのため style.display だけで出そうとすると、
    //   何をしても画面に出なかった (構成図の「機器設定」のパネルや、画像のアップロード欄がこれで開かなかった)。
    //   そこで hidden の class を付け外しする。style.display は空に戻し、並べ方 (flex など) は style.css の指定に任せる
    //   (前に style.display = 'none' と書いたものが残っていると、class を外しても出てこないため)。
    // 変更するときの注意: 最初から class="hidden" の部品を出すときは、style.display ではなくこの関数を使うこと。
    //   tests/app-functions.check.js が、hidden の部品を style.display だけで出そうとしている所を探して知らせる
    function setElementShown(el, shown) {
        if (!el) return;
        el.classList.toggle('hidden', !shown);
        el.style.display = '';
    }

    // 【一括登録 (/api/devices/bulk) の結果の読み取り】
    // 目的: サーバーが中身に問題のある行を飛ばしたとき (応答は 200 のまま)、どの機器が登録できなかったかを知らせる。
    // 入力: 応答の本文 (JSON を読んだもの。読めなかったときは null)
    // 結果: { skipped: 飛ばした行の数, ips: その IP の一覧, message: 画面に出す文 (飛ばした行が無いときは空文字) }
    // なぜ必要か: 以前は応答が 200 かどうかだけを見ていたため、1 台だけの登録で行が飛ばされると、
    //   機器は登録されていないのに、入力欄が消えて成功したように見えていた。
    // 変更するときの注意:
    // - 項目名 (skipped / skippedIps) は、サーバーの api\Devices.ps1 の /api/devices/bulk と合わせる。
    // - message は alert() で出す前提の文字列 (HTML ではない)。innerHTML に入れるときは escapeHTML() を通すこと。
    // - テストは tests/app-functions.check.js
    function describeBulkSkipped(body) {
        const skipped = body && Number(body.skipped) > 0 ? Math.floor(Number(body.skipped)) : 0;
        if (skipped === 0) return { skipped: 0, ips: [], message: '' };
        const ips = body && Array.isArray(body.skippedIps) ? body.skippedIps.map(ip => String(ip)) : [];
        // skippedDetails (IP と理由の組) があれば、IP の横に理由を書く (使えないグループ名など)。
        // 無いとき (前の版のサーバー) は IP だけを並べる
        const reasonByIp = {};
        if (body && Array.isArray(body.skippedDetails)) {
            body.skippedDetails.forEach(d => {
                if (d && d.ip !== undefined && d.reason) reasonByIp['ip:' + String(d.ip)] = String(d.reason);
            });
        }
        const lines = ips.slice(0, 10).map(ip => reasonByIp['ip:' + ip] ? `${ip}: ${reasonByIp['ip:' + ip]}` : ip);
        const list = lines.length > 0 ? `\n${lines.join('\n')}${ips.length > 10 ? '\n…ほか' : ''}` : '';
        const message = `次の ${skipped} 台は登録できませんでした (ポート番号が数でない、使えないグループ名 など)。` +
            `${list}\n\n詳しい理由は、サーバーの黒い画面 (Start-Monitor.bat の画面) にも表示しています。`;
        return { skipped, ips, message };
    }

    // 【使えないグループ名】
    // 目的: 画面はグループ名を JavaScript の「名前と値の表 (オブジェクト)」の名前として使う。"constructor" や "toString" などは、
    //   その表がもともと持っている名前と同じなので、グループの一覧を作るところで取り違えが起き、構成図が描けなくなる。
    //   そこで、この名前を付けようとしたら、送る前にエラーで知らせる (サーバーも同じ名前を断る)。
    // 大文字と小文字は区別する。JavaScript の名前は区別されるので、"Constructor" は問題なく使える。
    // 変更するときの注意: 一覧は Server.ps1 の Get-GroupNameProblem と同じにすること (tests\BulkAction.Tests.ps1 が比べる)
    const RESERVED_GROUP_NAMES = ['__proto__', 'constructor', 'hasOwnProperty', 'isPrototypeOf', 'propertyIsEnumerable',
        'toLocaleString', 'toString', 'valueOf', '__defineGetter__', '__defineSetter__', '__lookupGetter__', '__lookupSetter__'];

    // グループ名が使えるかを確かめる。入力: グループ名  結果: 使えない名前なら理由の文 (alert で出す前提)、使えるなら空文字
    // テストは tests/app-functions.check.js
    function getGroupNameError(name) {
        const trimmed = String(name === undefined || name === null ? '' : name).trim();
        if (RESERVED_GROUP_NAMES.indexOf(trimmed) >= 0) {
            return `グループ名「${trimmed}」は使えません (画面の内部で使う名前と同じため、構成図が描けなくなります)。別の名前にしてください。`;
        }
        return '';
    }

    // 【テーマに合わせた文字色】
    // 目的: 状態の色 (緑・黄・赤など) を文字に使うとき、デイモードでは濃い色に置き換えて読みやすくします。
    // 入力: 色の文字列 (#ef4444 など)。結果: デイモードなら対応する濃い色、ナイトモードなら入力のままの色。
    // なぜ CSS 変数にしないか: 構成図の機器カードは画像 (SVG) として描くので CSS 変数が効きません。
    //   また状態の判定に #ef4444 のような値そのものを比べている箇所があり (createNodeSvg など)、
    //   元の値は変えられません。そこで文字を描く直前にだけ、この関数で色を置き換えます。
    // 変更するときの注意: 濃い色は style.css の :root[data-theme="day"] の --text-* と同じ値にそろえてください。
    const DAY_TEXT_COLORS = {
        '#10b981': '#047857', '#34d399': '#047857',
        '#f59e0b': '#b45309', '#fbbf24': '#92400e',
        '#ef4444': '#b91c1c', '#f87171': '#b91c1c',
        '#c084fc': '#7e22ce', '#60a5fa': '#1d4ed8',
        '#94a3b8': '#475569', '#64748b': '#475569'
    };
    // デイモードでは、明るい背景で読みにくい文字色だけを濃い色に置き換える。ナイトモードではそのまま返す。
    function themeTextColor(color) {
        const isDay = document.documentElement.getAttribute('data-theme') === 'day';
        return (isDay && DAY_TEXT_COLORS[color]) || color;
    }

    // グラフの文字と目盛り線の色を、今の画面テーマ (昼・夜) に合わせて返す
    function getChartThemeColors() {
        const isDay = document.documentElement.getAttribute('data-theme') === 'day';
        return {
            textColor: isDay ? '#0f172a' : '#f8fafc',
            gridColor: isDay ? 'rgba(0,0,0,0.12)' : 'rgba(255,255,255,0.05)'
        };
    }

    // リンク先として使ってよいURLだけを返す (javascript: など、クリックで任意の処理が動くURLは無効にする)
    // 「\\サーバー\共有」や「C:\フォルダ」のようなパスは file: のURLに直す
    function safeLinkUrl(url) {
        const u = (url || '').toString().trim();
        if (!u) return '';
        if (/^(https?|file):/i.test(u)) return u;
        if (/^\\\\/.test(u)) return 'file:' + u.replace(/\\/g, '/');            // \\server\share → file://server/share
        if (/^[a-zA-Z]:[\\/]/.test(u)) return 'file:///' + u.replace(/\\/g, '/'); // C:\docs → file:///C:/docs
        if (/^[a-zA-Z0-9.\-]+:\d+(?:[/?#]|$)/.test(u)) return 'http://' + u;      // printer.local:8080 のような「名前:ポート番号」
        if (/^[a-zA-Z][a-zA-Z0-9+.\-]*:/.test(u)) return '';
return 'http://' + u;
    }

    // Utility function to escape XML/SVG special characters
    function escapeXml(str) {
        if (!str) return '';
        return str.toString()
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/'/g, '&apos;');
    }

    // IP Conflict Detection: Check if IP already exists
    function isIpConflicted(ip, currentOldIp = null) {
        return devices.some(d => d.ip === ip && d.ip !== currentOldIp);
    }

    // Dependency Suppression Logic: Check if all parents are offline
    function isAlertSuppressed(ip) {
        if (systemConfig.enableParentSuppression === false) return false;
        const dev = devices.find(d => d.ip === ip);
        if (!dev || !dev.connectedTo || typeof dev.connectedTo !== 'string') return false;
        
        // 親が IP のないハブなら、ハブの上の IP のある機器を親として見る (サーバーの判定と同じ。resolveParentDeviceIps を参照)
        const parents = resolveParentDeviceIps(dev.connectedTo.split(','), hubs);
        if (parents.length === 0) return false;

        // 親機器がすべて障害中のときだけ抑止する (サーバー側の判定と同じ)
        // 親を一時停止しただけ・状態がまだ分からないときは、子機器の異常を隠さない
        return parents.every(parentIp => {
            const pStatus = window.lastStatusData ? window.lastStatusData[parentIp] : null;
            return !!pStatus && ['Failed', 'Error', 'Offline'].includes(pStatus.status);
        });
}

    // =========================================================
    // Toast Notification System
    // =========================================================
    const TOAST_COOLDOWN_MS = 60000; // 同一デバイスの連続通知を60秒間抑制
    const alertCooldowns = {};       // { ip: { latency: timestamp, offline: timestamp } }

    // 右上に通知を出す。type は info / success / warning / error で、指定の時間が過ぎると自動で消える。
    // title と message は中で escapeHTML を通すので、呼ぶ側で変換しなくてよい (二重に変換しないこと)。
    function showToast(type, title, message, durationMs = 8000) {
        const container = document.getElementById('toast-container');
        if (!container) return;

        const toast = document.createElement('div');
        toast.className = `toast toast-${type}`;

        const safeTitle = escapeHTML(title);
        const safeMessage = escapeHTML(message);

        const icons = { warning: '⚠️', error: '🔴', info: 'ℹ️', success: '✅' };
        toast.innerHTML = `
            <span class="toast-icon">${icons[type] || '🔔'}</span>
            <div class="toast-body">
                <div class="toast-title">${safeTitle}</div>
                <div class="toast-msg">${safeMessage}</div>
            </div>
            <button class="toast-close" title="閉じる">✕</button>
            <div class="toast-progress" style="animation-duration: ${durationMs}ms;"></div>
        `;

        // Close button
        toast.querySelector('.toast-close').addEventListener('click', () => dismissToast(toast));
        container.appendChild(toast);

        // Auto-dismiss
        const timer = setTimeout(() => dismissToast(toast), durationMs);
        toast._timer = timer;
    }

    // 設定の保存に失敗したことを、サーバーが返した理由つきで知らせる
    // 入力: fetch の応答。本文が JSON でなくても動くよう、読めないときは決まった文を出す
    // ※ 設定は動いているサーバーに反映済みのことがある。「再起動で元に戻る」などの説明はサーバーの文に任せる
    async function showConfigSaveFailure(res) {
        let detail = '';
        try { detail = (await res.json()).error || ''; } catch (e) {}
        showToast('error', '❌ 保存失敗', detail || '設定の保存に失敗しました。');
    }

    // 通知を消す。消える動きを見せてから要素を取り除く (320ms は CSS の動きの長さに合わせた値)。
    function dismissToast(toast) {
        clearTimeout(toast._timer);
        toast.classList.add('toast-hiding');
        setTimeout(() => toast.remove(), 320);
    }

    // 同じ機器の同じ種類の通知を出してよいかを判定し、出してよければ時刻を記録する。
    // 機器の状態が揺れているときに、通知が大量に並ばないようにするため。
    function canAlert(ip, type) {
        const now = Date.now();
        if (!alertCooldowns[ip]) alertCooldowns[ip] = {};
        const last = alertCooldowns[ip][type] || 0;
        if (now - last < TOAST_COOLDOWN_MS) return false;
        alertCooldowns[ip][type] = now;
        return true;
    }

    const deviceGrid = document.getElementById('device-grid');
    const manageDeviceList = document.getElementById('manage-device-list');
    const deviceForm = document.getElementById('device-form');
    
    const devIpInput = document.getElementById('dev-ip');
    const devNameInput = document.getElementById('dev-name');
    const devCommInput = document.getElementById('dev-comm');
    const devGroupInput = document.getElementById('dev-group');
    const devGroupSelect = document.getElementById('dev-group-select');
    const devGroupNew = document.getElementById('dev-group-new');
    const devEnabledInput = document.getElementById('dev-enabled');
    const editOldIpInput = document.getElementById('edit-old-ip');
    const submitDeviceBtn = document.getElementById('submit-device-btn');

    // ---- Group Dropdown: populate from existing devices & sync hidden input ----
    function populateGroupDropdown(selectedValue) {
        if (!devGroupSelect) return;
        // Collect unique group names from registered devices
        const existingGroups = [...new Set(
            devices.filter(d => d.group && d.group.trim()).map(d => d.group.trim())
        )].sort();
        // Rebuild options: keep the static placeholders, inject groups in between
        devGroupSelect.innerHTML = '';
        const blankOpt = document.createElement('option');
        blankOpt.value = '';
        blankOpt.textContent = '— グループなし —';
        devGroupSelect.appendChild(blankOpt);
        existingGroups.forEach(g => {
            const opt = document.createElement('option');
            opt.value = g;
            opt.textContent = g;
            devGroupSelect.appendChild(opt);
        });
        const newOpt = document.createElement('option');
        newOpt.value = '__new__';
        newOpt.textContent = '＋ 新しいグループを追加';
        devGroupSelect.appendChild(newOpt);
        // Restore previously selected value if it exists in the list
        if (selectedValue !== undefined && selectedValue !== null) {
            devGroupSelect.value = selectedValue;
            // If the value isn't in the list (e.g. a newly created group), fall back to blank
            if (devGroupSelect.value !== selectedValue) devGroupSelect.value = '';
        }
        // Sync hidden input
        if (devGroupInput) {
            const v = devGroupSelect.value;
            devGroupInput.value = (v === '__new__') ? (devGroupNew ? devGroupNew.value.trim() : '') : v;
        }
    }

    // Group select change handler
    if (devGroupSelect) {
        // グループの選択: 実際に保存するのは devGroupInput の値。「新規」を選んだときだけ入力欄を出す
        devGroupSelect.addEventListener('change', () => {
            const v = devGroupSelect.value;
            if (v === '__new__') {
                if (devGroupNew) { devGroupNew.classList.remove('hidden'); devGroupNew.focus(); }
                if (devGroupInput) devGroupInput.value = '';
            } else {
                if (devGroupNew) devGroupNew.classList.add('hidden');
                if (devGroupInput) devGroupInput.value = v;
            }
        });
    }
    // Keep hidden input in sync as user types a new group name
    if (devGroupNew) {
        // 新しいグループ名の入力を、保存用の devGroupInput にそのまま写す
        devGroupNew.addEventListener('input', () => {
            if (devGroupInput && devGroupSelect && devGroupSelect.value === '__new__') {
                devGroupInput.value = devGroupNew.value.trim();
            }
        });
    }

    // ---- Remote Management Form Controls (Milestone 2) ----
    const devRemoteEnabled = document.getElementById('dev-remote-enabled');
    const devRemoteCollapsible = document.getElementById('remote-settings-collapsible');
    const devRemoteProtocol = document.getElementById('dev-remote-protocol');
    const devRemoteHost = document.getElementById('dev-remote-host');
    const devRemotePort = document.getElementById('dev-remote-port');
    const devRemoteAuthType = document.getElementById('dev-remote-auth-type');
    const devRemoteUser = document.getElementById('dev-remote-user');
    const devRemotePass = document.getElementById('dev-remote-pass');
    const devRemoteKeyPath = document.getElementById('dev-remote-key-path');
    const devRemoteRebootCmd = document.getElementById('dev-remote-reboot-cmd');
    const devRemoteCommandsList = document.getElementById('dev-remote-commands-list');
    const devCmdNameInput = document.getElementById('dev-cmd-name-input');
    const devCmdDescInput = document.getElementById('dev-cmd-desc-input');
    const devCmdStringInput = document.getElementById('dev-cmd-string-input');
    const btnAddRemoteCmd = document.getElementById('btn-add-remote-cmd');

    let currentFormRemoteCommands = [];

    // 機器の登録画面で、登録済みのカスタムコマンドの一覧を描き直す。
    function renderFormRemoteCommands() {
        if (!devRemoteCommandsList) return;
        devRemoteCommandsList.innerHTML = '';
        if (!currentFormRemoteCommands || currentFormRemoteCommands.length === 0) {
            devRemoteCommandsList.innerHTML = '<div style="color:var(--text-muted); font-size:0.8rem; padding:4px 0;">登録されたカスタムコマンドはありません。</div>';
            return;
        }
        currentFormRemoteCommands.forEach((cmd, idx) => {
            const item = document.createElement('div');
            item.className = 'remote-cmd-item';
            item.innerHTML = `
                <div style="overflow:hidden; flex:1;">
                    <div><strong>${escapeHTML(cmd.name || 'コマンド')}</strong> ${cmd.description ? `<span style="color:var(--text-muted); font-size:0.78rem;">(${escapeHTML(cmd.description)})</span>` : ''}</div>
                    <code>${escapeHTML(cmd.command || '')}</code>
                </div>
                <button type="button" class="btn secondary-btn small danger-text" data-idx="${idx}" style="padding:2px 6px; font-size:0.8rem;" title="コマンドを削除">🗑</button>
            `;
            // 登録コマンドを 1 件消して表示を作り直す。サーバーへ送るのは、機器を保存したとき
            item.querySelector('button').addEventListener('click', (e) => {
                e.preventDefault();
                currentFormRemoteCommands.splice(idx, 1);
                renderFormRemoteCommands();
            });
            devRemoteCommandsList.appendChild(item);
        });
    }

    // 選んだ接続方式と認証方式に合わせて、必要な入力欄だけを表示する。
    // ポートは初期値のままのときだけ方式に合わせて変える (利用者が入れた番号を上書きしないため)。
    function updateRemoteFormVisibility() {
        const proto = devRemoteProtocol ? devRemoteProtocol.value : 'ssh';
        const auth = devRemoteAuthType ? devRemoteAuthType.value : 'password';

        // Auto-update port if port matches default or is empty
        if (devRemotePort) {
            const currentPort = parseInt(devRemotePort.value, 10);
            if (!currentPort || currentPort === 22 || currentPort === 5985) {
                devRemotePort.value = (proto === 'winrm') ? 5985 : (proto === 'ssh' ? 22 : '');
            }
        }

        // Toggle auth input groups
        const keyGroup = document.getElementById('remote-key-path-group');
        const passGroup = document.getElementById('remote-pass-group');
        const userGroup = document.getElementById('remote-user-group');

        if (keyGroup) keyGroup.classList.toggle('hidden', auth !== 'key');
        if (passGroup) passGroup.classList.toggle('hidden', auth === 'none' || auth === 'windows_current');
        if (userGroup) userGroup.classList.toggle('hidden', auth === 'windows_current');
    }

    if (devRemoteEnabled) {
        // リモート管理を有効にしたときだけ、詳しい設定の欄を出す
        devRemoteEnabled.addEventListener('change', () => {
            if (devRemoteCollapsible) {
                devRemoteCollapsible.classList.toggle('hidden', !devRemoteEnabled.checked);
            }
        });
    }
    if (devRemoteProtocol) {
        devRemoteProtocol.addEventListener('change', updateRemoteFormVisibility);
    }
    if (devRemoteAuthType) {
        devRemoteAuthType.addEventListener('change', updateRemoteFormVisibility);
    }

    if (btnAddRemoteCmd) {
        // 登録コマンドをフォームの一覧に足す。id は一覧の中で区別するために、時刻と乱数で作る。サーバーへ送るのは機器を保存したとき
        btnAddRemoteCmd.addEventListener('click', () => {
            const name = devCmdNameInput ? devCmdNameInput.value.trim() : '';
            const cmdStr = devCmdStringInput ? devCmdStringInput.value.trim() : '';
            const desc = devCmdDescInput ? devCmdDescInput.value.trim() : '';
            if (!cmdStr) {
                alert('実行コマンドを入力してください。');
                return;
            }
            const newCmd = {
                id: 'cmd-' + Date.now() + '-' + Math.random().toString(36).substr(2, 4),
                name: name || cmdStr,
                command: cmdStr,
                description: desc
            };
            currentFormRemoteCommands.push(newCmd);
            if (devCmdNameInput) devCmdNameInput.value = '';
            if (devCmdStringInput) devCmdStringInput.value = '';
            if (devCmdDescInput) devCmdDescInput.value = '';
            renderFormRemoteCommands();
        });
    }

    // SNMP の入力欄に機器の値を入れる (device が null なら新規登録用に初期値へ戻す)
    // ※ 保存済みのパスワードは画面に出さない。空欄のまま保存すると、今のパスワードをそのまま使い続ける
    function fillSnmpFields(device) {
        const setVal = (id, val) => { const el = document.getElementById(id); if (el) el.value = val; };
        // 選択肢に合わせて値を選ぶ。大文字小文字の違いは吸収し、選択肢にない値 (ファイルから取り込んだ AES256 など) は選択肢に加える
        // (選べないと空欄になって「なし」として保存され、保存済みのパスワードまで消えてしまうため)
        const setSelect = (id, val) => {
            const el = document.getElementById(id);
            if (!el) return;
            let opt = [...el.options].find(o => o.value.toLowerCase() === String(val).toLowerCase());
            if (!opt) {
                opt = new Option(val, val);
                el.add(opt);
            }
            el.value = opt.value;
        };
        setSelect('dev-snmp-version', (device && device.snmpVersion) || 'v2c');
        setVal('dev-snmp-user', (device && device.snmpUser) || '');
        setSelect('dev-snmp-auth-proto', (device && device.snmpAuthProto) || 'none');
        setSelect('dev-snmp-priv-proto', (device && device.snmpPrivProto) || 'none');
        setVal('dev-snmp-auth-pass', '');
        setVal('dev-snmp-priv-pass', '');
        const authPassEl = document.getElementById('dev-snmp-auth-pass');
        if (authPassEl) authPassEl.placeholder = (device && device.snmpAuthPass) ? '保存済み（変更するときだけ入力）' : 'authpassphrase';
        const privPassEl = document.getElementById('dev-snmp-priv-pass');
        if (privPassEl) privPassEl.placeholder = (device && device.snmpPrivPass) ? '保存済み（変更するときだけ入力）' : 'privpassphrase';
        const fieldsEl = document.getElementById('snmpv3-fields');
        if (fieldsEl) fieldsEl.classList.toggle('hidden', String((device && device.snmpVersion) || 'v2c').toLowerCase() !== 'v3');
        const privGroupEl = document.getElementById('snmpv3-priv-pass-group');
        if (privGroupEl) privGroupEl.style.display = String((device && device.snmpPrivProto) || 'none').toLowerCase() === 'none' ? 'none' : 'block';

        // OBR の無線接続状況の確認
        const obrEnabledEl = document.getElementById('dev-obr-enabled');
        if (obrEnabledEl) obrEnabledEl.checked = !!(device && device.obrEnabled);
        const obrPassEl = document.getElementById('dev-obr-password');
        if (obrPassEl) {
            obrPassEl.value = '';
            obrPassEl.placeholder = (device && device.obrPassword) ? '保存済み（変更するときだけ入力）' : '管理者パスワード';
        }
        const obrGroupEl = document.getElementById('dev-obr-group');
        if (obrGroupEl) obrGroupEl.classList.toggle('hidden', !(device && device.obrEnabled));
    }

    // 入力欄から、保存する SNMP の設定を作る
    function readSnmpFields() {
        const val = (id) => { const el = document.getElementById(id); return el ? el.value.trim() : ''; };
        const authProto = val('dev-snmp-auth-proto') || 'none';
        const privProto = val('dev-snmp-priv-proto') || 'none';
        const fields = {
            snmpVersion: val('dev-snmp-version') || 'v2c',
            snmpUser: val('dev-snmp-user'),
            snmpAuthProto: authProto,
            snmpPrivProto: privProto
        };
        // パスワードは入力されたときだけ送る (送らなければサーバー側で今の値を保つ)。「なし」にしたら消す
        const authPass = document.getElementById('dev-snmp-auth-pass');
        const privPass = document.getElementById('dev-snmp-priv-pass');
        if (authProto === 'none') fields.snmpAuthPass = '';
        else if (authPass && authPass.value) fields.snmpAuthPass = authPass.value;
        if (privProto === 'none') fields.snmpPrivPass = '';
        else if (privPass && privPass.value) fields.snmpPrivPass = privPass.value;

        const obrEnabledEl = document.getElementById('dev-obr-enabled');
        if (obrEnabledEl) fields.obrEnabled = obrEnabledEl.checked;
        const obrPassEl = document.getElementById('dev-obr-password');
        if (obrPassEl && obrPassEl.value) fields.obrPassword = obrPassEl.value;
        return fields;
}

    // 「親機器のポート」の選択肢を作り直す。
    // 目的: 構成図の線に出す通信量を、親機器 (スイッチなど) の「この機器がつながっているポート」の値にするため、
    //       自動で見つからないときや違うときに、利用者がポートを選べるようにする。
    // 入力: parentIp = 親機器の IP (空なら選択肢は「自動」だけ)、childIp = 編集中の機器の IP (新規なら空)、
    //       selected = 保存済みの手動のポート番号 (ifIndex。空なら「自動」)
    // 結果: #dev-uplink-port の選択肢を「自動」+ 親のポートの一覧にし、selected を選んだ状態にする。
    //       ポートの一覧は /api/device/ports から読む (サーバーが監視の中で集めた値で、機器へは問い合わせない)。
    // 注意: 親が SNMP に対応していない、または起動直後でまだ値がないときは一覧が空になる。
    //       その場合も保存済みのポートは消えないよう、「ポート <番号>」として選択肢に残す。
    //       画面を開くたびに古い問い合わせの結果が後から届いて上書きしないよう、最後の問い合わせだけを反映する。
    let uplinkPortRequestSeq = 0;
    async function loadUplinkPortOptions(parentIp, childIp, selected) {
        const sel = document.getElementById('dev-uplink-port');
        const hint = document.getElementById('dev-uplink-port-hint');
        if (!sel) return;
        const seq = ++uplinkPortRequestSeq;
        const autoOption = new Option('自動 (親機器の MAC アドレス表から探す)', '');
        sel.innerHTML = '';
        sel.add(autoOption);
        sel.disabled = !parentIp || isHubId(parentIp);
        if (selected) sel.add(new Option(`ポート ${selected}`, selected));
        sel.value = selected || '';
        if (!parentIp) {
            if (hint) hint.textContent = '※ 親機器を選ぶと、親機器のポートを選べます';
            return;
        }
        // 親が IP のないハブのときは、ハブに SNMP が無いのでポートを選べない。線にはこの機器自身の通信量を出す
        // (保存済みの手動のポートは消さずに残す。親をスイッチに戻したときに使えるように)
        if (isHubId(parentIp)) {
            if (hint) hint.textContent = '※ 親が IP のないハブのときは、ポートは選べません。構成図の線には、この機器自身の通信量を表示します';
            return;
        }
        try {
            const url = `/api/device/ports?ip=${encodeURIComponent(parentIp)}${childIp ? `&child=${encodeURIComponent(childIp)}` : ''}`;
            const res = await fetch(url);
            if (!res.ok || seq !== uplinkPortRequestSeq) return;
            const json = await res.json();
            if (seq !== uplinkPortRequestSeq) return;
            const ports = Array.isArray(json.ports) ? json.ports : [];
            const nameOf = (idx) => { const p = ports.find(x => String(x.index) === String(idx)); return p ? p.name : `ポート ${idx}`; };
            // 「自動」の選択肢に、いま自動で見つかっているポートを添える (どのポートが使われているか利用者が確かめられるように)
            autoOption.text = json.autoPort
                ? `自動 (いまは ${nameOf(json.autoPort)})`
                : '自動 (親機器の MAC アドレス表から探す・まだ見つかっていません)';
            sel.innerHTML = '';
            sel.add(autoOption);
            ports.forEach(p => {
                const rate = formatTrafficRate(p.tx) !== null ? ` — ↑${formatTrafficRate(p.tx)} / ↓${formatTrafficRate(p.rx)}` : '';
                sel.add(new Option(`${p.name}${rate}`, String(p.index)));
            });
            if (selected && !ports.some(p => String(p.index) === String(selected))) sel.add(new Option(`ポート ${selected}`, selected));
            sel.value = selected || '';
            if (hint) hint.textContent = ports.length > 0
                ? '※ この機器がつながっている親のポートの通信量を、構成図の線に表示します。自動で見つからないときや違うときは、ポートを選んでください'
                : '※ 親機器のポートの一覧がまだありません。親機器が SNMP に対応しているか確認してください (起動直後は 30 秒ほどかかります)';
        } catch (e) {
            console.error('Failed to load parent ports:', e);
        }
    }

    // 機器の登録・編集の画面を開く。device を渡すと編集で、渡さないと新規登録になる。
    function openDeviceModal(device = null) {
        if (!device) fillSnmpFields(null);
        if (device) {
            // Edit mode: populate existing device info
            if (editOldIpInput) editOldIpInput.value = device.ip;
            if (devIpInput) {
                devIpInput.value = device.ip;
                devIpInput.placeholder = '192.168.1.1';
            }
            if (devNameInput) devNameInput.value = (device.name && device.name !== device.ip) ? device.name : '';
            if (devGroupInput) devGroupInput.value = device.group || '';
            populateGroupDropdown(device.group || '');
            if (devGroupNew) devGroupNew.classList.add('hidden');
            if (devCommInput) devCommInput.value = device.community || 'public';
            if (devEnabledInput) devEnabledInput.checked = device.enabled !== false;
            if (submitDeviceBtn) submitDeviceBtn.textContent = '機器情報を更新';

            const devWebEl = document.getElementById('dev-web-url');
            const devCheckTypeEl = document.getElementById('dev-check-type');
            const devPortEl = document.getElementById('dev-port');
            const devPortGroup = document.getElementById('dev-tcp-port-group');
            if (devWebEl) devWebEl.value = device.webUrl || '';
            if (devCheckTypeEl) {
                devCheckTypeEl.value = device.checkType || 'icmp';
                if (devPortGroup) {
                    devPortGroup.classList.toggle('hidden', devCheckTypeEl.value !== 'tcp');
                }
            }
            if (devPortEl) devPortEl.value = device.port || 80;
            fillSnmpFields(device);

            // 【親機器 2 つの欄に、今の親を入れる】
            // 目的: 保存したときに、今の親 (2 つまで) がそのまま送られるようにする。
            // 1. populateConnectionsDropdown で、選択肢を今の機器とハブの一覧から作り直す (自分自身は選べなくする)
            // 2. keepParentOption で、今の親が一時停止中の機器のときは「— 一時停止中」の選択肢を足す
            //    (選択肢は監視中の機器だけなので、足さないと「なし」になり、保存で親とのつながりが消える)
            // 3. 1 つ目・2 つ目の欄に、それぞれ 1 本目・2 本目の親を選ぶ
            // 変更するときの注意: 2 つ目の欄 (dev-connected-to-2) を消すと、保存で 2 本目の親が消える。
            //   構成図の機器設定のパネル (openTopologyEditPanel) も同じ作りなので、直すときは両方を見ること
            if (typeof populateConnectionsDropdown === 'function') {
                populateConnectionsDropdown(device.ip);
            }
            const parents = device.connectedTo ? device.connectedTo.split(',').map(p => p.trim()).filter(p => p) : [];
            const devConn1 = document.getElementById('dev-parent-ip');
            const devConn2 = devConnectedTo2;
            if (devConn1) {
                keepParentOption(devConn1, parents[0] || '', devices);
                devConn1.value = parents[0] || '';
            }
            if (devConn2) {
                keepParentOption(devConn2, parents[1] || '', devices);
                devConn2.value = parents[1] || '';
            }
            loadUplinkPortOptions(parents[0] || '', device.ip, device.uplinkPort || '');

            const imgTypeEl = typeof devImageType !== 'undefined' ? devImageType : document.getElementById('dev-image-type');
            const imgUploadCont = typeof devImageUploadContainer !== 'undefined' ? devImageUploadContainer : document.getElementById('dev-image-upload-container');
            const imgUrlEl = typeof devImageUrl !== 'undefined' ? devImageUrl : document.getElementById('dev-image-url');

            // アップロード欄は最初 class="hidden" なので、setElementShown で出し入れする (style.display では出てこない)
            if (imgTypeEl && device.image) {
                if (typeof PREDEFINED_ICONS !== 'undefined' && PREDEFINED_ICONS[device.image]) {
                    imgTypeEl.value = device.image;
                    setElementShown(imgUploadCont, false);
                } else {
                    imgTypeEl.value = 'upload';
                    setElementShown(imgUploadCont, true);
                    if (imgUrlEl) imgUrlEl.value = device.image;
                }
            } else if (imgTypeEl) {
                imgTypeEl.value = '';
                setElementShown(imgUploadCont, false);
                if (imgUrlEl) imgUrlEl.value = '';
            }

            // Remote settings populate
            if (devRemoteEnabled) {
                devRemoteEnabled.checked = !!(device.remote && device.remote.enabled);
            }
            if (devRemoteCollapsible) {
                devRemoteCollapsible.classList.toggle('hidden', !(device.remote && device.remote.enabled));
            }
            if (device.remote) {
                if (devRemoteProtocol) devRemoteProtocol.value = device.remote.protocol || 'ssh';
                if (devRemoteHost) devRemoteHost.value = device.remote.host || '';
                if (devRemotePort) devRemotePort.value = device.remote.port || (device.remote.protocol === 'winrm' ? 5985 : 22);
                if (devRemoteAuthType) devRemoteAuthType.value = device.remote.authType || 'password';
                if (devRemoteUser) devRemoteUser.value = device.remote.user || '';
                if (devRemotePass) devRemotePass.value = '';
                if (devRemoteKeyPath) devRemoteKeyPath.value = device.remote.keyPath || '';
                if (devRemoteRebootCmd) devRemoteRebootCmd.value = device.remote.rebootCommand || '';
                currentFormRemoteCommands = Array.isArray(device.remote.commands) ? JSON.parse(JSON.stringify(device.remote.commands)) : [];
            } else {
                if (devRemoteProtocol) devRemoteProtocol.value = 'ssh';
                if (devRemoteHost) devRemoteHost.value = '';
                if (devRemotePort) devRemotePort.value = 22;
                if (devRemoteAuthType) devRemoteAuthType.value = 'password';
                if (devRemoteUser) devRemoteUser.value = '';
                if (devRemotePass) devRemotePass.value = '';
                if (devRemoteKeyPath) devRemoteKeyPath.value = '';
                if (devRemoteRebootCmd) devRemoteRebootCmd.value = '';
                currentFormRemoteCommands = [];
            }
            updateRemoteFormVisibility();
            renderFormRemoteCommands();
        } else {
            // New device / reset mode
            if (editOldIpInput) editOldIpInput.value = '';
            if (devIpInput) {
                devIpInput.value = '';
                devIpInput.placeholder = '例: 192.168.1.1 または 192.168.1.1, コアルーター';
            }
            if (devNameInput) devNameInput.value = '';
            if (devGroupInput) devGroupInput.value = '';
            populateGroupDropdown('');
            if (devGroupNew) devGroupNew.classList.add('hidden');
            if (devCommInput) devCommInput.value = 'public';
            if (devEnabledInput) devEnabledInput.checked = true;
            if (submitDeviceBtn) submitDeviceBtn.textContent = '機器を保存';

            const devWebEl = document.getElementById('dev-web-url');
            const devCheckTypeEl = document.getElementById('dev-check-type');
            const devPortEl = document.getElementById('dev-port');
            const devPortGroup = document.getElementById('dev-tcp-port-group');
            if (devWebEl) devWebEl.value = '';
            if (devCheckTypeEl) devCheckTypeEl.value = 'icmp';
            if (devPortGroup) devPortGroup.classList.add('hidden');
            if (devPortEl) devPortEl.value = 80;
            // 新しい機器は親なしから始める。前に編集した機器の親が残っていると、それを親にして登録してしまうため
            const devConn1New = document.getElementById('dev-parent-ip');
            if (devConn1New) devConn1New.value = '';
            if (devConnectedTo2) devConnectedTo2.value = '';
            loadUplinkPortOptions('', '', '');

            const imgTypeEl = typeof devImageType !== 'undefined' ? devImageType : document.getElementById('dev-image-type');
            const imgUploadCont = typeof devImageUploadContainer !== 'undefined' ? devImageUploadContainer : document.getElementById('dev-image-upload-container');
            const imgUrlEl = typeof devImageUrl !== 'undefined' ? devImageUrl : document.getElementById('dev-image-url');
            if (imgTypeEl) {
                imgTypeEl.value = '';
                setElementShown(imgUploadCont, false);
                if (imgUrlEl) imgUrlEl.value = '';
            }

            if (devRemoteEnabled) devRemoteEnabled.checked = false;
            if (devRemoteCollapsible) devRemoteCollapsible.classList.add('hidden');
            if (devRemoteProtocol) devRemoteProtocol.value = 'ssh';
            if (devRemoteHost) devRemoteHost.value = '';
            if (devRemotePort) devRemotePort.value = 22;
            if (devRemoteAuthType) devRemoteAuthType.value = 'password';
            if (devRemoteUser) devRemoteUser.value = '';
            if (devRemotePass) devRemotePass.value = '';
            if (devRemoteKeyPath) devRemoteKeyPath.value = '';
            if (devRemoteRebootCmd) devRemoteRebootCmd.value = '';
            currentFormRemoteCommands = [];
            updateRemoteFormVisibility();
            renderFormRemoteCommands();
        }
    }
    window.openDeviceModal = openDeviceModal;

    const threshLatencyEl = document.getElementById('thresh-latency');
    const threshBandwidthEl = document.getElementById('thresh-bandwidth');
    const threshLatencyHint = document.getElementById('thresh-latency-hint');
// ---- Latency threshold: keyboard input support ----
    if (threshLatencyEl) {
        // Show hint when focused
        threshLatencyEl.addEventListener('focus', () => {
            if (threshLatencyHint) threshLatencyHint.style.display = 'block';
            threshLatencyEl.style.borderColor = 'var(--primary)';
            threshLatencyEl.style.boxShadow = '0 0 0 2px rgba(59,130,246,0.25)';
        });

        // Hide hint and confirm on blur
        threshLatencyEl.addEventListener('blur', () => {
            if (threshLatencyHint) threshLatencyHint.style.display = 'none';
            threshLatencyEl.style.borderColor = '';
            threshLatencyEl.style.boxShadow = '';
            applyLatencyThreshold();
        });

        // Confirm on Enter key
        threshLatencyEl.addEventListener('keydown', (e) => {
            if (e.key === 'Enter') {
                e.preventDefault();
                threshLatencyEl.blur();
            }
        });
    }

    // ── Global System Config State ──────────────────────────────────────────
    let systemConfig = {
        pollInterval: 1000,
        pingDataSize: 1,
        loggingEnabled: true,
        highFreqTargetIps: '',
        outageThresh1Ms: 600,
        outageThresh2Ms: 5000,
        latencyThreshMs: 100,
        logRetentionDays: 30,
        webhookUrl: '',
        webhookEnabled: false,
        webhookOfflineOnly: true,
        soundEnabled: true,
        soundVolume: 0.5,
        bwThreshMbps: 10,
        enableParentSuppression: true,
        autoShutdownOnDisconnect: false,   // 画面を閉じたら監視も終わるか (標準は、閉じても続ける)
        autoShutdownEnvName: ''            // その動きを決めている環境変数の名前 (なければ空)
    };

    // ── Web Audio API Alert Engine ──────────────────────────────────────────
    let audioCtx = null;
    // 警告音を鳴らす部品を返す。ブラウザは操作の前の音を止めることがあるので、止まっていれば再開する。
    function getAudioContext() {
        if (!audioCtx) {
            audioCtx = new (window.AudioContext || window.webkitAudioContext)();
        }
        if (audioCtx && audioCtx.state === 'suspended') {
            audioCtx.resume();
        }
        return audioCtx;
    }

    // ── 10分間アラート一時消音 (Mute) 制御 ──────────────────────────────────────
    let muteUntilTimestamp = 0;
    let muteTimerInterval = null;

    // 今、警告音を消している時間の中かどうかを返す。
    function isAlertMuted() {
        return Date.now() < muteUntilTimestamp;
    }

    // 消音ボタンの表示を、残り時間に合わせて更新する。
    function updateMuteButtonUI() {
        const btn = document.getElementById('btn-mute-alert');
        const icon = document.getElementById('mute-icon');
        const text = document.getElementById('mute-text');
        if (!btn || !icon || !text) return;

        if (isAlertMuted()) {
            btn.classList.add('btn-mute-active');
            const remainingSec = Math.max(0, Math.ceil((muteUntilTimestamp - Date.now()) / 1000));
            const m = Math.floor(remainingSec / 60);
            const s = remainingSec % 60;
            const timeStr = `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
            icon.textContent = '🔇';
            text.textContent = `消音中 (${timeStr})`;
            btn.title = `現在アラート音を消音しています。クリックで即時解除 (${timeStr})`;
        } else {
            btn.classList.remove('btn-mute-active');
            icon.textContent = '🔊';
            text.textContent = '消音 (10分)';
            btn.title = 'クリックすると10分間アラート警告音を一時消音します';
            if (muteTimerInterval) {
                clearInterval(muteTimerInterval);
                muteTimerInterval = null;
            }
        }
    }

    // 警告音の消音の開始と解除を切り替える。監視や画面の通知は止めない。
    function toggleMuteAlert() {
        if (isAlertMuted()) {
            muteUntilTimestamp = 0;
            if (muteTimerInterval) { clearInterval(muteTimerInterval); muteTimerInterval = null; }
            updateMuteButtonUI();
            showToast('info', '🔊 音声通知再開', 'アラート警告音の消音を解除しました。', 3000);
        } else {
            muteUntilTimestamp = Date.now() + 10 * 60 * 1000; // 10分
            updateMuteButtonUI();
            if (muteTimerInterval) clearInterval(muteTimerInterval);
            // 消音中は 1 秒ごとにボタンの表示を更新し、消音時間が終わったら知らせる
            muteTimerInterval = setInterval(() => {
                if (!isAlertMuted()) {
                    updateMuteButtonUI();
                    showToast('info', '🔊 消音時間終了', 'アラート警告音の消音期間が終了しました。通常モードに復帰します。', 3000);
                } else {
                    updateMuteButtonUI();
                }
            }, 1000);
            showToast('warning', '🔇 10分間消音', 'アラート警告音を10分間一時消音しました。画面の通知表示は継続します。', 4000);
        }
    }

    const btnMuteAlert = document.getElementById('btn-mute-alert');
    if (btnMuteAlert) {
        btnMuteAlert.addEventListener('click', toggleMuteAlert);
    }

    // 警告音を鳴らす。音声ファイルは使わず、ブラウザの機能で音を作っている。設定で切ってあるときと消音中は鳴らさない。
    // testVolume (0〜1) を渡すと試聴になり、設定や消音に関係なく、その音量で鳴らす
    function playAlertSound(type = 'error', testVolume = null) {
        const isTest = (testVolume !== null);
        if (!isTest && (!systemConfig.soundEnabled || isAlertMuted())) return;
        try {
            const ctx = getAudioContext();
            if (!ctx) return;
            const now = ctx.currentTime;
            const gain = ctx.createGain();
            const vol = isTest ? testVolume : ((typeof systemConfig.soundVolume === 'number') ? systemConfig.soundVolume : 0.5);
            gain.gain.setValueAtTime(vol * 0.35, now);
            gain.connect(ctx.destination);

            if (type === 'error') {
                // High-low-high urgent beep
                const osc = ctx.createOscillator();
                osc.type = 'sawtooth';
                osc.frequency.setValueAtTime(880, now);
                osc.frequency.setValueAtTime(440, now + 0.1);
                osc.frequency.setValueAtTime(880, now + 0.2);
                osc.connect(gain);
                osc.start(now);
                gain.gain.exponentialRampToValueAtTime(0.001, now + 0.35);
                osc.stop(now + 0.35);
            } else {
                // Gentle dual chime
                const osc = ctx.createOscillator();
                osc.type = 'sine';
                osc.frequency.setValueAtTime(587.33, now);
                osc.frequency.setValueAtTime(880, now + 0.12);
                osc.connect(gain);
                osc.start(now);
                gain.gain.exponentialRampToValueAtTime(0.001, now + 0.28);
                osc.stop(now + 0.28);
            }
        } catch (e) {
            console.warn('Web Audio error:', e);
        }
    }

    // Sound Test Button
    const btnTestSound = document.getElementById('btn-test-sound');
    if (btnTestSound) {
        // 試聴: つまみの音量で警告音を鳴らす。設定は変えない
        // (以前は、このページが持つ音量と ON/OFF を書き換えていたので、キャンセルしても音が鳴る設定に変わっていた)
        btnTestSound.addEventListener('click', () => {
            playAlertSound('error', Number(document.getElementById('modal-sound-volume').value));
        });
    }

    const modalSoundVol = document.getElementById('modal-sound-volume');
    const modalSoundVolLabel = document.getElementById('modal-sound-vol-label');
    if (modalSoundVol && modalSoundVolLabel) {
        // 音量のつまみに合わせて「○%」の表示を更新する
        modalSoundVol.addEventListener('input', () => {
            modalSoundVolLabel.textContent = `${Math.round(modalSoundVol.value * 100)}%`;
        });
    }

    // ── 障害機器の最上部自動ピン留め・ソート制御 ──────────────────────────────
    let isSortFailuresActive = localStorage.getItem('sortFailuresActive') === 'true';

    // 「障害優先表示」ボタンの表示を、今の状態に合わせる。
    function updateSortFailuresButtonUI() {
        const btn = document.getElementById('btn-toggle-sort-failures');
        const text = document.getElementById('sort-failures-text');
        if (!btn || !text) return;

        if (isSortFailuresActive) {
            btn.classList.add('btn-sort-active');
            text.textContent = '障害優先表示: ON';
            btn.title = '障害（赤）や警告（黄）の機器を最上部に固定しています。クリックで通常順に戻します';
        } else {
            btn.classList.remove('btn-sort-active');
            text.textContent = '障害優先表示: OFF';
            btn.title = 'クリックすると障害（赤）や警告（黄）の機器をリスト最上部に自動固定します';
        }
    }

    // 「障害優先表示」の設定に合わせて、障害や警告の機器のカードを一覧の上に並べる。
    function applyFailureSort() {
        if (!devices || devices.length === 0) return;
        devices.forEach(d => {
            const safeIpId = d.ip.replace(/\./g, '-');
            const cardEl = document.getElementById(`card-${safeIpId}`);
            if (!cardEl) return;

            if (!isSortFailuresActive) {
                cardEl.style.order = '';
                return;
            }

            const data = topologyLastValidStatus[d.ip];
            const isPausedState = (d.enabled === false);

            if (isPausedState) {
                cardEl.style.order = '90';
            } else if (data && (data.status === 'Failed' || data.status === 'Error' || data.status === 'Offline')) {
                cardEl.style.order = '10'; // 最優先（最上部）
            } else if (data && data.status === 'Warning') {
                cardEl.style.order = '20'; // 警告（2番目）
            } else if (data && (data.status === 'Success' || data.status === 'Online')) {
                cardEl.style.order = '50'; // 正常
            } else {
                cardEl.style.order = '60'; // 不明・待機中
            }
        });
    }

    // 「障害優先表示」を切り替える。次回も同じ表示になるよう、ブラウザに記憶する。
    function toggleSortFailures() {
        isSortFailuresActive = !isSortFailuresActive;
        localStorage.setItem('sortFailuresActive', isSortFailuresActive ? 'true' : 'false');
        updateSortFailuresButtonUI();
        applyFailureSort();
        showToast('info', isSortFailuresActive ? '📌 障害優先表示: ON' : '📌 障害優先表示: OFF', 
            isSortFailuresActive ? '障害・警告が発生している機器をリスト最上部に固定表示します。' : '通常のグループ登録順で表示します。', 3000);
    }

    const btnToggleSortFailures = document.getElementById('btn-toggle-sort-failures');
    if (btnToggleSortFailures) {
        btnToggleSortFailures.addEventListener('click', toggleSortFailures);
    }

    // ── 監視終了＆報告書オープン制御 ──────────────────────────────────────────
    const btnShutdownSession = document.getElementById('btn-shutdown-session');
    const shutdownModal = document.getElementById('shutdown-confirm-modal');
    const closeShutdownBtn = document.getElementById('close-shutdown-modal-btn');
    const cancelShutdownBtn = document.getElementById('cancel-shutdown-btn');
    const confirmShutdownBtn = document.getElementById('confirm-shutdown-btn');
    const shutdownCompleteOverlay = document.getElementById('shutdown-complete-overlay');

    if (btnShutdownSession && shutdownModal) {
        // 「監視終了」: すぐには止めず、確認の画面を出す
        btnShutdownSession.addEventListener('click', () => {
            shutdownModal.style.display = 'flex';
        });
    }

    // サーバーの終了の確認画面を閉じる。
    function closeShutdownConfirmModal() {
        if (shutdownModal) shutdownModal.style.display = 'none';
    }

    if (closeShutdownBtn) closeShutdownBtn.addEventListener('click', closeShutdownConfirmModal);
    if (cancelShutdownBtn) cancelShutdownBtn.addEventListener('click', closeShutdownConfirmModal);

    // 終了の画面に出す文を決める。
    // 入力: reportReady = 報告書を受け取れたか、reportOpened = 別のタブに表示できたか、
    //       stopAccepted = サーバーが終了を受け付けたか、sessionName = 今回の記録のフォルダ名 (わからなければ '')
    // 結果: { icon, title, lines (1 行ずつの文) }
    // 画面には textContent で入れるので、escapeHTML は要らない。テストは tests/app-functions.check.js
    function describeShutdownResult({ reportReady, reportOpened, stopAccepted, sessionName }) {
        const folder = sessionName ? `Reports\\${sessionName}` : 'Reports フォルダーの中の、今回の日時のフォルダー';
        const lines = [];
        if (!stopAccepted) {
            lines.push('サーバーから終了の返事がありませんでした。黒い画面が残っているときは、その画面で [Enter] キーを押して終了してください。');
        }
        if (reportReady && reportOpened) lines.push('点検報告書を別のタブで開きました。');
        else if (reportReady) lines.push('点検報告書の別タブが、ブラウザーの設定で開けませんでした。下の「点検報告書を再確認」を押してください。');
        else lines.push('点検報告書を画面に表示できませんでした。下の場所に保存されるファイルを開いてください。');
        lines.push(`計測ログと点検報告書 (report.html) の保存先: ${folder}`);
        if (stopAccepted) {
            lines.push(reportReady
                ? 'このタブを閉じると、開いた報告書の再読み込みはできなくなります（保存されたファイルは、いつでも開けます）。'
                : 'このブラウザタブは閉じていただいて問題ありません。');
        }
        return {
            icon: stopAccepted ? '✔' : '⚠',
            title: stopAccepted ? '監視セッションを安全に終了しました' : '監視の終了を確認できませんでした',
            lines
        };
    }

    // 終了の画面の文を入れ替える。lines は 1 行ずつの文の配列
    function showShutdownMessage(icon, title, lines) {
        const iconEl = document.getElementById('shutdown-complete-icon');
        const titleEl = document.getElementById('shutdown-complete-title');
        const messageEl = document.getElementById('shutdown-complete-message');
        if (iconEl) iconEl.textContent = icon;
        if (titleEl) titleEl.textContent = title;
        if (messageEl) {
            messageEl.textContent = '';
            lines.forEach(line => {
                const row = document.createElement('div');
                row.textContent = line;
                messageEl.appendChild(row);
            });
        }
    }

    if (confirmShutdownBtn) {
        // 【終了の確認で「はい」を押したとき】
        // 流れ: 空のタブを開く → 報告書をサーバーから受け取る → タブに表示する → サーバーへ終了を頼む → 結果を出す
        // なぜこの順番か: 以前は「報告書のタブを開く」と「終了を頼む」を同時に行っていた。サーバーは終了を頼まれると 2 秒で止まるので、
        //   タブの準備が遅れたり、報告書を作るのに時間がかかったりすると、報告書が「接続できません」になっていた。
        //   終了後の「点検報告書を再確認」も、止まったサーバーを開こうとするので、必ず失敗していた。
        // 受け取った報告書は、ブラウザーの中 (Blob) に持つ。サーバーが止まったあとでも、この画面を閉じるまでは開ける。
        // 変更するときの注意:
        //   - window.open は、ボタンを押した直後 (await より前) に呼ぶこと。待ったあとに呼ぶと、ブラウザーが
        //     「勝手に開いた画面」とみなして止めてしまう
        //   - 報告書を受け取れなくても、終了は必ず頼むこと (報告書のファイルは、サーバーが終了するときに保存する)
        confirmShutdownBtn.addEventListener('click', async () => {
            closeShutdownConfirmModal();
            const reportTab = window.open('', '_blank');
            try {
                if (reportTab) {
                    reportTab.document.title = '点検報告書を作成しています';
                    reportTab.document.body.textContent = '点検報告書を作成しています。しばらくお待ちください…';
                }
            } catch (e) { /* 案内を書けなくても、報告書の表示には影響しない */ }

            const reportLink = document.getElementById('overlay-report-link');
            if (reportLink) reportLink.style.display = 'none';
            showShutdownMessage('⏳', '点検報告書を作成しています…', ['記録が多いと、数秒から数十秒かかります。このまま待ってください。']);
            if (shutdownCompleteOverlay) shutdownCompleteOverlay.style.display = 'flex';

            // 1. 報告書を受け取る。2 分待っても届かなければあきらめて、終了へ進む
            let reportUrl = '';
            const controller = new AbortController();
            const timeoutId = setTimeout(() => controller.abort(), 120000);
            try {
                const res = await fetch('/api/reports/export', { cache: 'no-store', signal: controller.signal });
                if (!res.ok) throw new Error(`HTTP ${res.status}`);
                reportUrl = URL.createObjectURL(new Blob([await res.text()], { type: 'text/html;charset=utf-8' }));
            } catch (e) {
                console.error('Failed to get the report:', e);
            } finally {
                clearTimeout(timeoutId);
            }

            // 2. 開いておいたタブに表示する。タブを開けなかったときは、終了の画面のボタンから開いてもらう
            let reportOpened = false;
            if (reportTab && !reportTab.closed) {
                try {
                    if (reportUrl) { reportTab.location.replace(reportUrl); reportOpened = true; }
                    else reportTab.close();
                } catch (e) { console.error('Failed to show the report:', e); }
            }
            if (reportLink && reportUrl) {
                reportLink.href = reportUrl;
                reportLink.style.display = 'inline-flex';
            }

            // 3. 保存先のフォルダ名を聞いておく (サーバーが止まると聞けない)
            let sessionName = '';
            try { sessionName = (await (await fetch('/api/health')).json()).sessionTimestamp || ''; } catch (e) { /* わからなければ、一般的な文にする */ }

            // 4. サーバーに終了を頼み、結果を出す
            let stopAccepted = false;
            let waitingForIperf = false;
            try {
                const res = await fetch('/api/shutdown', { method: 'POST' });
                stopAccepted = res.ok;
                waitingForIperf = !!(await res.json()).waitingForIperf;
            } catch (e) {
                console.error('Shutdown request failed:', e);
            }
            const result = describeShutdownResult({ reportReady: !!reportUrl, reportOpened, stopAccepted, sessionName });
            showShutdownMessage(result.icon, result.title, result.lines);
            // 5. UDP の計測中なら、サーバーは完了まで待つので、完了後にサーバー側のログを保存する
            if (waitingForIperf) await waitForIperfAndSaveRemoteLog();
        });
    }

    // UDP 計測の完了を待って、サーバー側のログをダウンロードする (「監視終了＆報告書」ボタンの終了から呼ぶ)
    // サーバーは計測の完了後 15 秒で終了するので、状態の確認はそれより十分短い間隔で行う
    // サーバーに接続できなくなったときなどは Reports フォルダーのファイルを案内する (ログ自体はサーバーが保存済み)
    async function waitForIperfAndSaveRemoteLog() {
        const titleEl = document.getElementById('shutdown-complete-title');
        const messageEl = document.getElementById('shutdown-complete-message');
        const doneTitle = titleEl ? titleEl.textContent : '';
        const doneMessage = messageEl ? messageEl.innerHTML : '';
        if (titleEl) titleEl.textContent = 'UDP 計測の完了を待っています...';
        if (messageEl) messageEl.textContent = '計測が終わると、相手側（サーバー側）のログを自動で保存してから終了します。このタブを閉じても、ログは Reports フォルダーに保存されます。';

        let saved = false;
        try {
            let running = true;
            while (running) {
                await new Promise(resolve => setTimeout(resolve, 1000));
                const status = await (await fetch('/api/iperf?action=status')).json();
                running = !!status.running;
            }
            const logRes = await fetch('/api/iperf/remote-log');
            if (logRes.ok) {
                const url = URL.createObjectURL(await logRes.blob());
                const link = document.createElement('a');
                link.href = url;
                link.download = 'remote_iperf.log';
                document.body.appendChild(link);
                link.click();
                link.remove();
                setTimeout(() => URL.revokeObjectURL(url), 10000);
                saved = true;
            }
        } catch (e) {
            console.log('Could not download the server-side log', e);
        }
        if (titleEl) titleEl.textContent = doneTitle;
        if (messageEl) {
            messageEl.innerHTML = doneMessage;
            const note = document.createElement('div');
            note.style.marginTop = '8px';
            note.textContent = saved
                ? '相手側（サーバー側）のログも保存しました。'
                : '相手側（サーバー側）のログを自動で保存できませんでした。ログがある場合は Reports フォルダーの remote_iperf_<IPアドレス>.log を開いてください。';
            messageEl.appendChild(note);
        }
    }

    // ── Global Config DOM Elements ──────────────────────────────────────────
    const loggingToggleBtn = document.getElementById('logging-toggle-btn');
    let isLoggingEnabled = true;

    // ── Ultra-high-frequency mode state (Dual-rate monitoring) ──────────────
    let ultraHighFreqActive    = false;   // true when poll interval <= 100ms
    let ultraHighFreqTargetSet = new Set(); // IPs that are actively monitored at 0.1s
    const topologyLastValidStatus = {};

    // 間隔が 0.1 秒以下なら超高頻度モードとして扱い、対象の機器を覚える。カードの表示の切り替えに使う。
    function updateUltraHighFreqState(pollInterval, targetIpsStr) {
        ultraHighFreqActive = (parseInt(pollInterval) <= 100);
        ultraHighFreqTargetSet.clear();
        if (ultraHighFreqActive && targetIpsStr) {
            targetIpsStr.split(',').map(s => s.trim()).filter(Boolean)
                .forEach(ip => ultraHighFreqTargetSet.add(ip));
        }
    }

    // 超高頻度モードの対象を選ぶ一覧を、登録中の機器で作り直す。同じ選択欄が 2 か所にあるので両方を更新する。
    function populateHighFreqTargetDropdown(savedIps) {
        const selPairs = [
            [document.getElementById('highfreq-target-select-1'), document.getElementById('highfreq-target-select-2')],
            [document.getElementById('modal-highfreq-target-select-1'), document.getElementById('modal-highfreq-target-select-2')]
        ];

        const optionsHtml = devices.map(d => {
            const label = (d.name && d.name !== d.ip) ? `${d.name} (${d.ip})` : d.ip;
            return `<option value="${escapeHTML(d.ip)}">${escapeHTML(label)}</option>`;
        }).join('');

        const savedArr = savedIps ? savedIps.split(',').map(s => s.trim()).filter(Boolean) : [];

        selPairs.forEach(([s1, s2]) => {
            if (s1 && s2) {
                s1.innerHTML = optionsHtml;
                s2.innerHTML = `<option value="">オプション②なし</option>` + optionsHtml;
                if (savedArr[0]) s1.value = savedArr[0];
                s2.value = savedArr[1] || '';
            }
        });
    }

    // CSV ログの ON / OFF ボタンの表示を更新する。サーバーへの送信はしない。
    function updateLoggingToggleUI(enabled) {
        isLoggingEnabled = enabled;
        if (!loggingToggleBtn) return;
        if (isLoggingEnabled) {
            loggingToggleBtn.textContent = 'ON';
            loggingToggleBtn.style.background = 'var(--toggle-on-bg)';
            loggingToggleBtn.style.color = '#ffffff';
            loggingToggleBtn.style.border = 'none';
        } else {
            loggingToggleBtn.textContent = 'OFF';
            loggingToggleBtn.style.background = '#4b5563';
            loggingToggleBtn.style.color = '#d1d5db';
            loggingToggleBtn.style.border = 'none';
        }
    }

    // サーバーから設定を読み、画面の入力欄に反映する。バックアップの復元の後と、設定の画面を開くとき・保存したあとにも呼ばれる。
    // 結果: 読めたら true、読めなければ false
    async function fetchConfig() {
        try {
            const res = await fetch('/api/config');
            if (res.ok) {
                const config = await res.json();
                systemConfig = { ...systemConfig, ...config };
                updateKeepMonitoringUI(systemConfig);
                if (threshLatencyEl && config.latencyThreshMs) {
                    threshLatencyEl.value = config.latencyThreshMs;
                }
                if (configPingSizeInput && config.pingDataSize) {
                    configPingSizeInput.value = config.pingDataSize;
                }
                if (configPollIntervalInput && config.pollInterval) {
                    selectPollInterval(configPollIntervalInput, config.pollInterval);
                }
                if (configOutageThresh1 && config.outageThresh1Ms) {
                    configOutageThresh1.value = config.outageThresh1Ms;
                }
                if (configOutageThresh2 && config.outageThresh2Ms) {
                    configOutageThresh2.value = config.outageThresh2Ms;
                }
                if (config.loggingEnabled !== undefined) {
                    updateLoggingToggleUI(config.loggingEnabled);
                }
                if (config.bwThreshMbps) {
                    if (threshBandwidthEl) threshBandwidthEl.value = config.bwThreshMbps;
                    const iperfViewBwInp = document.getElementById('iperf-view-bw-thresh');
                    if (iperfViewBwInp) iperfViewBwInp.value = config.bwThreshMbps;
                }
                const savedIps = config.highFreqTargetIps || '';
                populateHighFreqTargetDropdown(savedIps);
                updateUltraHighFreqState(config.pollInterval || 1000, savedIps);
                updateHighFreqUI();
                return true;
            }
        } catch (err) {
            console.error('Failed to fetch config:', err);
        }
        return false;
    }

    // ── System Configuration Modal Handler ──────────────────────────────────
    const systemConfigModal = document.getElementById('system-config-modal');
    const openSystemConfigBtn = document.getElementById('open-system-config-btn');
    const closeSystemConfigBtn = document.getElementById('close-system-config-btn');
    const cancelSystemConfigBtn = document.getElementById('cancel-system-config-btn');
    const saveSystemConfigBtn = document.getElementById('save-system-config-btn');

    // ── NTP サーバー (この PC から機器に時刻を配るしくみ) の状態の表示 ───────────────────
    // 【目的】「Syslog / Trap」の画面に、NTP サーバーとして動いているか・機器に設定するアドレスなどを出す。
    //   Syslog の画面に置くのは、機器の時計をそろえる目的が「Syslog の時刻を照らし合わせやすくする」ことだから。
    // 【入力と結果】/api/ntp/status を読み、#ntp-status-body に書く。読めないときはその旨を出す。
    // 【なぜ表示だけか】有効にする / やめるのは Windows の設定の変更なので、管理者として実行する
    //   Enable-NtpServer.bat / Disable-NtpServer.bat だけで行う (利用者と決めた仕様)。
    // 【変更するときの注意】値はサーバー (Windows) から来た文字なので、画面に入れるときは必ず escapeHTML を通すこと。
    async function loadNtpStatus() {
        const body = document.getElementById('ntp-status-body');
        if (!body) return;
        body.textContent = '確認中...';
        try {
            const res = await fetch('/api/ntp/status');
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            const s = await res.json();
            // 動いていないときは、どこが足りないかを並べて、直す手がかりにする
            const missing = [];
            if (s.ntpServerEnabled !== 1) missing.push('時刻を配る設定が無効');
            if (s.serviceStatus !== 'Running') missing.push(`Windows Time サービスが動いていない (${s.serviceStatus || '不明'})`);
            if (s.firewallRule !== true) missing.push('ファイアウォールの許可が無い');
            const stateHtml = s.active
                ? '<span style="color:var(--text-emerald); font-weight:700;">● 時刻を配っています</span>'
                : `<span style="color:var(--text-muted); font-weight:700;">○ 時刻を配っていません</span>${missing.length ? `<span style="color:var(--text-muted);">（${escapeHTML(missing.join('、'))}）</span>` : ''}`;
            const addresses = (s.addresses || []).map(a => escapeHTML(a)).join('、') || '取得できません';
            // 合わせ先が「Local CMOS Clock」のときは、この PC の時計だけで動いている (インターネットなどで合わせていない)
            const sourceText = s.source ? escapeHTML(s.source) : '取得できません';
            const localOnly = s.source && /Local CMOS Clock|Free-running/i.test(s.source)
                ? '<br><span style="color:var(--text-muted); font-size:0.8rem;">※ この PC の時計だけを基準にしています。機器どうしの時刻はそろいますが、本当の時刻とはずれていくことがあります。</span>'
                : '';
            body.innerHTML = `
                <div>${stateHtml}</div>
                <div>機器に設定するアドレス: <strong>${addresses}</strong></div>
                <div>この PC の時刻の合わせ先: ${sourceText}${localOnly}</div>
                <div>この PC が最後に時刻を合わせた日時: ${s.lastSync ? escapeHTML(s.lastSync) : '取得できません'}</div>`;
        } catch (err) {
            console.error('Failed to load NTP status:', err);
            body.textContent = 'NTP サーバーの状態を読み取れませんでした。';
        }
    }
    const ntpStatusRefreshBtn = document.getElementById('ntp-status-refresh-btn');
    if (ntpStatusRefreshBtn) ntpStatusRefreshBtn.addEventListener('click', loadNtpStatus);

    // ── 「設定」の画面 (サイドバーの「⚙️ 設定」) ─────────────────────────────────
    // 【しくみ】
    //   開く  : サーバーから今の設定を読み直し、入力欄に入れる (fillSystemConfigForm)。そのときの値を覚えておく
    //   保存  : 覚えた値と違う項目だけを確かめて送り (buildSystemConfigChanges)、もう一度読み直して画面をそろえる
    // 【なぜ、開くたびに読み直すか】
    //   以前は、画面が持っている設定をそのまま出していた。保存の応答にはメールの設定が入っていないので、
    //   保存して開き直すと古い値 (空) が出て、そのまま保存するとメールの送り先とパスワードが消えていた。
    // 【なぜ、変えた項目だけを送るか】
    //   全部を送ると、触っていない項目まで書き換わる。たとえば、選択肢に無い監視頻度 (2 秒など) が 1 秒になったり、
    //   別の画面で変えた設定が、開いたときの値に戻ったりする。
    // 【変更するときの注意】
    //   - 項目を足すときは、index.html の入力欄と、下の一覧に足す。一覧に無い入力欄は、読み込みも保存もされない。
    //   - 数の範囲は index.html の min / max で決める。サーバー (api\Settings.ps1 の POST /api/config) の範囲からはみ出すと、
    //     サーバーはその値を捨てるのに、画面には「保存しました」と出てしまう。そろっていることは tests/SettingsScreen.Tests.ps1 が確かめる。
    //   - 画面に触らない処理 (describeNumberProblem / buildSystemConfigChanges / describeRetentionWarning) のテストは tests/app-functions.check.js
    // type: int = 整数、float = 小数も可、bool = チェック、text = 前後の空白を除いて送る、secret = そのまま送る (パスワード)
    const SYSTEM_CONFIG_FIELDS = [
        { key: 'pollInterval', id: 'modal-config-poll-interval', type: 'int', label: '監視頻度' },
        { key: 'highFreqTargetIps', id: 'modal-highfreq-target-select-1', type: 'text', label: '超高頻度の対象機器' },
        { key: 'pingDataSize', id: 'modal-config-ping-size', type: 'int', label: 'Ping データ伝送量' },
        { key: 'latencyThreshMs', id: 'modal-thresh-latency', type: 'int', label: '遅延アラート閾値' },
        { key: 'outageThresh1Ms', id: 'modal-config-outage-thresh1', type: 'int', label: '瞬断カウント閾値①' },
        { key: 'outageThresh2Ms', id: 'modal-config-outage-thresh2', type: 'int', label: '瞬断カウント閾値②' },
        { key: 'bwThreshMbps', id: 'modal-thresh-bandwidth', type: 'float', label: 'Iperf 帯域集計閾値' },
        { key: 'latencyWarningMs', id: 'modal-config-latency-warning', type: 'int', label: '注意 (Warning) の遅延' },
        { key: 'consecutiveFailThresh', id: 'modal-config-consecutive-fails', type: 'int', label: '障害 (Critical) の連続失敗の回数' },
        { key: 'lossWarningThreshPercent', id: 'modal-config-loss-warning', type: 'float', label: 'パケット損失率' },
        { key: 'jitterWarningThreshMs', id: 'modal-config-jitter-warning', type: 'float', label: '揺らぎ (ジッター)' },
        { key: 'enableParentSuppression', id: 'modal-config-enable-parent-suppression', type: 'bool', label: '親子関係アラート抑制' },
        { key: 'soundEnabled', id: 'modal-sound-enabled', type: 'bool', label: '音声アラート' },
        { key: 'soundVolume', id: 'modal-sound-volume', type: 'float', label: '音量' },
        { key: 'webhookEnabled', id: 'modal-webhook-enabled', type: 'bool', label: 'Webhook 通知' },
        { key: 'webhookUrl', id: 'modal-webhook-url', type: 'text', label: 'Webhook URL' },
        { key: 'webhookOfflineOnly', id: 'modal-webhook-offline-only', type: 'bool', label: 'オフライン障害時のみ通知' },
        { key: 'emailEnabled', id: 'modal-email-enabled', type: 'bool', label: 'メール通知' },
        { key: 'smtpHost', id: 'modal-smtp-host', type: 'text', label: 'SMTP サーバー' },
        { key: 'smtpPort', id: 'modal-smtp-port', type: 'int', label: 'SMTP のポート番号' },
        { key: 'smtpSsl', id: 'modal-smtp-ssl', type: 'bool', label: 'SSL / TLS' },
        { key: 'smtpUser', id: 'modal-smtp-user', type: 'text', label: 'ユーザー名' },
        { key: 'smtpPass', id: 'modal-smtp-pass', type: 'secret', label: 'パスワード' },
        { key: 'smtpFrom', id: 'modal-smtp-from', type: 'text', label: '送信元' },
        { key: 'smtpTo', id: 'modal-smtp-to', type: 'text', label: '通知先' },
        { key: 'logRetentionDays', id: 'modal-config-log-retention', type: 'int', label: '保持日数' }
    ];
    // 開いたとき (読み直したとき) の入力欄の値。保存のときに、これと比べて変えた項目を見つける
    let systemConfigFormBase = {};

    // 数の入力欄の文字を確かめる (画面には触らない)。
    // 入力: label = 項目の名前、text = 入力された文字、min / max = 範囲 (決めていなければ null)、integerOnly = 整数だけか
    // 結果: 問題があれば理由の文、なければ ''
    // parseInt(...) || 30 のような書き方を使わない理由: 0 が「値なし」とみなされ、無期限 (0) が 30 日に、音量 0 が 50% になっていた。
    function describeNumberProblem(label, text, min, max, integerOnly) {
        const trimmed = String(text).trim();
        const value = Number(trimmed);
        if (trimmed === '' || !Number.isFinite(value)) return `「${label}」に数を入力してください。`;
        if (integerOnly && !Number.isInteger(value)) return `「${label}」は、小数を使わずに入力してください。`;
        const tooSmall = min !== null && value < min;
        const tooLarge = max !== null && value > max;
        if (!tooSmall && !tooLarge) return '';
        if (max === null) return `「${label}」は ${min} 以上で入力してください。`;
        if (min === null) return `「${label}」は ${max} 以下で入力してください。`;
        return `「${label}」は ${min}〜${max} の範囲で入力してください。`;
    }

    // 開いたときから変えた項目を集め、送る内容と、直してもらう点を作る (画面には触らない)。
    // 入力: fields = 項目の一覧 (SYSTEM_CONFIG_FIELDS)、base = 開いたときの値、current = 今の値、limits = 項目ごとの { min, max }
    // 結果: { payload (POST /api/config に送る内容。変えた項目だけ), problems ([{ key, message }]) }
    // 送り先の無い通知を断る理由: 有効にしただけで送り先が空だと、サーバーは何も送らない。
    //   「通知を入れた」と思い込んだまま、障害に気づけなくなるため。
    function buildSystemConfigChanges(fields, base, current, limits) {
        const payload = {};
        const problems = [];
        const changed = (...keys) => keys.some(key => base[key] !== current[key]);
        fields.forEach(field => {
            const value = current[field.key];
            if (!changed(field.key)) return;
            if (field.type === 'int' || field.type === 'float') {
                const { min = null, max = null } = limits[field.key] || {};
                const message = describeNumberProblem(field.label, value, min, max, field.type === 'int');
                if (message) problems.push({ key: field.key, message });
                else payload[field.key] = Number(String(value).trim());
            } else if (field.type === 'text') {
                payload[field.key] = String(value).trim();
            } else {
                payload[field.key] = value;
            }
        });
        const webhookUrl = String(current.webhookUrl || '').trim();
        if (changed('webhookEnabled', 'webhookUrl')) {
            if (webhookUrl && !/^https?:\/\//i.test(webhookUrl)) {
                problems.push({ key: 'webhookUrl', message: 'Webhook URL は、https:// か http:// から始まる形で入力してください。' });
            } else if (current.webhookEnabled && !webhookUrl) {
                problems.push({ key: 'webhookUrl', message: 'Webhook 通知を有効にするときは、Webhook URL を入力してください。' });
            }
        }
        if (changed('emailEnabled', 'smtpHost', 'smtpTo') && current.emailEnabled) {
            if (!String(current.smtpHost || '').trim()) problems.push({ key: 'smtpHost', message: 'メール通知を有効にするときは、SMTP サーバーを入力してください。' });
            if (!String(current.smtpTo || '').trim()) problems.push({ key: 'smtpTo', message: 'メール通知を有効にするときは、通知先 (To アドレス) を入力してください。' });
        }
        return { payload, problems };
    }

    // 保持日数を短くするとき (無期限から日数を決めるときも) の、確認の文を作る (画面には触らない)。要らなければ ''
    // 確かめる理由: サーバーは保存と同時に古い記録を削除し、削除した記録は戻せないため。0 は「無期限」
    function describeRetentionWarning(beforeDays, afterDays) {
        if (!(afterDays > 0)) return '';
        if (beforeDays > 0 && afterDays >= beforeDays) return '';
        return `保存すると、${afterDays} 日より前の監視記録のフォルダーを、すぐに削除します。\n（今の監視の記録は残ります）\n\n削除した記録は元に戻せません。続けますか？`;
    }

    // 監視頻度の選択欄に、今の間隔を入れる。選択肢に無い間隔 (config.json を直接直したときなど) は、選択肢を足して表示する。
    // 足さないと欄が空になり、ほかの項目を保存したときに間隔が 1 秒へ変わってしまう
    function selectPollInterval(sel, intervalMs) {
        if (!sel) return;
        const value = String(intervalMs);
        if (!Array.from(sel.options).some(o => o.value === value)) {
            sel.appendChild(new Option(intervalMs > 0 ? `${intervalMs / 1000}s (今の設定)` : '一時停止 (今の設定)', value));
        }
        sel.value = value;
    }

    // 入力欄の今の値を集める。チェックは true / false、ほかは入力された文字のまま (比べるときに、丸めや変換で違って見えないように)
    function readSystemConfigForm() {
        const values = {};
        SYSTEM_CONFIG_FIELDS.forEach(field => {
            const el = document.getElementById(field.id);
            if (el) values[field.key] = (field.type === 'bool') ? el.checked : el.value;
        });
        // 超高頻度の対象は 2 つの欄を 1 つの文字にまとめる。監視頻度が 0.1 秒以下のときだけ使い、それ以外は空にする
        const sel2 = document.getElementById('modal-highfreq-target-select-2');
        const isUltra = parseInt(values.pollInterval) > 0 && parseInt(values.pollInterval) <= 100;
        values.highFreqTargetIps = !isUltra ? '' : [values.highFreqTargetIps, sel2 ? sel2.value : '']
            .filter(Boolean).filter((v, i, a) => a.indexOf(v) === i).join(',');
        return values;
    }

    // 画面が持つ設定 (systemConfig) を入力欄に入れ、比べるための値 (systemConfigFormBase) を覚え直す。
    // 呼ぶ前に fetchConfig でサーバーの値を読み直しておくこと
    function fillSystemConfigForm() {
        SYSTEM_CONFIG_FIELDS.forEach(field => {
            const el = document.getElementById(field.id);
            if (!el || field.key === 'highFreqTargetIps') return;
            const value = systemConfig[field.key];
            if (field.key === 'pollInterval') selectPollInterval(el, value);
            else if (field.type === 'bool') el.checked = (value === true);
            else el.value = (value === null || value === undefined) ? '' : value;
        });
        populateHighFreqTargetDropdown(systemConfig.highFreqTargetIps || '');
        updateModalHighFreqVisibility();
        if (modalSoundVolLabel && modalSoundVol) modalSoundVolLabel.textContent = `${Math.round(modalSoundVol.value * 100)}%`;
        const days = String(systemConfig.logRetentionDays);
        document.querySelectorAll('.btn-retention-preset').forEach(b => b.classList.toggle('active', b.dataset.days === days));
        showSystemConfigProblems([]);

        systemConfigFormBase = readSystemConfigForm();
        // 対象①の欄には「なし」が無く、まだ選んでいなくても先頭の機器が出る。出ているだけで保存されていないので、
        // 比べる値はサーバーの値にしておく (こうすると、そのまま保存したときに対象として送られる)
        if (systemConfigFormBase.highFreqTargetIps !== '') systemConfigFormBase.highFreqTargetIps = systemConfig.highFreqTargetIps || '';
    }

    // 監視頻度が 0.1 秒以下のときだけ、超高頻度の対象を選ぶ欄を出す
    function updateModalHighFreqVisibility() {
        const container = document.getElementById('modal-highfreq-target-container');
        const sel = document.getElementById('modal-config-poll-interval');
        if (!container || !sel) return;
        const ms = parseInt(sel.value);
        container.style.display = (ms > 0 && ms <= 100) ? 'block' : 'none';
    }

    // 直してもらう点を画面の下に出し、最初の項目のタブを開いて入力欄を選ぶ。空の配列を渡すと、表示を消す。
    // 文字は textContent で入れるので、escapeHTML は要らない
    function showSystemConfigProblems(problems) {
        const box = document.getElementById('system-config-problems');
        if (!box) return;
        box.textContent = problems.map(p => `⚠ ${p.message}`).join('\n');
        setElementShown(box, problems.length > 0);
        if (problems.length === 0) return;
        const field = SYSTEM_CONFIG_FIELDS.find(f => f.key === problems[0].key);
        const el = field && document.getElementById(field.id);
        if (!el) return;
        const tab = el.closest('.config-tab-content');
        if (tab) showConfigTab(tab.id);
        el.focus();
    }

    // 設定の画面を開く。サーバーの今の設定を読み直してから出す。読み直せないときは、古い値で保存されるのを防ぐため開かない。
    // 【変更するときの注意】この画面は class="modal-overlay" で、style.css では active を付けたときだけ表示される。
    //   以前は hidden を外すだけだったので、ボタンを押しても何も出なかった。
    async function openSystemConfigModal() {
        if (!systemConfigModal) return;
        if (openSystemConfigBtn) openSystemConfigBtn.disabled = true;
        try {
            if (!(await fetchConfig())) {
                showToast('error', '設定を読み込めませんでした', 'サーバーとの通信に失敗しました。少し待ってから、もう一度押してください。');
                return;
            }
            fillSystemConfigForm();
            systemConfigModal.classList.add('active');
            // 前に開いていたタブがそのまま出るので、通信の要るタブなら中身も読み直す
            const activeTab = systemConfigModal.querySelector('.config-tab-btn.active');
            if (activeTab) loadConfigTabContent(activeTab.dataset.cfgTab);
        } finally {
            if (openSystemConfigBtn) openSystemConfigBtn.disabled = false;
        }
    }

    // 設定の画面を閉じる。入力中の内容は保存しない (次に開いたときは、サーバーの値に戻る)。
    function closeSystemConfigModal() {
        if (systemConfigModal) systemConfigModal.classList.remove('active');
    }

    if (openSystemConfigBtn) openSystemConfigBtn.addEventListener('click', openSystemConfigModal);
    if (closeSystemConfigBtn) closeSystemConfigBtn.addEventListener('click', closeSystemConfigModal);
    if (cancelSystemConfigBtn) cancelSystemConfigBtn.addEventListener('click', closeSystemConfigModal);

    // 監視の間隔を変えたら、超高頻度の対象を選ぶ欄の出し入れを合わせる
    const modalPollIntervalSel = document.getElementById('modal-config-poll-interval');
    if (modalPollIntervalSel) modalPollIntervalSel.addEventListener('change', updateModalHighFreqVisibility);

    // 設定画面のタブを切り替える。
    function showConfigTab(tabId) {
        document.querySelectorAll('.config-tab-btn').forEach(b => {
            const isActive = (b.dataset.cfgTab === tabId);
            b.classList.toggle('active', isActive);
            // 狭い画面では、タブの並びが横にはみ出す。選んだタブが見える位置まで動かす
            if (isActive) b.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        });
        document.querySelectorAll('.config-tab-content').forEach(c => c.classList.toggle('active', c.id === tabId));
    }

    // 控えの一覧と前提の診断は通信が要るので、そのタブを出したときに読み込む
    function loadConfigTabContent(tabId) {
        if (tabId === 'cfg-tab-backup') loadSnapshotsList();
        else if (tabId === 'cfg-tab-prereq') fetchPrerequisites();
    }

    document.querySelectorAll('.config-tab-btn').forEach(btn => {
        btn.addEventListener('click', () => {
            showConfigTab(btn.dataset.cfgTab);
            loadConfigTabContent(btn.dataset.cfgTab);
        });
    });

    // ── 自動スナップショット履歴＆ロールバック ──
    async function loadSnapshotsList() {
        const listEl = document.getElementById('snapshot-history-list');
        if (!listEl) return;
        listEl.innerHTML = '<div style="font-size:0.8rem; color:var(--text-muted); text-align:center; padding:10px;">スナップショットを読み込み中...</div>';
        try {
            const res = await fetch('/api/snapshots/list');
            if (!res.ok) throw new Error('Failed to fetch snapshots');
            const data = await res.json();
            const snapshots = data.snapshots || [];
            if (snapshots.length === 0) {
                listEl.innerHTML = '<div style="font-size:0.8rem; color:var(--text-muted); text-align:center; padding:10px;">自動保存されたスナップショットはまだありません。</div>';
                return;
            }

            let html = '';
            snapshots.forEach(s => {
                const typeBadge = s.type === 'devices' 
                    ? '<span style="background:rgba(59,130,246,0.2); color:var(--text-blue); border:1px solid rgba(59,130,246,0.3); font-size:0.78rem; padding:1px 5px; border-radius:4px; font-weight:600;">機器構成</span>'
                    : '<span style="background:rgba(168,85,247,0.2); color:var(--text-purple); border:1px solid rgba(168,85,247,0.3); font-size:0.78rem; padding:1px 5px; border-radius:4px; font-weight:600;">システム設定</span>';
                const sizeKb = (s.sizeBytes / 1024).toFixed(1);
                
                html += `
                    <div style="display:flex; justify-content:space-between; align-items:center; padding:6px 8px; border-bottom:1px solid var(--line-05); font-size:0.8rem;">
                        <div style="display:flex; align-items:center; gap:8px;">
                            ${typeBadge}
                            <span style="font-family:monospace; color:var(--text-light); font-weight:500;">${s.createdAt}</span>
                            <span style="color:var(--text-muted); font-size:0.78rem;">(${sizeKb} KB)</span>
                        </div>
                        <button type="button" class="btn secondary-btn btn-rollback-snapshot" data-file="${s.fileName}" style="padding:2px 8px; font-size:0.78rem; color:var(--text-amber-strong); border-color:rgba(245,158,11,0.3);">
                            ↺ この時点に戻す
                        </button>
                    </div>
                `;
            });
            listEl.innerHTML = html;

            listEl.querySelectorAll('.btn-rollback-snapshot').forEach(btn => {
                // 控えへのロールバック: 確認のあと /api/snapshots/restore で復元する
                btn.addEventListener('click', async (e) => {
                    const fName = e.currentTarget.getAttribute('data-file');
                    if (!fName) return;
                    if (!confirm(`【確認】スナップショット「${fName}」の状態にロールバックしますか？\n（安全のため、現在の状態も自動スナップショットとして退避されます）`)) {
                        return;
                    }
                    try {
                        btn.disabled = true;
                        btn.textContent = '復元中...';
                        const restoreRes = await fetch('/api/snapshots/restore', {
                            method: 'POST',
                            headers: { 'Content-Type': 'application/json' },
                            body: JSON.stringify({ fileName: fName })
                        });
                        const resData = await restoreRes.json();
                        if (restoreRes.ok && resData.status === 'success') {
                            showToast('success', '🔄 ロールバック完了', `スナップショット「${fName}」から正常に復元しました。`, 4000);
                            await fetchConfig();
                            await fetchDevices();
                            // 開いたままの入力欄も、戻したあとの値にする (古い値のまま「保存」を押すと、戻した内容が取り消されるため)
                            fillSystemConfigForm();
                            await loadSnapshotsList();
                        } else {
                            if (Array.isArray(resData.invalidRows)) {
                                // 控えの機器の一覧に登録できない行があって断られたとき (何も変わっていない)。行の一覧が長いので alert で出す
                                alert(`ロールバックできませんでした。\n\n${resData.error}`);
                            } else {
                                showToast('error', 'ロールバック失敗', resData.error || '復元処理に失敗しました。');
                            }
                            btn.disabled = false;
                            btn.textContent = '↺ この時点に戻す';
                        }
                    } catch (err) {
                        showToast('error', 'エラー', err.message);
                        btn.disabled = false;
                        btn.textContent = '↺ この時点に戻す';
                    }
                });
            });
        } catch (err) {
            listEl.innerHTML = `<div style="font-size:0.8rem; color:var(--text-red-strong); text-align:center; padding:10px;">スナップショット取得エラー: ${escapeHTML(err.message)}</div>`;
        }
    }

    const btnRefreshSnapshots = document.getElementById('btn-refresh-snapshots');
    if (btnRefreshSnapshots) {
        // 控えの一覧を読み直す。通知は読み込みの完了を待たずに出る
        btnRefreshSnapshots.addEventListener('click', () => {
            loadSnapshotsList();
            showToast('info', 'スナップショット更新', '最新のスナップショット履歴を取得しました。', 2000);
        });
    }

    // ── システム前提環境・モジュール診断 ──
    async function fetchPrerequisites() {
        const bannerEl = document.getElementById('prereq-overall-banner');
        const iconEl = document.getElementById('prereq-overall-icon');
        const textEl = document.getElementById('prereq-overall-text');
        
        if (!bannerEl) return;
        bannerEl.style.background = 'var(--lift-05)';
        bannerEl.style.borderColor = 'var(--glass-border)';
        iconEl.textContent = '⏳';
        textEl.textContent = '前提環境を診断中...';

        try {
            const res = await fetch('/api/system/prerequisites');
            if (!res.ok) throw new Error('診断情報の取得に失敗しました');
            const data = await res.json();

            // 総合バナー
            if (data.allReady) {
                bannerEl.style.background = 'rgba(16,185,129,0.15)';
                bannerEl.style.borderColor = 'rgba(16,185,129,0.4)';
                bannerEl.style.color = 'var(--text-green)';
                iconEl.textContent = '✅';
                textEl.textContent = '必須コンポーネント（SNMP / PowerShell / Iperf3）はすべて正常に認識されています。';
            } else {
                bannerEl.style.background = 'rgba(239,68,68,0.15)';
                bannerEl.style.borderColor = 'rgba(239,68,68,0.4)';
                bannerEl.style.color = 'var(--text-red)';
                iconEl.textContent = '⚠️';
                textEl.textContent = '一部の前提モジュールまたはツールが未検出です。下記のボタンからインストールできます。';
            }

            // SNMP
            const snmpStatus = document.getElementById('prereq-status-snmp');
            const snmpBadge = document.getElementById('prereq-badge-snmp');
            const snmpDetail = document.getElementById('prereq-detail-snmp');
            const btnInstallSnmp = document.getElementById('btn-install-snmp');
            if (data.snmpModule && data.snmpModule.installed) {
                snmpStatus.textContent = '✅';
                snmpBadge.textContent = `インストール済み (v${data.snmpModule.version})`;
                snmpBadge.style.background = 'rgba(16,185,129,0.2)';
                snmpBadge.style.color = 'var(--text-green)';
                snmpBadge.style.border = '1px solid rgba(16,185,129,0.3)';
                snmpDetail.textContent = `Path: ${data.snmpModule.path}`;
                if (btnInstallSnmp) btnInstallSnmp.style.display = 'none';
            } else {
                snmpStatus.textContent = '❌';
                snmpBadge.textContent = '未インストール';
                snmpBadge.style.background = 'rgba(239,68,68,0.2)';
                snmpBadge.style.color = 'var(--text-red)';
                snmpBadge.style.border = '1px solid rgba(239,68,68,0.3)';
                snmpDetail.textContent = 'PowerShell Gallery からの導入が必要です。';
                if (btnInstallSnmp) {
                    btnInstallSnmp.style.display = 'inline-block';
                    btnInstallSnmp.disabled = false;
                    btnInstallSnmp.textContent = '⚡ 今すぐインストール';
                }
            }

            // Iperf3
            const iperfStatus = document.getElementById('prereq-status-iperf');
            const iperfBadge = document.getElementById('prereq-badge-iperf');
            const iperfDetail = document.getElementById('prereq-detail-iperf');
            if (data.iperf3 && data.iperf3.available) {
                iperfStatus.textContent = '✅';
                iperfBadge.textContent = '利用可能';
                iperfBadge.style.background = 'rgba(16,185,129,0.2)';
                iperfBadge.style.color = 'var(--text-green)';
                iperfBadge.style.border = '1px solid rgba(16,185,129,0.3)';
                iperfDetail.textContent = `Path: ${data.iperf3.path}`;
            } else {
                iperfStatus.textContent = '⚠️';
                iperfBadge.textContent = '未配置';
                iperfBadge.style.background = 'rgba(245,158,11,0.2)';
                iperfBadge.style.color = 'var(--text-amber)';
                iperfBadge.style.border = '1px solid rgba(245,158,11,0.3)';
                iperfDetail.textContent = 'tools\\iperf3.exe を配置すると帯域計測が有効化されます。';
            }

            // Pester
            const pesterStatus = document.getElementById('prereq-status-pester');
            const pesterBadge = document.getElementById('prereq-badge-pester');
            const pesterDetail = document.getElementById('prereq-detail-pester');
            if (data.pesterModule && data.pesterModule.installed) {
                pesterStatus.textContent = '✅';
                pesterBadge.textContent = `インストール済み (v${data.pesterModule.version})`;
                pesterBadge.style.background = 'rgba(16,185,129,0.2)';
                pesterBadge.style.color = 'var(--text-green)';
                pesterBadge.style.border = '1px solid rgba(16,185,129,0.3)';
                pesterDetail.textContent = '自動テストフレームワークが利用可能です。';
            } else {
                pesterStatus.textContent = '➖';
                pesterBadge.textContent = '未インストール (任意)';
                pesterBadge.style.background = 'var(--lift-10)';
                pesterBadge.style.color = 'var(--text-muted)';
                pesterBadge.style.border = '1px solid var(--glass-border)';
                pesterDetail.textContent = 'テスト実行時のみ必要（通常監視では不要）';
            }

            // PowerShell Runtime
            const psStatus = document.getElementById('prereq-status-ps');
            const psBadge = document.getElementById('prereq-badge-ps');
            const psDetail = document.getElementById('prereq-detail-ps');
            if (data.isPsCompatible) {
                psStatus.textContent = '✅';
                psBadge.textContent = `適合 (PS v${data.psVersion})`;
                psBadge.style.background = 'rgba(16,185,129,0.2)';
                psBadge.style.color = 'var(--text-green)';
                psBadge.style.border = '1px solid rgba(16,185,129,0.3)';
                psDetail.textContent = `ExecutionPolicy: ${data.executionPolicy} | NuGet: ${data.hasNuGet ? '利用可能' : '未検出'}`;
            } else {
                psStatus.textContent = '❌';
                psBadge.textContent = `不適合 (PS v${data.psVersion})`;
                psBadge.style.background = 'rgba(239,68,68,0.2)';
                psBadge.style.color = 'var(--text-red)';
                psBadge.style.border = '1px solid rgba(239,68,68,0.3)';
                psDetail.textContent = 'PowerShell 5.1 以上が必要です。';
            }

        } catch (err) {
            bannerEl.style.background = 'rgba(239,68,68,0.15)';
            bannerEl.style.color = 'var(--text-red)';
            iconEl.textContent = '❌';
            textEl.textContent = `診断エラー: ${err.message}`;
        }
    }

    // インストール処理
    async function installModuleFromWeb(modName, btnEl) {
        if (!confirm(`PowerShell Gallery から「${modName}」モジュールをインストールしますか？\n（インターネット接続が必要です）`)) {
            return;
        }
        try {
            if (btnEl) {
                btnEl.disabled = true;
                btnEl.textContent = '⏳ インストール中...';
            }
            showToast('info', 'モジュール導入開始', `${modName} モジュールをダウンロード＆インストールしています...`, 4000);
            
            const res = await fetch('/api/system/install-module', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ module: modName })
            });
            const data = await res.json();
            if (res.ok && data.status === 'success') {
                showToast('success', 'インストール完了', `${modName} モジュールが正常に導入されました！`, 4000);
                await fetchPrerequisites();
            } else {
                showToast('error', 'インストール失敗', data.error || 'モジュールのインストールに失敗しました。');
                if (btnEl) {
                    btnEl.disabled = false;
                    btnEl.textContent = '⚡ 再試行';
                }
            }
        } catch (err) {
            showToast('error', 'エラー', err.message);
            if (btnEl) {
                btnEl.disabled = false;
                btnEl.textContent = '⚡ 再試行';
            }
        }
    }

    const btnRefreshPrereq = document.getElementById('btn-refresh-prereq');
    if (btnRefreshPrereq) {
        // 前提の診断をやり直す。通知は診断の完了を待たずに出る
        btnRefreshPrereq.addEventListener('click', () => {
            fetchPrerequisites();
            showToast('info', '再診断実行', '最新のモジュール・前提環境状態を取得しました。', 2000);
        });
    }

    const btnInstallSnmp = document.getElementById('btn-install-snmp');
    if (btnInstallSnmp) {
        btnInstallSnmp.addEventListener('click', () => installModuleFromWeb('SNMP', btnInstallSnmp));
    }

    // 設定の画面の「保存」。変えた項目だけを確かめて /api/config へ送る (しくみは上の「『設定』の画面」を参照)
    if (saveSystemConfigBtn) {
        saveSystemConfigBtn.addEventListener('click', async () => {
            // 数の範囲は、入力欄の min / max から読む
            const limits = {};
            SYSTEM_CONFIG_FIELDS.forEach(field => {
                const el = document.getElementById(field.id);
                const toLimit = (text) => (text === undefined || text === null || text === '') ? null : Number(text);
                if (el) limits[field.key] = { min: toLimit(el.min), max: toLimit(el.max) };
            });
            const { payload, problems } = buildSystemConfigChanges(SYSTEM_CONFIG_FIELDS, systemConfigFormBase, readSystemConfigForm(), limits);
            showSystemConfigProblems(problems);
            if (problems.length > 0) return;
            if (Object.keys(payload).length === 0) {
                closeSystemConfigModal();
                showToast('info', '変更はありません', '設定は変わっていません。', 2500);
                return;
            }
            const retentionWarning = ('logRetentionDays' in payload) ? describeRetentionWarning(systemConfig.logRetentionDays, payload.logRetentionDays) : '';
            if (retentionWarning && !confirm(retentionWarning)) return;

            try {
                saveSystemConfigBtn.disabled = true;
                saveSystemConfigBtn.textContent = '保存中...';
                const res = await fetch('/api/config', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });
                if (!res.ok) {
                    await showConfigSaveFailure(res);
                    return;
                }
                // 読み直して、サイドバーの欄もそろえる。そろえないと、次にサイドバーを触ったときに古い値が送られ、今の保存が取り消される
                await fetchConfig();
                // 遅延の基準を変えたら、通知の間隔の記録を消して、新しい基準をすぐ使う (サイドバーで変えたときと同じ)
                if ('latencyThreshMs' in payload) {
                    Object.keys(alertCooldowns).forEach(ip => { if (alertCooldowns[ip]) alertCooldowns[ip].latency = 0; });
                }
                if ('pollInterval' in payload) startStatusLoop(systemConfig.pollInterval);
                closeSystemConfigModal();
                showToast('info', '✅ 設定を保存しました', '監視設定・通知設定を正常に更新しました。', 3500);
                fetchDevices();
            } catch (err) {
                console.error('Config save error:', err);
                showToast('error', '❌ 通信エラー', 'サーバーとの通信に失敗しました。');
            } finally {
                saveSystemConfigBtn.disabled = false;
                saveSystemConfigBtn.textContent = '💾 設定を保存';
            }
        });
    }

    // Modal Email Test Button
    const modalBtnTestEmail = document.getElementById('modal-btn-test-email');
    if (modalBtnTestEmail) {
        // テストメール: 保存前でも試せるように、入力欄の今の値を /api/email/test へ送る
        modalBtnTestEmail.addEventListener('click', async () => {
            modalBtnTestEmail.disabled = true;
            modalBtnTestEmail.textContent = '送信中...';
            try {
                const payload = {
                    smtpHost: document.getElementById('modal-smtp-host') ? document.getElementById('modal-smtp-host').value.trim() : '',
                    smtpPort: document.getElementById('modal-smtp-port') ? parseInt(document.getElementById('modal-smtp-port').value, 10) : 587,
                    smtpSsl: document.getElementById('modal-smtp-ssl') ? document.getElementById('modal-smtp-ssl').checked : true,
                    smtpUser: document.getElementById('modal-smtp-user') ? document.getElementById('modal-smtp-user').value.trim() : '',
                    smtpPass: document.getElementById('modal-smtp-pass') ? document.getElementById('modal-smtp-pass').value : '',
                    smtpFrom: document.getElementById('modal-smtp-from') ? document.getElementById('modal-smtp-from').value.trim() : '',
                    smtpTo: document.getElementById('modal-smtp-to') ? document.getElementById('modal-smtp-to').value.trim() : ''
                };
                const res = await fetch('/api/email/test', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });
                const data = await res.json();
                if (res.ok && data.status === 'success') {
                    showToast('info', '✅ 送信完了', 'テストメールを送信しました。受信トレイをご確認ください。');
                } else {
                    showToast('error', '❌ 送信失敗', data.error || 'SMTPサーバーの設定をご確認ください。');
                }
            } catch (err) {
                showToast('error', '❌ 通信エラー', 'テストメール送信に失敗しました。');
            } finally {
                modalBtnTestEmail.disabled = false;
                modalBtnTestEmail.textContent = '✉️ テストメール送信';
            }
        });
    }

    // Webhook Test Button
    const btnTestWebhook = document.getElementById('btn-test-webhook');
    if (btnTestWebhook) {
        // Webhook のテスト: 入力欄の URL へ /api/webhook/test でテスト通知を送る
        btnTestWebhook.addEventListener('click', async () => {
            const url = (document.getElementById('modal-webhook-url').value || '').trim();
            if (!url) {
                showToast('warning', '⚠ URL 未入力', 'Webhook URL を入力してください。', 4000);
                return;
            }
            btnTestWebhook.disabled = true;
            btnTestWebhook.textContent = '送信中...';
            try {
                const res = await fetch('/api/webhook/test', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ url: url })
                });
                const data = await res.json();
                if (res.ok) {
                    showToast('info', '🔔 送信成功', data.message || 'Webhook テスト通知を送信しました。', 4000);
                } else {
                    showToast('error', '❌ 送信失敗', data.error || 'Webhook 送信に失敗しました。', 5000);
                }
            } catch (err) {
                showToast('error', '❌ 通信エラー', err.message, 5000);
            } finally {
                btnTestWebhook.disabled = false;
                btnTestWebhook.textContent = '🔔 テスト送信';
            }
        });
    }

    // ── Backup Export / Import Handlers ──────────────────────────────────────
    const btnExportBackup = document.getElementById('btn-export-backup');
    if (btnExportBackup) {
        // バックアップの書き出し: この URL へ移動すると、サーバーがファイルとして返すのでダウンロードになる
        btnExportBackup.addEventListener('click', () => {
            window.location.href = '/api/config/export';
            showToast('info', '📥 バックアップダウンロード', 'バックアップ JSON ファイルの保存を開始しました。', 3000);
        });
    }

    const btnImportBackup = document.getElementById('btn-import-backup');
    const backupFileInput = document.getElementById('backup-file-input');
    if (btnImportBackup && backupFileInput) {
        // バックアップからの復元: 選んだファイルをブラウザで読み、JSON として正しければ /api/config/import へ送る
        btnImportBackup.addEventListener('click', async () => {
            const file = backupFileInput.files[0];
            if (!file) {
                showToast('warning', '⚠ ファイル未選択', '復元する JSON バックアップファイルを選択してください。', 4000);
                return;
            }
            const reader = new FileReader();
            // ファイルを読み終わったときの処理。JSON として読めなければ、送らずにエラーを表示する
            reader.onload = async (e) => {
                try {
                    const jsonPayload = JSON.parse(e.target.result);
                    btnImportBackup.disabled = true;
                    btnImportBackup.textContent = '復元中...';
                    const res = await fetch('/api/config/import', {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify(jsonPayload)
                    });
                    const data = await res.json();
                    if (res.ok) {
                        showToast('info', '✅ 復元完了', '機器リストと設定パラメータを正常に復元しました。', 4000);
                        backupFileInput.value = '';
                        closeSystemConfigModal();
                        await fetchConfig();
                        await fetchDevices();
                    } else if (Array.isArray(data.invalidRows)) {
                        // 機器の一覧に登録できない行があって断られたとき (何も変わっていない)。
                        // 行の一覧が長く、お知らせ (showToast) だと改行が詰まって読みにくいので、alert で出す
                        alert(`復元できませんでした。\n\n${data.error}`);
                    } else {
                        showToast('error', '❌ 復元失敗', data.error || '復元に失敗しました。', 5000);
                    }
                } catch (err) {
                    showToast('error', '❌ JSON 解析エラー', '無効な JSON バックアップファイルです。', 5000);
                } finally {
                    btnImportBackup.disabled = false;
                    btnImportBackup.textContent = '適用・復元';
                }
            };
            reader.readAsText(file);
        });
    }

    // =========================================================================
    // Operation Guide & Glossary Modal Setup
    // =========================================================================
    const guideModal = document.getElementById('guide-modal');
    const btnOpenGuideModal = document.getElementById('btn-open-guide-modal');
    const openGuideBtnSidebar = document.getElementById('open-guide-btn-sidebar');
    const closeGuideModalBtn = document.getElementById('close-guide-modal-btn');
    const closeGuideModalFooterBtn = document.getElementById('close-guide-modal-footer-btn');

    // 操作ガイドの画面を、指定したタブで開く。
    function openGuideModal(defaultTab = 'guide-tab-basics') {
        if (!guideModal) return;
        guideModal.style.display = 'flex';
        switchGuideTab(defaultTab);
    }

    // 操作ガイドの画面を閉じる。
    function closeGuideModal() {
        if (!guideModal) return;
        guideModal.style.display = 'none';
    }

    // 操作ガイドのタブを切り替える。
    function switchGuideTab(targetTabId) {
        if (!guideModal) return;
        const tabBtns = guideModal.querySelectorAll('[data-guide-tab]');
        const tabContents = guideModal.querySelectorAll('.guide-tab-content');
        tabBtns.forEach(btn => {
            btn.classList.toggle('active', btn.dataset.guideTab === targetTabId);
        });
        tabContents.forEach(content => {
            content.style.display = (content.id === targetTabId) ? 'block' : 'none';
        });
    }

    if (btnOpenGuideModal) btnOpenGuideModal.addEventListener('click', () => openGuideModal());
    if (openGuideBtnSidebar) openGuideBtnSidebar.addEventListener('click', () => openGuideModal());
    if (closeGuideModalBtn) closeGuideModalBtn.addEventListener('click', closeGuideModal);
    if (closeGuideModalFooterBtn) closeGuideModalFooterBtn.addEventListener('click', closeGuideModal);
    if (guideModal) {
        // 画面の外側 (暗い部分) を押したら閉じる。中身を押したときは閉じない
        guideModal.addEventListener('click', (e) => {
            if (e.target === guideModal) closeGuideModal();
        });
        guideModal.querySelectorAll('[data-guide-tab]').forEach(btn => {
            // 使い方の画面のタブの切り替え
            btn.addEventListener('click', () => {
                switchGuideTab(btn.dataset.guideTab);
            });
        });
    }

    // =========================================================================
    // Log Retention Presets & Manual Cleanup
    // =========================================================================
    const retentionPresets = document.querySelectorAll('.btn-retention-preset');
    const logRetentionInp = document.getElementById('modal-config-log-retention');
    if (retentionPresets.length > 0 && logRetentionInp) {
        retentionPresets.forEach(btn => {
            // 保存日数の「30 日」などのボタン: 入力欄に日数を入れて、押したボタンを強調する。保存は「保存」ボタンで行う
            btn.addEventListener('click', () => {
                const days = btn.dataset.days;
                logRetentionInp.value = days;
                retentionPresets.forEach(b => b.classList.remove('active'));
                btn.classList.add('active');
            });
        });

        // 日数を手で入力したときは、同じ日数のボタンだけを強調する
        logRetentionInp.addEventListener('input', () => {
            const currentVal = logRetentionInp.value;
            retentionPresets.forEach(b => {
                b.classList.toggle('active', b.dataset.days === currentVal);
            });
        });
    }

    const btnManualCleanup = document.getElementById('btn-manual-cleanup-reports');
    const manualCleanupStatus = document.getElementById('manual-cleanup-status');
    if (btnManualCleanup) {
        // 古いレポートの手動削除: 確認のあと /api/system/cleanup-reports を呼ぶ。動作中のセッションはサーバーが残す
        btnManualCleanup.addEventListener('click', async () => {
            const daysText = logRetentionInp ? logRetentionInp.value : '30';
            const daysProblem = describeNumberProblem('保持日数', daysText, 0, 365, true);
            if (daysProblem) {
                showToast('warning', '⚠ 保持日数', daysProblem, 5000);
                return;
            }
            const days = Number(daysText);
            const confirmMsg = days > 0
                ? `${days} 日以上前の過去レポートフォルダを削除しますか？\n（現在実行中のセッションは保護されます）`
                : `保持日数が「無期限」のため、30 日以上前の過去レポートフォルダを削除します。\nすべて残しておきたいときは「キャンセル」を押してください。`;
            if (!confirm(confirmMsg)) return;

            btnManualCleanup.disabled = true;
            btnManualCleanup.innerHTML = '<span>⏳</span> クリーンアップ実行中...';
            if (manualCleanupStatus) manualCleanupStatus.textContent = 'スキャン＆削除中...';

            try {
                const res = await fetch('/api/system/cleanup-reports', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ retentionDays: days })
                });
                const data = await res.json();
                if (res.ok && data.status === 'success') {
                    const msg = data.deletedCount > 0
                        ? `${data.deletedCount} 件の古いセッションを削除し、${data.freedMb} MB を解放しました。`
                        : `削除対象の古いレポートはありませんでした（ディスクは正常です）。`;
                    showToast('info', '🧹 クリーンアップ完了', msg, 5000);
                    if (manualCleanupStatus) manualCleanupStatus.textContent = `完了: ${msg}`;
                } else {
                    showToast('error', '❌ エラー', data.error || 'クリーンアップ処理に失敗しました。', 5000);
                    if (manualCleanupStatus) manualCleanupStatus.textContent = 'エラーが発生しました。';
                }
            } catch (err) {
                showToast('error', '❌ 通信エラー', 'サーバーとの通信に失敗しました。', 5000);
                if (manualCleanupStatus) manualCleanupStatus.textContent = '通信エラー';
            } finally {
                btnManualCleanup.disabled = false;
                btnManualCleanup.innerHTML = '<span>🧹</span> 今すぐ古いレポートをクリーンアップ';
            }
        });
    }

    // ── 「画面を閉じても監視を続ける」の切り替え (サイドバー) ──
    // サイドバーに置く理由: 「ログ記録 (CSV)」と同じく、監視の進め方そのものを決める設定で、いつでも今の状態が見えるようにするため。
    // 今の設定から、ボタンの状態と説明の文を決める。
    // 入力: config = /api/config の内容 (autoShutdownOnDisconnect と autoShutdownEnvName を使う)
    // 結果: { keep (監視を続けるか), locked (環境変数で決められていて変えられないか), note (説明の文) }
    // 画面には textContent と title で入れるので、escapeHTML は要らない。テストは tests/app-functions.check.js
    function describeScreenCloseSetting(config) {
        const keep = config.autoShutdownOnDisconnect !== true;
        const envName = config.autoShutdownEnvName || '';
        const note = keep
            ? '画面を閉じても、記録と通知は続きます。開き直すときは Start-Monitor.bat をダブルクリックします。監視を終えるときは「🛑 監視終了＆報告書」か、黒い画面で Enter キーを押します。'
            : '画面を閉じると、約 10 秒後に監視も終わります（記録と点検報告書は保存されます）。';
        return { keep, locked: envName !== '', note: envName ? `環境変数 ${envName} で決められているため、ここでは変えられません。${note}` : note };
    }

    // 上の内容をボタンに反映する。設定を読み込んだあと (fetchConfig) と、切り替えたあとに呼ぶ
    function updateKeepMonitoringUI(config) {
        const btn = document.getElementById('keep-monitoring-toggle-btn');
        if (!btn) return;
        const state = describeScreenCloseSetting(config);
        btn.textContent = state.keep ? 'ON' : 'OFF';
        btn.style.background = state.keep ? 'var(--toggle-on-bg)' : '#4b5563';
        btn.style.color = state.keep ? '#ffffff' : '#d1d5db';
        btn.style.border = 'none';
        btn.style.opacity = state.locked ? '0.6' : '1';
        btn.disabled = state.locked;
        const row = document.getElementById('keep-monitoring-row');
        if (row) row.title = state.note;
    }

    const keepMonitoringToggleBtn = document.getElementById('keep-monitoring-toggle-btn');
    if (keepMonitoringToggleBtn) {
        // 押すたびに切り替えて保存する。表示は、サーバーが返した実際の値に合わせる
        // (先に表示だけ変えると、保存できなかったときに「続く」と思い込んだまま画面を閉じてしまうため)
        keepMonitoringToggleBtn.addEventListener('click', async () => {
            keepMonitoringToggleBtn.disabled = true;
            try {
                const res = await fetch('/api/config', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ autoShutdownOnDisconnect: systemConfig.autoShutdownOnDisconnect !== true })
                });
                if (res.ok) {
                    systemConfig.autoShutdownOnDisconnect = (await res.json()).autoShutdownOnDisconnect === true;
                    const state = describeScreenCloseSetting(systemConfig);
                    showToast('info', state.keep ? '画面を閉じても監視を続けます' : '画面を閉じると監視も終わります', state.note, 8000);
                } else {
                    await showConfigSaveFailure(res);
                    await fetchConfig();   // ファイルに保存できなくても、動作中の設定は変わっていることがあるので、読み直して合わせる
                }
            } catch (err) {
                console.error('Failed to save the screen close setting:', err);
                showToast('error', '設定を変更できませんでした', 'サーバーとの通信に失敗しました。もう一度押してください。');
            } finally {
                updateKeepMonitoringUI(systemConfig);
            }
        });
    }

    // Logging Toggle Button in Sidebar
    if (loggingToggleBtn) {
        // CSV 記録の ON/OFF: 先に表示を変えてから保存する。保存に失敗したら理由を表示する
        loggingToggleBtn.addEventListener('click', async () => {
            const newLogging = !isLoggingEnabled;
            updateLoggingToggleUI(newLogging);
            systemConfig.loggingEnabled = newLogging;
            const res = await fetch('/api/config', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ loggingEnabled: newLogging })
            });
            if (!res.ok) {
                await showConfigSaveFailure(res);
                return;
            }
            showToast('info', '📝 ログ記録設定', `CSVログ記録を ${newLogging ? 'ON' : 'OFF'} に設定しました。`, 2500);
        });
    }

    // 遅延の警告の基準値を変更して保存する。
    function applyLatencyThreshold() {
        const val = parseFloat(threshLatencyEl.value);
        if (isNaN(val) || val < 0) {
            threshLatencyEl.value = 100;
        }
        // Reset all cooldowns so new threshold takes effect immediately
        Object.keys(alertCooldowns).forEach(ip => {
            if (alertCooldowns[ip]) alertCooldowns[ip].latency = 0;
        });
        saveConfig();
        showToast('info',
            '✅ 遅延アラート閾値を更新しました',
            `新しい閾値: ${threshLatencyEl.value} ms`,
            3500
        );
    }

    // Global Config
    const configPingSizeInput = document.getElementById('config-ping-size');
    const configPingSizeHint = document.getElementById('config-ping-size-hint');
    const configPollIntervalInput = document.getElementById('config-poll-interval');
    const highFreqTargetContainer  = document.getElementById('highfreq-target-container');
    const highFreqTargetSelect1    = document.getElementById('highfreq-target-select-1');
    const highFreqTargetSelect2    = document.getElementById('highfreq-target-select-2');
    const configOutageThresh1 = document.getElementById('config-outage-thresh1');
    const configOutageThresh2 = document.getElementById('config-outage-thresh2');

    // 超高頻度モードのときだけ対象の選択欄を出す。
    function updateHighFreqUI() {
        if (!configPollIntervalInput || !highFreqTargetContainer) return;
        const isUltra = (parseInt(configPollIntervalInput.value) <= 100);
        highFreqTargetContainer.style.display = isUltra ? 'block' : 'none';
        if (isUltra) {
            const ip1 = highFreqTargetSelect1 ? highFreqTargetSelect1.value : '';
            const ip2 = highFreqTargetSelect2 ? highFreqTargetSelect2.value : '';
            const currentlySelectedIps = [ip1, ip2].filter(Boolean).join(',');
            populateHighFreqTargetDropdown(currentlySelectedIps);
        }
    }

    // 監視の間隔などの基本の設定をサーバーへ保存する。超高頻度モードとの切り替えのときは、カードの表示も作り直す。
    async function saveConfig() {
        if (!configPingSizeInput || !configPollIntervalInput) return;
        
        const newInterval = parseInt(configPollIntervalInput.value) || 1000;
        const isCurrentlyUltra = ultraHighFreqActive;
        const isNewUltra = newInterval <= 100;

        // ※ 超高頻度モードは「対象機器を0.1秒・その他を5秒」で監視し続ける方式で、他の機器を一時停止しない。
        //   そのため以前ここで行っていた「全機器の監視ON/OFF状態の退避」と、通常モードへ戻すときの「復元」は削除した
        //   (復元が残っていたため、超高頻度モード中に⏸/▶で切り替えた監視状態が、通常モードに戻すと元に戻されていた)
        try { localStorage.removeItem('preUltraHighFreqEnabledState'); } catch (e) {}

        // Collect up to 2 IPs from the two separate dropdowns
        const isUltra = isNewUltra;
        const ip1 = (highFreqTargetSelect1 && isUltra) ? (highFreqTargetSelect1.value || '') : '';
        const ip2 = (highFreqTargetSelect2 && isUltra) ? (highFreqTargetSelect2.value || '') : '';
        const highFreqIps = [ip1, ip2]
            .filter(v => v)                    // remove empty
            .filter((v, i, a) => a.indexOf(v) === i) // deduplicate (avoid same IP twice)
            .join(',');
        const payload = {
            pingDataSize:      parseInt(configPingSizeInput.value) || 1,
            pollInterval:      newInterval,
            loggingEnabled:    isLoggingEnabled,
            highFreqTargetIps: highFreqIps,
            latencyThreshMs:   parseInt(threshLatencyEl ? threshLatencyEl.value : 100) || 100,
            outageThresh1Ms:   parseInt(configOutageThresh1 ? configOutageThresh1.value : 600) || 600,
            outageThresh2Ms:   parseInt(configOutageThresh2 ? configOutageThresh2.value : 5000) || 5000
        };
        try {
            const res = await fetch('/api/config', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });
            if (res.ok) {
                // このページが持つ設定も、保存したあとの値にする (グラフの点の数などが、古い設定のままにならないように)
                systemConfig = { ...systemConfig, ...(await res.json()) };
                const displayInterval = payload.pollInterval < 1000
                    ? `${payload.pollInterval}ms`
                    : `${(payload.pollInterval / 1000).toFixed(1)}s`;
                let msg = `Pingデータ: ${payload.pingDataSize} bytes, 間隔: ${displayInterval}, ログ: ${payload.loggingEnabled ? 'ON' : 'OFF'}`;
                if (payload.pollInterval <= 100) msg += ` | 対象: ${highFreqIps || '(未選択)'}`;
                showToast('info', '✅ 設定を保存しました', msg, 3500);
                if (payload.pollInterval <= 100 && !highFreqIps) {
                    showToast('warning', '⚠ 超高頻度モード', '対象①から少なくとも1台選択してください。', 4000);
                }

                // Sync ultra-high-freq state immediately for dashboard Paused display
                updateUltraHighFreqState(payload.pollInterval, highFreqIps);

                // 超高頻度モードから戻るときは機器一覧を読み直して、カード表示 (対象機器のみ → 全機器) を作り直す
                if (isCurrentlyUltra && !isNewUltra) {
                    await fetchDevices();
                } else {
                    renderDeviceGrid();
                }

                startStatusLoop(payload.pollInterval);
            } else {
                await showConfigSaveFailure(res);
            }
        } catch (err) {
            console.error('Failed to save config:', err);
        }
    }

    if (configPingSizeInput) {
        // 入力欄を選んでいる間だけ、Ping のサイズの説明を出す
        configPingSizeInput.addEventListener('focus', () => {
            if (configPingSizeHint) configPingSizeHint.style.display = 'block';
        });
        // 入力欄から離れたら説明を消して保存する
        configPingSizeInput.addEventListener('blur', () => {
            if (configPingSizeHint) configPingSizeHint.style.display = 'none';
            saveConfig();
        });
        // Enter でも「入力欄から離れた」ことにして、上の保存の処理を動かす
        configPingSizeInput.addEventListener('keydown', (e) => {
            if (e.key === 'Enter') {
                e.preventDefault();
                configPingSizeInput.blur();
            }
        });
    }

    if (configPollIntervalInput) {
        // 監視の間隔を変えたらすぐ保存する。0.1 秒以下は負荷が高いので、対象の機器を選ぶよう知らせる
        configPollIntervalInput.addEventListener('change', () => {
            updateHighFreqUI();
            if (parseInt(configPollIntervalInput.value) <= 100) {
                showToast('warning', '⚡ 超高頻度モード', '0.1s間隔での監視は高負荷です。対象①・②から最大2台選択してください。', 5000);
            }
            saveConfig();
        });
    }
    // Update high-freq targets immediately when either dropdown changes
    if (highFreqTargetSelect1) {
        // 高頻度で監視する機器を変えたらすぐ保存する
        highFreqTargetSelect1.addEventListener('change', () => { saveConfig(); });
    }
    if (highFreqTargetSelect2) {
        // 同上 (2 台目)
        highFreqTargetSelect2.addEventListener('change', () => { saveConfig(); });
    }

    // ── Outage threshold inputs: confirm on Enter/Tab/blur ──────────────────
    [configOutageThresh1, configOutageThresh2].forEach((el, idx) => {
        if (!el) return;
        // 断のしきい値: 入力欄から離れたら、範囲内の値に直して保存する (サーバー側の範囲と同じ。1 つ目は 100〜60000、2 つ目は 100〜600000 ms)
        el.addEventListener('blur', () => {
            const min = idx === 0 ? 100 : 100;
            const max = idx === 0 ? 60000 : 600000;
            const def = idx === 0 ? 600 : 5000;
            let v = parseInt(el.value);
            if (isNaN(v) || v < min) v = (v <= 0 ? def : min);
            if (v > max) v = max;
            el.value = v;
            saveConfig();
        });
        // Enter や Tab でも「入力欄から離れた」ことにして、上の保存の処理を動かす
        el.addEventListener('keydown', (e) => {
            if (e.key === 'Enter' || e.key === 'Tab') {
                e.preventDefault();
                el.blur();
            }
        });
    });

    fetchConfig();


    // Image & Connection Inputs
    const devImageType = document.getElementById('dev-image-type');
    const devImageUploadContainer = document.getElementById('dev-image-upload-container');
    const devImageFile = document.getElementById('dev-image-file');
    const devImageUrl = document.getElementById('dev-image-url');
    const devConnectedTo = document.getElementById('dev-connected-to');
    const devConnectedTo2 = document.getElementById('dev-connected-to-2');

    // Predefined Icons SVGs
    const PREDEFINED_ICONS = {
        router: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><rect x="2" y="10" width="32" height="16" rx="3" stroke="#94a3b8" stroke-width="2" fill="none"/><line x1="8" y1="18" x2="12" y2="18" stroke="#3b82f6" stroke-width="2"/><line x1="16" y1="18" x2="20" y2="18" stroke="#3b82f6" stroke-width="2"/><line x1="24" y1="18" x2="28" y2="18" stroke="#3b82f6" stroke-width="2"/><circle cx="6" cy="14" r="1.5" fill="#10b981"/></svg>`,
        ap: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><circle cx="18" cy="28" r="3" fill="#94a3b8"/><path d="M10 20a11 11 0 0 1 16 0M6 15a17 17 0 0 1 24 0M14 24a5 5 0 0 1 8 0" stroke="#94a3b8" stroke-width="2" stroke-linecap="round" fill="none"/></svg>`,
        bridge: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><line x1="6" y1="28" x2="6" y2="12" stroke="#94a3b8" stroke-width="2" stroke-linecap="round"/><circle cx="6" cy="10" r="2" fill="#3b82f6"/><line x1="30" y1="28" x2="30" y2="12" stroke="#94a3b8" stroke-width="2" stroke-linecap="round"/><circle cx="30" cy="10" r="2" fill="#3b82f6"/><path d="M11 12a8 8 0 0 1 14 0" stroke="#94a3b8" stroke-width="2" stroke-dasharray="2 2" fill="none" stroke-linecap="round"/><path d="M14 16a4 4 0 0 1 8 0" stroke="#94a3b8" stroke-width="2" stroke-dasharray="1 1" fill="none" stroke-linecap="round"/><line x1="4" y1="28" x2="32" y2="28" stroke="#94a3b8" stroke-width="2" stroke-linecap="round"/></svg>`,
        camera: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><path d="M6 10h16a4 4 0 0 1 4 4v8a4 4 0 0 1-4 4H6a4 4 0 0 1-4-4v-8a4 4 0 0 1 4-4z" stroke="#94a3b8" stroke-width="2" fill="none"/><circle cx="14" cy="18" r="4" stroke="#94a3b8" stroke-width="2" fill="none"/><path d="M26 14l6-4v16l-6-4" stroke="#94a3b8" stroke-width="2" stroke-linejoin="round" fill="none"/></svg>`,
        server: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><rect x="4" y="4" width="28" height="8" rx="2" stroke="#94a3b8" stroke-width="2" fill="none"/><rect x="4" y="14" width="28" height="8" rx="2" stroke="#94a3b8" stroke-width="2" fill="none"/><rect x="4" y="24" width="28" height="8" rx="2" stroke="#94a3b8" stroke-width="2" fill="none"/><circle cx="8" cy="8" r="1.5" fill="#10b981"/><circle cx="8" cy="18" r="1.5" fill="#10b981"/><circle cx="8" cy="28" r="1.5" fill="#10b981"/></svg>`,
        decoder: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><rect x="4" y="8" width="28" height="20" rx="3" stroke="#94a3b8" stroke-width="2" fill="none"/><polygon points="12,14 24,18 12,22" fill="#3b82f6"/><line x1="8" y1="22" x2="10" y2="22" stroke="#10b981" stroke-width="2" stroke-linecap="round"/><circle cx="26" cy="12" r="1.5" fill="#10b981"/><circle cx="29" cy="12" r="1.5" fill="#3b82f6"/><line x1="8" y1="24" x2="16" y2="24" stroke="#94a3b8" stroke-width="1.5" stroke-linecap="round"/><line x1="20" y1="24" x2="28" y2="24" stroke="#94a3b8" stroke-width="1.5" stroke-linecap="round"/></svg>`,
        pc: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><rect x="4" y="6" width="28" height="18" rx="2" stroke="#94a3b8" stroke-width="2" fill="none"/><path d="M12 24l-2 6h16l-2-6" stroke="#94a3b8" stroke-width="2" fill="none"/><line x1="8" y1="30" x2="28" y2="30" stroke="#94a3b8" stroke-width="2"/></svg>`,
        controller: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><path d="M8 10h20a4 4 0 0 1 4 4v10a4 4 0 0 1-4 4H8a4 4 0 0 1-4-4V14a4 4 0 0 1 4-4z" stroke="#94a3b8" stroke-width="2" fill="none"/><path d="M9 16h4M11 14v4" stroke="#94a3b8" stroke-width="2" stroke-linecap="round"/><circle cx="23" cy="16" r="2" fill="#ef4444"/><circle cx="27" cy="16" r="2" fill="#3b82f6"/></svg>`,
        cloud: `<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 36 36"><path d="M18 10a8 8 0 0 1 7.5 5.3 6.5 6.5 0 0 1 4.5 6.2c0 3.6-2.9 6.5-6.5 6.5H11A7 7 0 0 1 11 14a8 8 0 0 1 7-4z" stroke="#94a3b8" stroke-width="2" stroke-linejoin="round" fill="none"/></svg>`
    };

    let devices = [];

    // ── IP アドレスのない機器 (スイッチングハブ・PoE ハブ) ─────────────────────────
    // 【しくみ】サーバーの GET /api/devices が、機器の一覧 (devices) と一緒に hubs を返す (fetchDevices で受け取る)。
    //   1 台分の形: { id, name, kind, group, connectedTo, memo, x, y }
    //   id は "hub_" + 16 けたの英数字。機器の親 (connectedTo) には、IP アドレスの代わりにこの id が入る。
    //   kind は "switch" (スイッチングハブ)・"poe" (PoE ハブ)・"poeplus" (PoE+ ハブ)。
    //   ports はポート数 (1〜256)。null なら数を決めていない (つなげる数に上限なし)。
    //   ハブは Ping で見張らないので、ダッシュボードのカードや遅延のグラフには出さず、
    //   構成図・管理画面の「IP のない機器」・「親の機器」の選択肢にだけ出す。
    // 【構成図での扱い】構成図の処理は、機器を「ip を名前 (id) にした点」として扱っている。そこで hubToTopologyItem で
    //   ハブを同じ形 (ip = ハブの id) に直し、機器と並べて描く (getTopologyItems)。こうすると、グループの枠・線・
    //   位置の保存・経路の強調を、機器と同じ処理で扱える。ハブかどうかは isHub で見分ける。
    // 【変更するときの注意】項目の名前はサーバー (Server.ps1 の ConvertTo-HubList) と合わせること。
    let hubs = [];
    // 止まった場所の推定で「原因の可能性」があるハブの id。状態が届くたびに updateSuspectedHubs で作り直す。
    // 線の色を決める処理 (getEdgeStyle) は 1 秒に何十回も呼ばれるので、そのたびに計算せず、この結果を使う
    let suspectedHubIds = new Set();
    // 種類を増やすときは、サーバーの Test-HubKind (Server.ps1) と index.html の選択肢 (#hub-kind) も合わせて直すこと
    const HUB_KIND_LABELS = { switch: 'スイッチングハブ', poe: 'PoE ハブ', poeplus: 'PoE+ ハブ' };

    // 文字が IP のない機器 (ハブ) の id かどうか。形はサーバーの Test-HubId (PingEngine.psm1) と同じにすること
    function isHubId(id) {
        return typeof id === 'string' && /^hub_[0-9a-f]{16}$/.test(id);
    }

    // ハブの種類の表示名。知らない種類は「スイッチングハブ」として出す (サーバーも知らない種類は switch にする)
    function getHubKindLabel(kind) {
        return HUB_KIND_LABELS[kind] || HUB_KIND_LABELS.switch;
    }

    // ハブを、構成図の処理が扱う「機器と同じ形」に直す。ip にハブの id を入れるのは、構成図の点の名前に使うため。
    // 結果は新しいオブジェクト。位置を変えるときは、この結果ではなく rememberTopologyPosition で元の hubs を直すこと
    function hubToTopologyItem(h) {
        return {
            ip: h.id,
            name: h.name || '',
            group: h.group || '',
            connectedTo: h.connectedTo || '',
            x: h.x,
            y: h.y,
            image: 'hub',
            enabled: true,
            isHub: true,
            hubKind: h.kind,
            hubPorts: (typeof h.ports === 'number') ? h.ports : null,   // 機器の port (TCP 監視のポート番号) と混ざらない名前にしている
            memo: h.memo || '',
            hub: h
        };
    }

    // ── ハブのポートの数え方 ─────────────────────────────────────────
    // ケーブル 1 本がポートを 1 つ使うとみなし、「上の機器への線 (ハブの親の数)」と
    // 「下の機器やハブからの線 (このハブを親にしているものの数)」を足す。一時停止中の機器も数える (ケーブルはつながっているため)。
    // サーバーの Get-HubPortsUsed (Server.ps1) と同じ数え方。変えるときは両方を直すこと。テストは tests/app-functions.check.js
    // 入力: hubId = ハブの id、deviceList / hubList = 機器とハブの一覧、excludeId = 数えないもの (つなぎ直そうとしている機器かハブ)、
    //       parentCount = ハブの親の数 (省略すると今の登録の数)
    // 結果: 使っているポートの数
    function countHubPortsUsed(hubId, deviceList, hubList, excludeId = '', parentCount = null) {
        const hasParent = (text, id) => String(text || '').split(',').map(p => p.trim()).includes(id);
        let count = 0;
        (deviceList || []).forEach(d => {
            if (excludeId && d.ip === excludeId) return;
            if (hasParent(d.connectedTo, hubId)) count++;
        });
        let self = null;
        (hubList || []).forEach(h => {
            if (!h) return;
            if (h.id === hubId) self = h;
            if (excludeId && h.id === excludeId) return;
            if (hasParent(h.connectedTo, hubId)) count++;
        });
        if (parentCount !== null && parentCount !== undefined) {
            count += parentCount;
        } else if (self) {
            count += String(self.connectedTo || '').split(',').map(p => p.trim()).filter(p => p).length;
        }
        return count;
    }

    // 機器かハブ (childId) の親を newParentIds にしたとき、ポートが足りないハブがあれば理由の文を返す (足りれば '')。
    // 確かめること (サーバーの Get-HubPortProblem / Get-HubRecordProblem と同じ):
    //   1. 親にしたハブ (ポート数を決めたもの) に、もう 1 本つなぐ空きがあるか
    //   2. つなぐ側がハブなら、そのハブ自身のポート (上の線の数 + 下につながっている数) が足りるか
    // 画面で先に確かめるのは、断られる前に「空きがない」と知らせるため。最後に決めるのはサーバー。
    // テストは tests/app-functions.check.js
    function getHubLinkPortError(childId, newParentIds, deviceList, hubList) {
        const list = hubList || [];
        for (const p of (newParentIds || [])) {
            const hub = list.find(h => h && h.id === p);
            if (!hub || typeof hub.ports !== 'number') continue;
            const used = countHubPortsUsed(p, deviceList, list, childId);
            if (used + 1 > hub.ports) {
                return `「${hub.name}」のポートに空きがありません (${hub.ports} ポートのうち ${used} ポートを使っています)。ほかの線を外すか、ハブのポート数を見直してください`;
            }
        }
        const selfHub = list.find(h => h && h.id === childId);
        if (selfHub && typeof selfHub.ports === 'number') {
            const used = countHubPortsUsed(childId, deviceList, list, '', (newParentIds || []).length);
            if (used > selfHub.ports) {
                return `「${selfHub.name}」のポートに空きがありません (${selfHub.ports} ポート)。ほかの線を外すか、ハブのポート数を見直してください`;
            }
        }
        return '';
    }

    // ハブの上につながることが多い機器の種類 (アイコン)。planTopologyLink が、まだ上の機器が無いハブの上下を決めるのに使う
    const TOPO_UPPER_IMAGES = ['cloud', 'router', 'switch'];

    // ── リンク追加で、どちらを上 (親)・どちらを下 (子) にするかを決める ─────────────────
    // 【目的】構成図で fromId から toId へ線を引いたとき、どちらの connectedTo に何を入れて保存するかを決める。
    //   画面の部品には触らず、保存もしない (addEdge が、この結果を使って保存する)。
    // 【入力】fromId / toId = 線を引き始めた点と引いた先 (機器の IP かハブの id)、deviceList / hubList = 今の一覧
    // 【結果】{ error, already, childId, parentId, parents }
    //   引けるとき: error は ''。childId (下) の親を parents (今の親 + parentId) にして保存すればよい
    //   引けないとき: error に画面へ出す理由。already が true なら、もうつながっているだけ (失敗ではない)
    // 【なぜ必要か】以前は「引き始めた側が下、引いた先が上」と決まっていて、上の機器が 2 つあると、いちばん古い線を
    //   黙って消していた。ハブから機器へ引くと機器がハブの「上」になるため、5 ポートのハブでも 3 本ほどで頭打ちになり、
    //   次の線を引くたびに前の線が消えていた。線には矢印が無いので、利用者には引く向きが大事だとわからなかった。
    // 【決まり】
    //   1. 機器とハブ: 引く向きは関係なく、機器をハブの下にする。次のどちらかのときだけ、機器をハブの上にする
    //      - ハブにまだ上の機器が無く、機器がルーター / スイッチかクラウド (TOPO_UPPER_IMAGES)
    //      - その機器が、すでにハブの上のほうにいる (下にすると親子が輪になるため)
    //      種類のわからない機器を下にする理由: 上にすると、その機器が止まったときにハブの下の機器の通知まで止めてしまう。
    //        下にするほうは、間違っていても通知が止まらないので安全なため。
    //   2. ハブとハブ: 上のほうにいるハブを上にする。決まらないときは、上の機器があるほうを上に、それも同じなら 3 と同じ
    //   3. 機器と機器: これまでどおり、引き始めた側が下、引いた先が上 (無線では、ルーターの絵の機器が AP の下に付くこともあり、
    //      種類からは決められないため)
    //   上の機器は 2 つまで。足せないときは、古い線を消さずに断る。
    // 【変更するときの注意】
    //   - 登録の無い親 (消した機器など) は線が描かれず、利用者が外せないので、「2 つまで」に数えず、保存するときにも残さない。
    //     一時停止中の機器は登録があるので、線が描かれなくても数える (理由の文に名前を出して、気づけるようにしている)。
    //   - 最後に決めるのはサーバー (親の数・ポートの空き・ハブの輪)。画面で先に確かめるのは、わかりやすく知らせるため。
    //   - テストは tests/app-functions.check.js
    function planTopologyLink(fromId, toId, deviceList, hubList) {
        const maxParents = 2;
        const find = id => isHubId(id) ? (hubList || []).find(h => h && h.id === id) : (deviceList || []).find(d => d.ip === id);
        const label = id => {
            const item = find(id);
            return `「${(item && item.name) || id}」`;
        };
        const parentsOf = id => {
            const item = find(id);
            return String((item && item.connectedTo) || '').split(',').map(p => p.trim())
                .filter((p, i, all) => p && all.indexOf(p) === i && find(p));
        };
        // upperId が lowerId の上のほうにいるか (親を順にたどる。輪になっていても止まるよう、一度たどったものは二度たどらない)
        const isAbove = (upperId, lowerId) => {
            const seen = new Set();
            const queue = parentsOf(lowerId);
            while (queue.length > 0) {
                const id = queue.shift();
                if (id === upperId) return true;
                if (seen.has(id)) continue;
                seen.add(id);
                queue.push(...parentsOf(id));
            }
            return false;
        };
        const refuse = (error, already = false) => ({ error, already, childId: '', parentId: '', parents: [] });

        if (!find(fromId) || !find(toId)) return refuse('つなごうとした機器が見つかりません。画面を開き直してください');
        if (fromId === toId) return refuse('同じ機器どうしはつなげません');
        if (parentsOf(fromId).includes(toId) || parentsOf(toId).includes(fromId)) {
            return refuse(`${label(fromId)}と${label(toId)}は、すでにつながっています`, true);
        }

        let childId = fromId;
        let parentId = toId;
        let byDragDirection = false;   // 引いた向きで上下を決めたか (断るときの説明に使う)
        if (isHubId(fromId) !== isHubId(toId)) {
            const hubId = isHubId(fromId) ? fromId : toId;
            const deviceId = isHubId(fromId) ? toId : fromId;
            const isUpperKind = TOPO_UPPER_IMAGES.includes(String(find(deviceId).image || '').toLowerCase());
            const deviceIsUpper = isAbove(deviceId, hubId) || (isUpperKind && parentsOf(hubId).length === 0 && !isAbove(hubId, deviceId));
            childId = deviceIsUpper ? hubId : deviceId;
            parentId = deviceIsUpper ? deviceId : hubId;
        } else if (isHubId(fromId)) {
            const fromHasUpper = parentsOf(fromId).length > 0;
            const toHasUpper = parentsOf(toId).length > 0;
            const fromIsUpper = isAbove(fromId, toId) || (!isAbove(toId, fromId) && fromHasUpper && !toHasUpper);
            if (fromIsUpper) { childId = toId; parentId = fromId; }
            byDragDirection = !isAbove(fromId, toId) && !isAbove(toId, fromId) && fromHasUpper === toHasUpper;
        } else {
            byDragDirection = true;
        }

        const current = parentsOf(childId);
        if (current.length >= maxParents) {
            return refuse(`${label(childId)}の上の機器は ${maxParents} つまでです (今は ${current.map(label).join('と')})。`
                + '先に「✖ リンク削除」か、管理画面の編集で、どれかを外してください'
                + (byDragDirection ? '。上下が逆のときは、下の機器から上の機器へドラッグしてください' : ''));
        }
        const parents = current.concat([parentId]);
        const portError = getHubLinkPortError(childId, parents, deviceList, hubList);
        if (portError) return refuse(portError);
        return { error: '', already: false, childId, parentId, parents };
    }

    // 構成図に描くもの (監視中の機器 + ハブ) の一覧。activeDevices には監視中の機器 (一時停止中を除く) を渡す
    function getTopologyItems(activeDevices) {
        return activeDevices.concat(hubs.map(hubToTopologyItem));
    }

    // 構成図の点の名前 (機器の IP かハブの id) から、機器 (devices の 1 件) か、ハブ (hubToTopologyItem の形) を探す
    function findTopologyItem(id) {
        if (isHubId(id)) {
            const h = hubs.find(x => x.id === id);
            return h ? hubToTopologyItem(h) : null;
        }
        return devices.find(d => d.ip === id) || null;
    }

    // 構成図で動かした位置を、画面の中の一覧 (devices / hubs) にも覚えておく (作り直したときに元の位置へ戻らないように)
    function rememberTopologyPosition(id, x, y) {
        const target = isHubId(id) ? hubs.find(h => h.id === id) : devices.find(d => d.ip === id);
        if (target) {
            target.x = x;
            target.y = y;
        }
    }

    // 親の一覧のうち、ハブを「ハブの上の IP のある機器」に置き換えて返す。
    // 例: ['hub_…'] でハブの親が 10.0.0.1 なら ['10.0.0.1']。ハブの親がまたハブなら、さらに上へたどる。
    // 上に IP のある機器がいないハブからは何も出てこない。ハブの一覧に無い値 (IP など) はそのまま返す。
    // 親子のつながりが輪になっていても止まらないよう、一度たどったハブは二度たどらない。
    // サーバーの Resolve-ParentDeviceIps (PingEngine.psm1) と同じ決まり。変えるときは両方を直すこと。
    // テストは tests/app-functions.check.js
    function resolveParentDeviceIps(parentIds, hubList) {
        const hubMap = new Map();
        (hubList || []).forEach(h => { if (h && h.id) hubMap.set(h.id, h); });
        const result = [];
        const visited = new Set();
        const queue = (parentIds || []).map(p => String(p).trim()).filter(p => p);
        while (queue.length > 0) {
            const id = queue.shift();
            if (hubMap.has(id)) {
                if (visited.has(id)) continue;
                visited.add(id);
                String(hubMap.get(id).connectedTo || '').split(',').map(p => p.trim()).filter(p => p).forEach(p => queue.push(p));
            } else if (!result.includes(id)) {
                result.push(id);
            }
        }
        return result;
    }

    // ── 止まった場所の推定 ───────────────────────────────────────────
    // 【目的】ハブは見張れないが、「ハブの下の機器がまとめて止まり、ハブの上の機器は動いている」なら、
    //   ハブ (またはハブまわりの配線・電源) が原因の可能性が高い。そのハブを構成図で赤く示す。
    // 【入力】deviceList = 機器の一覧 (devices)、hubList = ハブの一覧 (hubs)、statusData = /api/status の結果 (IP → 状態)
    // 【結果】原因の可能性があるハブの id の配列
    // 【決まり (利用者と決めた仕様)】
    //   1. ハブの「すぐ下の IP のある機器」を数える。間にハブだけをはさんでつながる機器も含める
    //      (ハブ → ハブ → カメラ のカメラ)。IP のある機器の、さらに下の機器は数えない。
    //      一時停止中の機器と、まだ状態がわからない機器は数えない。
    //   2. 数えた機器が 2 台以上で、すべて止まっている (Failed / Error / Offline)。
    //      1 台だけのときは、その機器自身の故障と見分けがつかないので推定しない。
    //   3. ハブの上の IP のある機器 (resolveParentDeviceIps) のうち、1 台でも動いている (Success / Warning)。
    //      上に機器が登録されていないハブは推定しない (上が動いているかを確かめられないため。
    //      監視している PC 自身のネットワークが切れたときに、すべてのハブが赤くならないようにする意味もある)。
    //   ハブの下にさらにハブがあり、どちらも条件に合うときは両方を出す (どちらが原因かは見分けられないため)。
    // 【変更するときの注意】画面に出すだけの推定で、通知は増やさない (止まった機器の通知はこれまでどおり届くため)。
    //   テストは tests/app-functions.check.js
    function computeSuspectedHubs(deviceList, hubList, statusData) {
        const DOWN = ['Failed', 'Error', 'Offline'];
        const UP = ['Success', 'Warning'];
        const split = s => (typeof s === 'string' ? s.split(',').map(p => p.trim()).filter(p => p) : []);
        const stateOf = ip => {
            const s = statusData ? statusData[ip] : null;
            return (s && typeof s.status === 'string') ? s.status : '';
        };
        // 親 → 子の一覧 (子は機器かハブ)
        const childrenOf = new Map();
        const addChild = (parentId, child) => {
            if (!childrenOf.has(parentId)) childrenOf.set(parentId, []);
            childrenOf.get(parentId).push(child);
        };
        (deviceList || []).forEach(d => split(d.connectedTo).forEach(p => addChild(p, { id: d.ip, device: d })));
        (hubList || []).forEach(h => split(h.connectedTo).forEach(p => addChild(p, { id: h.id, device: null })));

        const result = [];
        (hubList || []).forEach(h => {
            // 1. すぐ下の IP のある機器を集める (下のハブは通り抜ける)
            const below = [];
            const seen = new Set([h.id]);
            const queue = [h.id];
            while (queue.length > 0) {
                const current = queue.shift();
                (childrenOf.get(current) || []).forEach(c => {
                    if (seen.has(c.id)) return;
                    seen.add(c.id);
                    if (c.device) below.push(c.device); else queue.push(c.id);
                });
            }
            const counted = below.filter(d => d.enabled !== false && stateOf(d.ip) !== '');
            // 2. 2 台以上が、すべて止まっている
            if (counted.length < 2) return;
            if (!counted.every(d => DOWN.includes(stateOf(d.ip)))) return;
            // 3. 上の機器が 1 台でも動いている
            const upstream = resolveParentDeviceIps(split(h.connectedTo), hubList);
            if (!upstream.some(ip => UP.includes(stateOf(ip)))) return;
            result.push(h.id);
        });
        return result;
    }

    // 推定の結果 (suspectedHubIds) を、今の状態から作り直す。状態が届いたとき・構成図を作るときに呼ぶ
    function updateSuspectedHubs() {
        suspectedHubIds = new Set(computeSuspectedHubs(devices, hubs, window.lastStatusData));
    }

    // 構成図のハブの絵 (SVG)。大きさと文字の位置は機器の絵 (createNodeSvg) に合わせ、並べたときにそろうようにしている。
    // 見張っていない機器だとわかるよう、枠を点線にして色を薄くする。原因の可能性があるときは、赤い点線と「原因の可能性」の文字にする。
    // 入力: name = 表示名、kind = 種類 ("switch" / "poe" / "poeplus")、isSuspected = 原因の可能性があるか、
    //       portsUsed / portsTotal = 使っているポートの数とポート数 (ポート数を決めていなければ portsTotal は null)
    //       ポート数を決めているときは、種類の横に「5/8」のように出す。超えているとき (取り込んだ設定など) は赤で出す
    // 変更するときの注意: 文字は必ず escapeXml を通すこと (名前に < や & が入っても絵が壊れないように)
    function createHubNodeSvg(name, kind, isSuspected, portsUsed = null, portsTotal = null) {
        const isDay = document.documentElement.getAttribute('data-theme') === 'day';
        const gray = isDay ? '#64748b' : '#94a3b8';
        const red = isDay ? '#dc2626' : '#f87171';
        const stroke = isSuspected ? red : gray;
        const cardBg = isSuspected
            ? (isDay ? 'rgba(220, 38, 38, 0.08)' : 'rgba(239, 68, 68, 0.15)')
            : (isDay ? 'rgba(255, 255, 255, 0.55)' : 'rgba(30, 41, 59, 0.35)');
        const circleFill = isDay ? '#e2e8f0' : '#1e293b';
        const nameColor = isDay ? '#0f172a' : '#f8fafc';
        const iconColor = isSuspected ? red : (isDay ? '#334155' : '#cbd5e1');
        const safeName = escapeXml(truncateByWidth(name || '', 18));
        const hasPorts = typeof portsTotal === 'number';
        const overPorts = hasPorts && typeof portsUsed === 'number' && portsUsed > portsTotal;
        const safeKind = escapeXml(getHubKindLabel(kind) + (hasPorts ? ` ・ ${portsUsed}/${portsTotal}` : ''));
        const kindColor = overPorts ? red : gray;
        // ハブの絵: 横長の箱にポートの四角を 4 つ。PoE ハブと PoE+ ハブは上に電気のしるし (稲妻) を足し、
        // PoE+ ハブは稲妻の右に「+」を付けて、PoE ハブと見分けられるようにする
        const boltColor = isSuspected ? red : '#f59e0b';
        const bolt = (kind === 'poe' || kind === 'poeplus')
            ? `<path d="M20 1 L14 9 H18 L16 15 L23 6 H19 Z" fill="${boltColor}"/>`
                + (kind === 'poeplus' ? `<path d="M27 3 V11 M23 7 H31" stroke="${boltColor}" stroke-width="2.2" stroke-linecap="round"/>` : '')
            : '';
        const icon = `${bolt}<rect x="2" y="15" width="32" height="15" rx="2" stroke="${iconColor}" stroke-width="2" fill="none"/>`
            + [6, 13, 20, 27].map(px => `<rect x="${px}" y="20" width="4" height="5" fill="${iconColor}"/>`).join('');
        // 「原因の可能性」は、カードの上の端 (y=57) に出す。
        // なぜ下ではないか: 構成図の線の真ん中の札 (OFFLINE など) は、親子の間隔 (階層ツリー整列で 240) の半分の所に出る。
        //   それは、この絵ではちょうど下の端の文字 (y=150 前後) の位置になり、大事な知らせが札に隠れてしまうため。
        //   下の端には、隠れても困らない「IP なし・見張りなし」を出す。
        const topText = isSuspected
            ? `<text x="60" y="57" font-family="'Inter', sans-serif" font-size="10.5" font-weight="bold" fill="${red}" text-anchor="middle">⚠ 原因の可能性</text>`
            : '';
        return `
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="175" viewBox="0 0 120 175">
            <rect x="8" y="42" width="104" height="131" rx="12" fill="${cardBg}" stroke="${stroke}" stroke-width="${isSuspected ? 2.5 : 1.5}" stroke-dasharray="6 4" />
            ${topText}
            <circle cx="60" cy="86" r="23" fill="${circleFill}" stroke="${stroke}" stroke-width="3" stroke-dasharray="5 4"/>
            <g transform="translate(42, 68)">${icon}</g>
            <text x="60" y="125" font-family="'Inter', sans-serif" font-size="11" font-weight="bold" fill="${nameColor}" text-anchor="middle">${safeName}</text>
            <text x="60" y="138" font-family="'Inter', sans-serif" font-size="9" fill="${kindColor}" text-anchor="middle">${safeKind}</text>
            <text x="60" y="154" font-family="'Inter', sans-serif" font-size="9.5" fill="${gray}" text-anchor="middle">IP なし・見張りなし</text>
        </svg>
        `;
    }

    // 構成図のハブの点 (vis-network に渡す形) の、絵と説明の文字を作る。構成図を作るとき・状態を更新するときの共通の処理
    // 説明の文字 (マウスを乗せると出る) は escapeXml を通す (機器の説明 updateTopologyStatus と同じ扱い)
    function buildHubNodeVisual(item, isSuspected) {
        // 使っているポートの数は、機器とハブの今の一覧から数える (線を足したり外したりすると、次の更新で絵も変わる)
        const portsUsed = countHubPortsUsed(item.ip, devices, hubs);
        const svgUrl = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(createHubNodeSvg(item.name, item.hubKind, isSuspected, portsUsed, item.hubPorts));
        const lines = [
            item.name,
            `種類: ${getHubKindLabel(item.hubKind)}`,
            item.hubPorts !== null
                ? `ポート: ${portsUsed} / ${item.hubPorts} 使用中${portsUsed > item.hubPorts ? ' (ポート数を超えています)' : ''}`
                : `ポート: ${portsUsed} 本つながっています (ポート数は未設定)`,
            'IP アドレスなし (Ping で見張っていない機器)',
            `Group: ${item.group || 'Ungrouped'}`
        ];
        if (item.memo) lines.push(`メモ: ${item.memo}`);
        if (isSuspected) lines.push('⚠ 下の機器がすべて止まっていて、上の機器は動いています。このハブ (または、まわりの配線・電源) が原因の可能性があります');
        return { svgUrl, title: escapeXml(lines.join('\n')) };
    }

    // 構成図の点の親 (connectedTo) を変えて保存する。リンクの追加・削除の共通の処理
    // 入力: item = 機器 (devices の 1 件) かハブ (hubToTopologyItem の形)、connectedTo = 新しい親 (「,」区切り)
    // 結果: fetch の応答 (呼ぶ側で res.ok を見る)
    // 機器は /api/device/edit、ハブは /api/hub/edit で送る。どちらも「送らない項目は空になる」ので、今の値をすべて送ること
    async function saveTopologyParents(item, connectedTo) {
        if (item.isHub) {
            const h = item.hub;
            // ポート数も必ず送る (送らないと「決めていない」に戻ってしまう)
            return fetch('/api/hub/edit', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ id: h.id, name: h.name, kind: h.kind, ports: (typeof h.ports === 'number') ? h.ports : '', group: h.group || '', memo: h.memo || '', connectedTo })
            });
        }
        return fetch('/api/device/edit', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
                oldIp: item.ip,
                newIp: item.ip,
                name: item.name || '',
                group: item.group || '',
                community: item.community || 'public',
                enabled: item.enabled !== false,
                image: item.image || '',
                connectedTo
            })
        });
    }

    // 「親の機器」の選択欄に、選べる機器とハブを入れる。
    // 入力: sel = select の要素、excludeId = 選べなくするもの (編集中の機器の IP かハブの id)、
    //       emptyLabel = 「なし」の選択肢の文字
    // 機器は監視中のものだけ (今までと同じ)。ハブは「IP のない機器」のまとまり (optgroup) に分けて出す。
    // 文字は textContent で入れるので、escapeHTML は要らない (HTML として読まれない)
    function fillParentOptions(sel, excludeId, emptyLabel) {
        sel.innerHTML = '';
        sel.appendChild(new Option(emptyLabel, ''));
        devices.forEach(d => {
            if (d.ip !== excludeId && d.enabled !== false) {
                sel.appendChild(new Option(d.name && d.name !== d.ip ? `${d.name} (${d.ip})` : d.ip, d.ip));
            }
        });
        const hubChoices = hubs.filter(h => h.id !== excludeId);
        if (hubChoices.length > 0) {
            const grp = document.createElement('optgroup');
            grp.label = 'IP のない機器 (ハブ)';
            hubChoices.forEach(h => {
                // ポートに空きの無いハブは、選べなくして「空きなし」と添える。
                // 編集中の機器が前からつながっているハブは、その線を数えないので選べたままになる (getHubLinkPortError)
                const full = getHubLinkPortError(excludeId, [h.id], devices, hubs) !== '';
                const portText = (typeof h.ports === 'number') ? ` ${countHubPortsUsed(h.id, devices, hubs)}/${h.ports}` : '';
                const opt = new Option(`${h.name} (${getHubKindLabel(h.kind)}${portText})${full ? ' — 空きなし' : ''}`, h.id);
                opt.disabled = full;
                grp.appendChild(opt);
            });
            sel.appendChild(grp);
        }
    }

    // 【一時停止中の親を、選択肢から消さない】
    // 目的: 機器の今の親が一時停止中で「親の選択肢」に無いとき、その親の選択肢を足して選べるようにする。
    // 入力: sel = 親の選択欄、parentId = 今の親 (機器の IP かハブの id。空なら何もしない)、deviceList = 機器の一覧
    // 結果: なし (sel に「— 一時停止中」の選択肢が 1 つ増えることがある)。このあと sel.value = parentId とすれば、その親が選ばれる
    // なぜ必要か: fillParentOptions は「監視中の機器」だけを選択肢に入れる。親が一時停止中だと選択肢に無いため、
    //   sel.value を入れても「なし」のままになり、名前だけ直して保存しても、親とのつながりが消えてしまう。
    // 登録されている機器だけを足す理由: 消したハブや機器は、サーバーがほかの機器の親からも外している。
    //   画面に残っていた古い選択を足し直すと、保存したときに、もう無い親を書き戻してしまうため。
    // 変更するときの注意: 新しく親を選ぶときの選択肢は増やさない (一時停止中の機器を新しい親にはしない、という今の決まりは変えない)
    function keepParentOption(sel, parentId, deviceList) {
        if (!sel || !parentId) return;
        if (Array.from(sel.options).some(o => o.value === parentId)) return;
        const dev = deviceList.find(d => d.ip === parentId);
        // 監視中の機器が選択肢に無いのは、編集中の機器自身として外したときだけなので、足さない
        if (!dev || dev.enabled !== false) return;
        const label = dev.name && dev.name !== dev.ip ? `${dev.name} (${dev.ip})` : dev.ip;
        sel.appendChild(new Option(`${label} — 一時停止中`, parentId));
    }

    let latencyHistory = {};
    let timeHistory = {};
    let statusHistory = {}; // ヒートマップ用: 各サンプル時点のステータス (Success / Warning / Failed ...)

    // 遅延グラフの保持期間: 更新間隔にかかわらず約30秒分を保持する
    // (0.1秒更新でも15点=1.5秒で消えてしまわないように点数を間隔から算出)
    const HISTORY_WINDOW_MS = 30000;
    const HEATMAP_BAR_COUNT = 15;
    // 画面の更新間隔の下限: 0.1秒監視でもサーバーへの状態問い合わせは0.2秒ごとに抑え、
    // サーバー (1窓口で順番に処理) が問い合わせで埋まって止まるのを防ぐ
    // ※ Ping自体は0.1秒ごとに行われ、ロス率・瞬断の判定もサーバー側で0.1秒単位のまま
    const UI_MIN_REFRESH_MS = 200;
    // グラフに残す点の数を、更新の間隔から決める。間隔が変わってもグラフの時間の幅が同じくらいになるようにするため。
    function getHistoryLength() {
        const iv = Math.max(UI_MIN_REFRESH_MS, parseInt(systemConfig.pollInterval) || 1000);
        return Math.min(300, Math.max(15, Math.ceil(HISTORY_WINDOW_MS / iv)));
    }
    // 履歴配列を生成し、更新間隔の変更に合わせて長さを調整する (配列参照は維持)
    function ensureHistory(ip) {
        const len = getHistoryLength();
        if (!latencyHistory[ip]) {
            latencyHistory[ip] = Array(len).fill(null);
            timeHistory[ip] = Array(len).fill('');
            statusHistory[ip] = Array(len).fill(null);
            return;
        }
        if (!statusHistory[ip]) statusHistory[ip] = Array(latencyHistory[ip].length).fill(null);
        const lh = latencyHistory[ip], th = timeHistory[ip], sh = statusHistory[ip];
        while (lh.length > len) lh.shift();
        while (th.length > len) th.shift();
        while (sh.length > len) sh.shift();
        while (lh.length < len) lh.unshift(null);
        while (th.length < len) th.unshift('');
        while (sh.length < len) sh.unshift(null);
    }
    // 1回分の状態をグラフ用の履歴に追加する (古い値は押し出す)
    function pushLatencyHistory(ip, data) {
        ensureHistory(ip);
        // 警告 (遅延・揺らぎ) 中も応答があれば値を描画し、無応答のみ空白にする
        const hasLatency = (data.status === "Success" || data.status === "Warning") && data.latency !== null && data.latency !== undefined;
        latencyHistory[ip].push(hasLatency ? data.latency : null);
        latencyHistory[ip].shift();
        statusHistory[ip].push(data.status || null);
        statusHistory[ip].shift();
        const now = new Date();
        timeHistory[ip].push(`${now.getHours().toString().padStart(2,'0')}:${now.getMinutes().toString().padStart(2,'0')}:${now.getSeconds().toString().padStart(2,'0')}`);
        timeHistory[ip].shift();
    }
    let latencyStats = {}; // { ip: { min: Number|null, max: Number|null } }
    let charts = {};
    let dashboardUnifiedChart = null;

    // Topology network references
    let networkInstance = null;
    let nodesDataSet = null;
    let edgesDataSet = null;
    window.topologyPhysicsEnabled = true;
    let isLinkMode = false;
    let isUnlinkMode = false;
    let topologyLatencyChart = null;
    let activeTraceHops = [];
    let flowAnimationProgress = 0;
    let flowAnimationId = null;
    let animationFxEnabled = (localStorage.getItem('ndm_topo_fx') !== 'false');
    let isTheaterMode = false;
    let traceHighlightedNodes = new Set();
    let traceHighlightedEdges = new Set();

    // 経路の調査 (traceroute) の結果の欄を描く。
    function renderTracePanel(status = 'loading') {
        const panel = document.getElementById('topo-trace-panel');
        const list = document.getElementById('topo-trace-list');
        const statusEl = document.getElementById('topo-trace-status');
        if (!panel || !list) return;

        panel.style.display = 'block';
        list.innerHTML = '';

        if (status === 'loading') {
            if (statusEl) {
                statusEl.textContent = '追跡中...';
                statusEl.style.background = 'rgba(59, 130, 246, 0.2)';
                statusEl.style.color = 'var(--text-blue-strong)';
            }
            list.innerHTML = '<div style="color: var(--text-muted); padding: 10px; text-align: center; font-size: 0.8rem;">ルートを解析しています...</div>';
            return;
        }

        if (statusEl) {
            statusEl.textContent = '完了';
            statusEl.style.background = 'rgba(34, 197, 94, 0.2)';
            statusEl.style.color = 'var(--text-lime)';
        }

        if (status === 'error') {
            if (statusEl) {
                statusEl.textContent = '失敗';
                statusEl.style.background = 'rgba(239, 68, 68, 0.2)';
                statusEl.style.color = 'var(--text-red)';
            }
            list.innerHTML = '<div style="color: var(--error); padding: 10px; text-align: center; font-size: 0.8rem;">経路を調べられませんでした</div>';
            return;
        }

        if (status === 'unreached' && statusEl) {
            statusEl.textContent = '未到達';
            statusEl.style.background = 'rgba(245, 158, 11, 0.2)';
            statusEl.style.color = 'var(--text-amber-strong)';
        }

        if (activeTraceHops.length === 0) {
            list.innerHTML = '<div style="color: var(--error); padding: 10px; text-align: center; font-size: 0.8rem;">ルートが見つかりませんでした</div>';
            return;
        }

        activeTraceHops.forEach((hop, index) => {
            const ip = typeof hop === 'string' ? hop : hop.ip;
            const latency = typeof hop === 'object' ? hop.latency : '';
            
            const dev = ip ? devices.find(d => d.ip === ip) : null;
            const name = dev ? (dev.name || ip) : (ip || '応答なし');
            const isLocal = ip === 'local';

            const safeIp = escapeHTML(ip || '* * *');
            const safeName = escapeHTML(isLocal ? 'このPC（監視サーバー）' : name);
            const safeLatency = escapeHTML(latency);

            const item = document.createElement('div');
            item.style.cssText = `
                display: flex;
                align-items: center;
                gap: 8px;
                padding: 6px 10px;
                background: var(--lift-03);
                border-radius: 6px;
                border-left: 3px solid ${index === activeTraceHops.length - 1 ? '#ef4444' : '#3b82f6'};
            `;

            item.innerHTML = `
                <div style="font-weight: 700; color: var(--text-muted); width: 14px; font-size: 0.8rem;">${index + 1}</div>
                <div style="flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;">
                    <div style="font-weight: 600; color: var(--text-main); font-size: 0.8rem;">${safeName}</div>
                    <div style="font-size: 0.72rem; color: var(--text-muted);">${isLocal ? 'Localhost' : safeIp}</div>
                </div>
                ${safeLatency ? `<div style="font-size: 0.78rem; color: var(--primary); font-weight: 600;">${safeLatency}</div>` : ''}
            `;
            list.appendChild(item);
        });
    }

    // 機器までの経路を調べて、一覧と構成図に表示する
    let traceRequestSeq = 0;
    // 機器までの経路を調べて、構成図に重ねて表示する。
    // 連続で実行されたとき、古い結果で上書きしないよう、番号 (traceRequestSeq) で新しい要求だけを反映する。
    async function startRouteTrace(targetIp) {
        const seq = ++traceRequestSeq;
        activeTraceHops = [];
        computeFullTracePath();
        renderTracePanel('loading');
        const titleEl = document.getElementById('topo-trace-target');
        if (titleEl) {
            const dev = devices.find(d => d.ip === targetIp);
            titleEl.textContent = dev ? `${dev.name || targetIp} (${targetIp})` : targetIp;
        }
        if (networkInstance) networkInstance.redraw();
        try {
            const res = await fetch(`/api/traceroute?target=${encodeURIComponent(targetIp)}`);
            const data = await res.json();
            if (seq !== traceRequestSeq) return;   // 途中で別の機器のトレースを始めたら、古い結果は使わない
            if (!res.ok) throw new Error(data.error || 'traceroute failed');
            activeTraceHops = [{ ip: 'local', latency: '' }, ...(Array.isArray(data.hops) ? data.hops : [])];
            computeFullTracePath();
            renderTracePanel(data.reached ? 'done' : 'unreached');
            focusOnTracePath();
            if (networkInstance) networkInstance.redraw();
        } catch (err) {
            if (seq !== traceRequestSeq) return;
            console.warn('Route trace failed:', err);
            activeTraceHops = [];
            renderTracePanel('error');
        }
    }

    // 経路の表示を消す。番号を進めるので、実行中の調査の結果が後から届いても反映されない。
    function clearRouteTrace() {
        traceRequestSeq++;
        activeTraceHops = [];
        computeFullTracePath();
        const panel = document.getElementById('topo-trace-panel');
        if (panel) panel.style.display = 'none';
        if (networkInstance) networkInstance.redraw();
    }

    const traceCloseBtn = document.getElementById('topo-trace-close');
    if (traceCloseBtn) traceCloseBtn.addEventListener('click', clearRouteTrace);

    // 構成図の表示を、経路の範囲が画面に収まるように動かす。
    function focusOnTracePath() {
        if (!networkInstance || traceHighlightedNodes.size === 0) return;
        const nodesToFit = Array.from(traceHighlightedNodes);
        networkInstance.fit({
            nodes: nodesToFit,
            animation: {
                duration: 1000,
                easingFunction: 'easeInOutQuad'
            }
        });
    }

    // Theme Mode Toggle Logic
    const themeToggleBtn = document.getElementById('theme-toggle-btn');
    const themeIcon = document.getElementById('theme-icon');
    const themeText = document.getElementById('theme-text');

    // デイモードとナイトモードを切り替えて、ブラウザに記憶する。
    function applyTheme(theme) {
        document.documentElement.setAttribute('data-theme', theme);
        localStorage.setItem('theme', theme);
        
        if (themeIcon && themeText) {
            if (theme === 'day') {
                themeIcon.textContent = '☀️';
                themeText.textContent = 'デイ';
            } else {
                themeIcon.textContent = '🌙';
                themeText.textContent = 'ナイト';
            }
        }
        
        // Update any existing charts
        const isDay = (theme === 'day');
        const tickColor = isDay ? '#1e293b' : '#cbd5e1';
        const gridColor = isDay ? 'rgba(15, 23, 42, 0.25)' : 'rgba(255, 255, 255, 0.30)';
        const borderColor = isDay ? 'rgba(15, 23, 42, 0.6)' : 'rgba(255, 255, 255, 0.55)';
        const legendColor = isDay ? '#0f172a' : '#e2e8f0';
        
        for (const groupName in charts) {
            const chart = charts[groupName];
            if (chart) {
                if (chart.options.scales.x) {
                    if (chart.options.scales.x.ticks) chart.options.scales.x.ticks.color = tickColor;
                    if (chart.options.scales.x.grid) chart.options.scales.x.grid.color = gridColor;
                    if (chart.options.scales.x.border) chart.options.scales.x.border.color = borderColor;
                }
                if (chart.options.scales.y) {
                    if (chart.options.scales.y.ticks) chart.options.scales.y.ticks.color = tickColor;
                    if (chart.options.scales.y.grid) chart.options.scales.y.grid.color = gridColor;
                    if (chart.options.scales.y.border) chart.options.scales.y.border.color = borderColor;
                }
                if (chart.options.plugins && chart.options.plugins.legend && chart.options.plugins.legend.labels) {
                    chart.options.plugins.legend.labels.color = legendColor;
                }
                chart.update('none');
            }
        }

        // ダッシュボード統合グラフも配色を切り替える (デイモードで目盛りが見えなくなるのを防止)
        if (dashboardUnifiedChart) {
            ['x', 'y'].forEach(axis => {
                const sc = dashboardUnifiedChart.options.scales[axis];
                if (!sc) return;
                if (sc.ticks) sc.ticks.color = tickColor;
                if (sc.grid) sc.grid.color = gridColor;
                if (sc.border) sc.border.color = borderColor;
            });
            const lg = dashboardUnifiedChart.options.plugins && dashboardUnifiedChart.options.plugins.legend;
            if (lg && lg.labels) lg.labels.color = legendColor;
            dashboardUnifiedChart.update('none');
        }

        if (topologyLatencyChart) {
            if (topologyLatencyChart.options.scales.x) {
                if (topologyLatencyChart.options.scales.x.ticks) topologyLatencyChart.options.scales.x.ticks.color = tickColor;
                if (topologyLatencyChart.options.scales.x.grid) topologyLatencyChart.options.scales.x.grid.color = gridColor;
                if (topologyLatencyChart.options.scales.x.border) topologyLatencyChart.options.scales.x.border.color = borderColor;
            }
            if (topologyLatencyChart.options.scales.y) {
                if (topologyLatencyChart.options.scales.y.ticks) topologyLatencyChart.options.scales.y.ticks.color = tickColor;
                if (topologyLatencyChart.options.scales.y.grid) topologyLatencyChart.options.scales.y.grid.color = gridColor;
                if (topologyLatencyChart.options.scales.y.border) topologyLatencyChart.options.scales.y.border.color = borderColor;
            }
            if (topologyLatencyChart.options.plugins && topologyLatencyChart.options.plugins.legend && topologyLatencyChart.options.plugins.legend.labels) {
                topologyLatencyChart.options.plugins.legend.labels.color = legendColor;
            }
            topologyLatencyChart.update('none');
        }

        // Re-initialize topology so SVGs and backgrounds update
        if (typeof initTopology === 'function') {
            initTopology();
        }
    }

    // Toggle click handler
    if (themeToggleBtn) {
        // 昼と夜の表示を切り替える
        themeToggleBtn.addEventListener('click', () => {
            const currentTheme = document.documentElement.getAttribute('data-theme') || 'night';
            const newTheme = currentTheme === 'day' ? 'night' : 'day';
            applyTheme(newTheme);
        });
    }

    // Init theme on load
    const savedTheme = localStorage.getItem('theme') || 'night';
    applyTheme(savedTheme);



    // 構成図の「線でつなぐ」操作を終える。
    function deactivateLinkMode() {
        isLinkMode = false;
        if (networkInstance) {
            networkInstance.disableEditMode();
        }
        const linkBtn = document.getElementById('topo-link-btn');
        if (linkBtn) {
            linkBtn.classList.remove('link-active');
            linkBtn.textContent = '🔗 リンク追加';
        }
        const modeText = document.getElementById('topo-mode-text');
        if (modeText && !isUnlinkMode) {
            modeText.classList.add('hidden');
            modeText.style.display = 'none';
        }
    }

    // 構成図の「リンク削除」の操作を終える。
    function deactivateUnlinkMode() {
        isUnlinkMode = false;
        const unlinkBtn = document.getElementById('topo-unlink-btn');
        if (unlinkBtn) {
            unlinkBtn.classList.remove('unlink-active');
            unlinkBtn.textContent = '✖ リンク削除';
        }
        const modeText = document.getElementById('topo-mode-text');
        if (modeText && !isLinkMode) {
            modeText.classList.add('hidden');
            modeText.style.display = 'none';
        }
    }

    // 構成図の編集の操作をすべて終える。同時に 2 つの操作が動かないようにするため。
    function deactivateAllModes() {
        deactivateLinkMode();
        deactivateUnlinkMode();
    }

    // 構成図の線の上を流れる光の動きを始める。構成図が見えないときは、負荷を下げるために動かさない。
    function startFlowAnimation() {
        if (flowAnimationId) return;
        const viewTopo = document.getElementById('view-topology');
        if (!viewTopo || !viewTopo.classList.contains('active') || document.hidden) {
            return;
        }
        let lastFrameTime = performance.now();
        const FRAME_INTERVAL_MS = 1000 / 30; // ~33.3ms for 30 FPS
        function animate(timestamp) {
            const currentViewTopo = document.getElementById('view-topology');
            if (!currentViewTopo || !currentViewTopo.classList.contains('active') || document.hidden) {
                flowAnimationId = null;
                return;
            }
            const now = timestamp || performance.now();
            const elapsed = now - lastFrameTime;
            if (networkInstance && animationFxEnabled) {
                if (elapsed >= FRAME_INTERVAL_MS) {
                    flowAnimationProgress = (flowAnimationProgress + 0.016) % 1.0;
                    networkInstance.redraw();
                    lastFrameTime = now - (elapsed % FRAME_INTERVAL_MS);
                }
            }
            flowAnimationId = requestAnimationFrame(animate);
        }
        flowAnimationId = requestAnimationFrame(animate);
    }

    // 構成図の光の動きを止める。
    function stopFlowAnimation() {
        if (flowAnimationId) {
            cancelAnimationFrame(flowAnimationId);
            flowAnimationId = null;
        }
    }

    // 線の上の 1 点に光の粒を描く。progress は 0〜1 の進み具合。短すぎる線には描かない。
    function drawCometParticle(ctx, p1, p2, progress, color, isTraced) {
        const dx = p2.x - p1.x;
        const dy = p2.y - p1.y;
        const dist = Math.hypot(dx, dy);
        if (dist < 12) return;

        const ux = dx / dist;
        const uy = dy / dist;

        // Head position
        const hx = p1.x + dx * progress;
        const hy = p1.y + dy * progress;

        // 4 decaying tail segments
        const tailSegments = 4;
        const tailLength = Math.min(26, dist * 0.22);
        const stepDist = tailLength / tailSegments;

        ctx.save();
        for (let s = tailSegments; s >= 1; s--) {
            const segDist = s * stepDist;
            const sx = hx - ux * segDist;
            const sy = hy - uy * segDist;

            const dot = (sx - p1.x) * ux + (sy - p1.y) * uy;
            if (dot < 0 || dot > dist) continue;

            const alpha = (1 - s / (tailSegments + 1)) * 0.45;
            const r = (isTraced ? 5.5 : 4.0) * (1 - s * 0.16);

            ctx.beginPath();
            ctx.arc(sx, sy, Math.max(1, r), 0, 2 * Math.PI);
            ctx.fillStyle = color;
            ctx.globalAlpha = alpha;
            ctx.fill();
        }

        // Glowing head (optimized shadowBlur)
        ctx.globalAlpha = 1.0;
        ctx.beginPath();
        ctx.arc(hx, hy, isTraced ? 5.5 : 4.2, 0, 2 * Math.PI);
        ctx.fillStyle = '#ffffff';
        ctx.shadowColor = color;
        ctx.shadowBlur = isTraced ? 6 : 4;
        ctx.fill();
        ctx.shadowBlur = 0;

        ctx.beginPath();
        ctx.arc(hx, hy, isTraced ? 6.5 : 5.0, 0, 2 * Math.PI);
        ctx.strokeStyle = color;
        ctx.lineWidth = 1.5;
        ctx.stroke();

        ctx.restore();
    }

    // 通信量を短い文字にする (例: 12.3M、450K)。構成図の線の横に出すので、幅を取らない形にしている。
    function formatMbps(m) {
        if (!m || isNaN(m) || m <= 0) return '0M';
        if (m >= 100) return Math.round(m) + 'M';
        if (m >= 1) return m.toFixed(1) + 'M';
        if (m >= 0.01) return (m * 1000 >= 100 ? Math.round(m * 1000) + 'K' : (m * 1000).toFixed(0) + 'K');
        return '0M';
    }

    // 通信量 (Mbps の数値か文字列) を「12.3 Mbps」「350 Kbps」の形にする。
    // 目的: 機器カード・構成図の機器の下・構成図の線の真ん中の 3 か所で、同じ値が同じ桁数で見えるようにする。
    //       以前はカードと機器の下が生の値 (12.35)、線が丸めた値 (12.3M) で、数字が合わないように見えていた。
    // 入力: 数値または "12.35" のような文字列。"-" や "Error" など数字でないものは null を返す (呼び出し側で「-」表示にする)。
    // 変更時の注意: 丸め方は formatMbps に任せている。桁数を変えるときは formatMbps を直せば、3 か所すべてに反映される。
    function formatTrafficRate(value) {
        const n = parseFloat(value);
        if (Number.isNaN(n)) return null;
        return formatMbps(n).replace(/([MK])$/, ' $1bps');
    }

    // 構成図の機器 (ノード) の下に出す文字と、マウスを乗せると出る説明の文字を、機器の状態から作る。
    // 目的: 構成図を最初に描く処理 (initTopology) と 1 秒ごとの更新 (updateTopologyStatus) で同じ文字を出すため。
    //       以前は 2 か所に同じ処理が書かれていて、片方だけ直すと、最初の表示と更新後の表示が食い違うおそれがあった。
    // 入力: statusData = /api/status の 1 台分 (まだ値がなければ null)
    // 結果: { txSvgText, rxSvgText, latencySvgText (機器の下に出す文字), bandwidthText, latencyTooltipText (説明の文字) }。
    //       値がないものは空文字。説明の通信量は丸めずに生の値を出す (詳しい値を確かめたいとき用)。
    function buildNodeStatusTexts(statusData) {
        const texts = { txSvgText: '', rxSvgText: '', bandwidthText: '', latencySvgText: '', latencyTooltipText: '' };
        if (statusData && statusData.tx && statusData.tx !== "-" && statusData.tx !== "Error" && statusData.tx !== "Calc...") {
            // 線の真ん中の数字と同じ丸め方 (formatTrafficRate) にして、機器の下と線の数字をそろえる
            texts.txSvgText = formatTrafficRate(statusData.tx) || '-';
            texts.rxSvgText = formatTrafficRate(statusData.rx) || '0 Mbps';
            texts.bandwidthText = `\n通信量: ↑TX ${statusData.tx} / ↓RX ${statusData.rx} Mbps`;
        }
        if (statusData && (statusData.status === "Success" || statusData.status === "Warning") && statusData.latency !== null && statusData.latency !== undefined) {
            texts.latencySvgText = `${statusData.latency} ms`;
            texts.latencyTooltipText = `\nLatency: ${statusData.latency} ms`;
        } else if (statusData && (statusData.status === "Failed" || statusData.status === "Error")) {
            texts.latencySvgText = 'Offline';
            texts.latencyTooltipText = `\nStatus: Offline`;
        }
        return texts;
    }

    // SVG の中の文字を、だいたいの幅で切り詰める (SVG の文字は自動で折り返したり省略したりできないため)。
    // 全角の文字 (日本語の SSID など) は半角 2 文字分として数える。maxUnits は「半角で何文字分まで入れるか」。
    function truncateByWidth(text, maxUnits) {
        let units = 0, out = '';
        for (const ch of String(text || '')) {
            units += (ch.charCodeAt(0) > 0xff) ? 2 : 1;
            if (units > maxUnits) return out + '…';
            out += ch;
        }
        return out;
    }

    // 機器の種類と接続先から階層を判断して、構成図を木の形に並べ直す。
    async function applyHierarchicalTreeLayout() {
        // 並べるのは、監視中の機器と IP のない機器 (ハブ)。位置の保存 (/api/devices/positions) はハブの id も受け取る
        const activeDevices = getTopologyItems(devices.filter(d => d.enabled !== false));
        if (activeDevices.length === 0 || !networkInstance || !nodesDataSet) return;

        function getBaseTier(d) {
            // ハブはスイッチと同じ段から始める (親が決まっていれば、下の「親の 1 段下」の決まりで下がる)
            if (d.isHub) return 2;
            const img = (d.image || '').toLowerCase();
            const name = (d.name || '').toLowerCase();
            const ip = d.ip || '';

            if (img === 'cloud' || ip === '8.8.8.8') return 0;
            if (img === 'router' || /router|gateway|ルーター|ゲートウェイ|ルータ|gw/i.test(name) || ip.endsWith('.1')) return 0;
            if (img === 'bridge' || /core|コア|l3|distrib/i.test(name)) return 1;
            if (img === 'ap' || img === 'switch' || /ap|switch|sw|hub/i.test(name)) return 2;
            if (img === 'camera' || img === 'decoder' || img === 'controller' || img === 'server' || img === 'pc') return 3;
            return 3;
        }

        const tierMap = {};
        activeDevices.forEach(d => {
            tierMap[d.ip] = getBaseTier(d);
        });

        // Refine tiers using connectedTo (parent -> child)
        for (let pass = 0; pass < 3; pass++) {
            activeDevices.forEach(d => {
                if (d.connectedTo) {
                    const parents = d.connectedTo.split(',').map(p => p.trim()).filter(p => p);
                    parents.forEach(parentIp => {
                        if (tierMap[parentIp] !== undefined) {
                            const minChildTier = Math.min(4, tierMap[parentIp] + 1);
                            if (tierMap[d.ip] < minChildTier) {
                                tierMap[d.ip] = minChildTier;
                            }
                        }
                    });
                }
            });
        }

        const tiers = { 0: [], 1: [], 2: [], 3: [], 4: [] };
        activeDevices.forEach(d => {
            const t = tierMap[d.ip] || 0;
            tiers[t].push(d);
        });

        const tierY = {
            0: -340,
            1: -120,
            2: 120,
            3: 360,
            4: 560
        };

        const payload = [];

        Object.keys(tiers).forEach(tStr => {
            const t = parseInt(tStr, 10);
            const list = tiers[t];
            if (list.length === 0) return;

            list.sort((a, b) => {
                const ga = a.group || '';
                const gb = b.group || '';
                if (ga !== gb) return ga.localeCompare(gb);
                return (a.name || a.ip).localeCompare(b.name || b.ip);
            });

            const count = list.length;
            const spacingX = Math.max(160, Math.min(260, 1400 / Math.max(count, 1)));

            list.forEach((d, idx) => {
                const x = (idx - (count - 1) / 2) * spacingX;
                const y = tierY[t] || (t * 200);
                // 画面の中の一覧 (devices / hubs) の位置も直す。ハブの d は写しなので、rememberTopologyPosition で元を直す
                rememberTopologyPosition(d.ip, x, y);
                payload.push({ ip: d.ip, x, y });
            });
        });

        nodesDataSet.update(payload.map(p => ({ id: p.ip, x: p.x, y: p.y, physics: false })));

        try {
            await fetch('/api/devices/positions', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });
        } catch (e) {
            console.error('Failed to save layout positions:', e);
        }

        // 整列すると機器の位置が大きく変わり、手で決めた枠の大きさは合わなくなる。
        // そのため、すべてのグループの枠を自動の大きさ (中の機器がちょうど収まる大きさ) に戻す。
        // 枠を自動に戻す操作は、利用者と決めた仕様では、この「階層ツリー整列」だけにしている。
        systemConfig.groupFrames = {};
        saveGroupFrames();

        networkInstance.fit({ animation: { duration: 600, easingFunction: 'easeInOutQuad' } });
    }

    // ── 構成図のグループの枠を、手で決めた大きさ ───────────────────────────
    // 【しくみ】枠の大きさは、ふだんは中の機器がちょうど収まる大きさに自動で決まる。
    //   枠の端をドラッグすると、その大きさを systemConfig.groupFrames に覚え、サーバー (config.json) に保存する。
    //   画面の中では { "グループ名": { x, y, w, h } } の形で持つ。x, y は枠の左上、w, h は幅と高さで、どれも構成図の座標。
    //   描くときの決まりは、構成図を作る処理 (initTopology の中の computeGroupRects) にある。
    // 【サーバーとやり取りする形は配列】[{ name: "グループ名", x, y, w, h }, ...]
    //   なぜ配列か: 大文字と小文字だけが違うグループ名 ("Office" と "office" など) を、別のグループとして保存するため。
    //   以前は { "グループ名": {...} } の形で送っていたが、サーバーの PowerShell 5.1 は、大文字と小文字だけが違う
    //   名前が 2 つある JSON を「同じ名前が 2 つある」として読めず、それからはどの枠の保存も失敗していた。
    // 【変更するときの注意】サーバー側の確かめ (Server.ps1 の ConvertTo-GroupFrameList) と項目名を合わせること。

    // サーバーから届いた枠の一覧 (配列) を、画面で使う形 ({ "グループ名": { x, y, w, h } }) に直す。
    // 入力: [{ name, x, y, w, h }] の配列。古い形 ({ "グループ名": {...} }) が来たときは、その中身を写して使う。
    // 結果: 新しいオブジェクト。名前の無い項目や、形が違う値は捨てる。テストは tests/app-functions.check.js
    function groupFramesFromServer(raw) {
        const result = {};
        if (Array.isArray(raw)) {
            raw.forEach(f => {
                if (f && typeof f.name === 'string' && f.name !== '') {
                    result[f.name] = { x: f.x, y: f.y, w: f.w, h: f.h };
                }
            });
        } else if (raw && typeof raw === 'object') {
            Object.keys(raw).forEach(name => { result[name] = raw[name]; });
        }
        return result;
    }

    // 画面で使う形の枠の一覧を、サーバーへ送る形 (配列 [{ name, x, y, w, h }]) に直す。
    function groupFramesToList(frames) {
        return Object.keys(frames || {}).map(name => {
            const f = frames[name] || {};
            return { name, x: f.x, y: f.y, w: f.w, h: f.h };
        });
    }

    // 手で決めた枠の一覧を返す。まだ無いとき (古い config.json など) は空の一覧を用意して返す。
    // サーバーから読み込んだ直後は配列なので、ここで画面で使う形に直す (systemConfig を読み直したときも同じ)。
    function getGroupFrames() {
        const frames = systemConfig.groupFrames;
        if (Array.isArray(frames)) {
            systemConfig.groupFrames = groupFramesFromServer(frames);
        } else if (!frames || typeof frames !== 'object') {
            systemConfig.groupFrames = {};
        }
        return systemConfig.groupFrames;
    }

    // 手で決めた枠の一覧を、サーバーに保存する。
    // 入力: なし (systemConfig.groupFrames を送る)  結果: なし。失敗したときは画面の右上にお知らせを出す。
    // 今ある機器のグループの枠だけを送る。グループの名前を変えたり、機器を消したりしたあとの
    // 古い枠が、config.json に残り続けないようにするため (サーバーは届いた一覧で丸ごと置き換える)。
    async function saveGroupFrames() {
        const frames = getGroupFrames();
        // IP のない機器 (ハブ) だけのグループの枠も残す
        const liveGroups = new Set(devices.map(d => d.group || 'Ungrouped').concat(hubs.map(h => h.group || 'Ungrouped')));
        const toSave = {};
        Object.keys(frames).forEach(name => {
            if (liveGroups.has(name)) toSave[name] = frames[name];
        });
        systemConfig.groupFrames = toSave;
        try {
            const res = await fetch('/api/topology/group-frames', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                // 配列で送る (上の【サーバーとやり取りする形は配列】を参照)
                body: JSON.stringify({ frames: groupFramesToList(toSave) })
            });
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
        } catch (e) {
            console.error('Failed to save group frames:', e);
            showToast('error', '枠の大きさを保存できませんでした', '今の画面では変更したままですが、開き直すと元の大きさに戻ります。');
        }
    }

    // 構成図を画面いっぱいに広げる表示を切り替える。
    function toggleTheaterMode() {
        const topoLayout = document.querySelector('.topology-layout');
        const fsBtn = document.getElementById('topo-fullscreen-btn');
        if (!topoLayout) return;

        isTheaterMode = !isTheaterMode;
        if (isTheaterMode) {
            topoLayout.classList.add('theater-mode');
            if (fsBtn) {
                fsBtn.textContent = '🖥️ 通常表示';
                fsBtn.classList.add('topo-btn-theater-active');
            }
        } else {
            topoLayout.classList.remove('theater-mode');
            if (fsBtn) {
                fsBtn.textContent = '🖥️ シアターモード';
                fsBtn.classList.remove('topo-btn-theater-active');
            }
        }

        // 表示の大きさが変わったあと、少し待ってから構成図を描き直して全体が入るようにする
        setTimeout(() => {
            if (networkInstance) {
                networkInstance.redraw();
                networkInstance.fit();
            }
        }, 150);
    }

    // 構成図の光の動きの ON / OFF を切り替えて記憶する。
    function toggleAnimationFx() {
        animationFxEnabled = !animationFxEnabled;
        localStorage.setItem('ndm_topo_fx', animationFxEnabled ? 'true' : 'false');
        updateFxButtonState();
        if (animationFxEnabled) {
            startFlowAnimation();
        }
        if (networkInstance) {
            networkInstance.redraw();
        }
    }

    // 光の動きのボタンの表示を、今の状態に合わせる。
    function updateFxButtonState() {
        const fxBtn = document.getElementById('topo-fx-toggle-btn');
        if (!fxBtn) return;
        if (animationFxEnabled) {
            fxBtn.textContent = '⚡ FX: ON';
            fxBtn.classList.add('topo-btn-fx-on');
            fxBtn.classList.remove('topo-btn-fx-off');
            fxBtn.title = 'アニメーションFX 有効 (彗星粒子・レーダー波紋 ON)';
        } else {
            fxBtn.textContent = '⚡ FX: OFF';
            fxBtn.classList.remove('topo-btn-fx-on');
            fxBtn.classList.add('topo-btn-fx-off');
            fxBtn.title = 'アニメーションFX 無効 (静止描画モード)';
        }
    }

    // 構成図の全画面表示は Esc でも終われるようにする
    document.addEventListener('keydown', (e) => {
        if (e.key === 'Escape' && isTheaterMode) {
            toggleTheaterMode();
        }
    });

    // その線が調査した経路に含まれるかを返す。線の向きはどちらでもよい。
    function isTraceEdge(fromIp, toIp) {
        return traceHighlightedEdges.has(`edge-${fromIp}-${toIp}`) || 
               traceHighlightedEdges.has(`edge-${toIp}-${fromIp}`);
    }

    // 経路の各地点の間を構成図の線でたどって、強調する機器と線を求める。
    function computeFullTracePath() {
        traceHighlightedNodes.clear();
        traceHighlightedEdges.clear();

        if (activeTraceHops.length < 2) return;

        // ホップの一覧から IP だけを取り出す (応答がなかった区間は IP なし)
        const hopIps = activeTraceHops.map(hop => (typeof hop === 'string' ? hop : hop.ip)).filter(Boolean);
        const activeDevices = devices.filter(d => d.enabled !== false);
        // つながりの表には IP のない機器 (ハブ) も入れる。経路の調査 (traceroute) はハブを見つけられないが、
        // 地点と地点の間を構成図の線でたどるときにハブを通るので、通り道のハブも一緒に光る
        const topoItems = getTopologyItems(activeDevices);
        const deviceIpMap = new Map();
        topoItems.forEach(d => deviceIpMap.set(d.ip, d));

        const adj = {};
        topoItems.forEach(d => {
            adj[d.ip] = [];
        });

        topoItems.forEach(d => {
            if (d.connectedTo) {
                const parents = d.connectedTo.split(',').map(p => p.trim()).filter(p => p);
                parents.forEach(parentIp => {
                    if (deviceIpMap.has(parentIp)) {
                        adj[d.ip].push(parentIp);
                        adj[parentIp].push(d.ip);
                    }
                });
            }
        });

        function bfs(startIp, endIp) {
            if (startIp === endIp) return [startIp];
            if (!adj[startIp] || !adj[endIp]) return null;

            const queue = [startIp];
            const visited = new Set([startIp]);
            const parent = {};

            while (queue.length > 0) {
                const u = queue.shift();
                if (u === endIp) {
                    const path = [];
                    let curr = endIp;
                    while (curr) {
                        path.push(curr);
                        curr = parent[curr];
                    }
                    return path.reverse();
                }

                for (const v of adj[u]) {
                    if (!visited.has(v)) {
                        visited.add(v);
                        parent[v] = u;
                        queue.push(v);
                    }
                }
            }
            return null;
        }

        const localHops = hopIps.filter(hopIp => deviceIpMap.has(hopIp));
        // 構成図にある機器は、線でつながっていなくても光らせる
        localHops.forEach(hopIp => traceHighlightedNodes.add(hopIp));

        for (let i = 0; i < localHops.length - 1; i++) {
            const start = localHops[i];
            const end = localHops[i + 1];
            const path = bfs(start, end);
            if (path) {
                path.forEach(node => traceHighlightedNodes.add(node));
                for (let j = 0; j < path.length - 1; j++) {
                    const u = path[j];
                    const v = path[j + 1];
                    traceHighlightedEdges.add(`edge-${u}-${v}`);
                    traceHighlightedEdges.add(`edge-${v}-${u}`);
                }
            }
        }
    }
    let resizeDebounceTimer = null;
    // 窓の大きさを変えている間は何度も呼ばれるので、タイマーを置き直して、動きが止まってから 1 回だけ下の処理を行う
    window.addEventListener('resize', () => {
        clearTimeout(resizeDebounceTimer);
        // 構成図とグラフを新しい大きさに合わせる
        resizeDebounceTimer = setTimeout(() => {
            if (typeof topologyNetwork !== 'undefined' && topologyNetwork) {
                topologyNetwork.fit();
            }
            if (typeof networkInstance !== 'undefined' && networkInstance) {
                networkInstance.fit();
            }
            if (dashboardUnifiedChart) {
                dashboardUnifiedChart.resize();
            }
            if (typeof topologyLatencyChart !== 'undefined' && topologyLatencyChart) {
                topologyLatencyChart.resize();
            }
        }, 150);
    });

    // Initialize
    updateMuteButtonUI();
    updateSortFailuresButtonUI();
    fetchDevices();
    fetchConfig().then(() => {
        const currentInterval = configPollIntervalInput ? parseInt(configPollIntervalInput.value) : 1000;
        startStatusLoop(currentInterval);
    });

    let consecutiveFetchErrors = 0;
    let isOfflineBannerShown = false;
    // 切断のバナーの文言の切り替え。
    // 目的: サーバーが止まったままだと、バナーは「再接続を試行しています」と出続けるだけで、利用者は待てばよいのか
    //       自分で何かすべきなのかがわからなかった (Start-Monitor.bat の黒い画面を閉じると、サーバーと見張り役が
    //       両方止まり、自動では戻らない)。そこで切断が OFFLINE_GUIDANCE_MS 続いたら、再起動の手順を案内する文言に変える。
    // 入力と結果: offlineSinceMs は最初に取得に失敗した時刻 (つながっている間は null)。
    //       経過が OFFLINE_GUIDANCE_MS 以上になったら updateOfflineBannerText が文言を切り替える。再接続したら元の文言に戻す。
    // 変更時の注意: 見張り役 (Watchdog.ps1) は応答がないと 15 秒ごとに 3 回確かめてから再起動するので、
    //       自動で戻る場合でも最大 1 分ほどかかる。短くしすぎると、自動で戻る途中なのに再起動を促してしまう。
    const OFFLINE_GUIDANCE_MS = 60000;
    const OFFLINE_TEXT_RETRYING = 'サーバーとの接続が切断されました（再接続を試行しています...）';
    const OFFLINE_TEXT_STOPPED = 'サーバーが停止している可能性があります。1 分以上つながりません。監視 PC で Start-Monitor.bat をダブルクリックして、監視を起動し直してください（起動すると、この画面は自動でつながります）';
    let offlineSinceMs = null;
    function updateOfflineBannerText() {
        const textEl = document.querySelector('#network-offline-banner .offline-banner-text');
        if (!textEl) return;
        const stopped = offlineSinceMs !== null && (Date.now() - offlineSinceMs) >= OFFLINE_GUIDANCE_MS;
        const text = stopped ? OFFLINE_TEXT_STOPPED : OFFLINE_TEXT_RETRYING;
        if (textEl.textContent !== text) textEl.textContent = text;
    }
    let statusAbortController = null;
    let configuredPollInterval = 1000;
    let statusInterval = null;

    // 監視データの定期取得を始める。画面の更新は UI_MIN_REFRESH_MS より速くしない。
    function startStatusLoop(pollIntervalMs) {
        if (pollIntervalMs) {
            configuredPollInterval = pollIntervalMs;
        }
        if (statusInterval) clearInterval(statusInterval);
        // Synchronize UI refresh exactly with the monitoring interval.
        // For very high frequency (0.1s), the UI refresh is floored at UI_MIN_REFRESH_MS (200ms).
        // If offline banner is currently displayed, throttle to 3500ms backoff.
        const uiInterval = isOfflineBannerShown ? 3500 : Math.max(UI_MIN_REFRESH_MS, configuredPollInterval || 1000);
        statusInterval = setInterval(fetchStatus, uiInterval);
    }

    // 定期取得の間隔を一時的に広げる。元に戻すのは restoreStatusLoop。
    function throttleStatusLoop(throttledIntervalMs = 3500) {
        if (statusInterval) clearInterval(statusInterval);
        statusInterval = setInterval(fetchStatus, throttledIntervalMs);
    }

    // 広げた定期取得の間隔を元に戻す。
    function restoreStatusLoop() {
        if (statusInterval) clearInterval(statusInterval);
        const uiInterval = Math.max(UI_MIN_REFRESH_MS, configuredPollInterval || 1000);
        statusInterval = setInterval(fetchStatus, uiInterval);
    }


    // Drag and Drop Logic
    const deviceListEl = document.getElementById('device-list');
    let draggedItem = null;
    let draggedItemsArray = [];
    let draggedGroupHeader = null;

    if (deviceListEl) {
        // Multi-select toggle
        deviceListEl.addEventListener('click', (e) => {
            // Ignore if clicking a button inside the card, or clicking on non-card elements
            if (e.target.closest('button')) {
                return; // Let button's own handler deal with it
            }
            if (e.target.closest('.group-header')) {
                return; // Ignore clicks on group headers
            }
            
            const card = e.target.closest('.device-card');
            if (!card) return;
            
            // Toggle selection
            card.classList.toggle('selected');
        });

        // ドラッグの開始: 機器の札か、グループの見出しか、どちらを動かすのかを覚える。選んでいない札なら、その札だけを選び直す
        deviceListEl.addEventListener('dragstart', (e) => {
            const card = e.target.closest('.device-card');
            if (card) {
                // If dragged card is not selected, select only it
                if (!card.classList.contains('selected')) {
                    document.querySelectorAll('.device-card.selected').forEach(c => c.classList.remove('selected'));
                    card.classList.add('selected');
                }
                
                draggedItem = card;
                draggedItemsArray = Array.from(document.querySelectorAll('.device-card.selected'));
                e.dataTransfer.effectAllowed = 'move';
                // 少し遅らせて薄くする。すぐ変えると、ドラッグ中に表示される画像まで薄くなるため
                setTimeout(() => { 
                    draggedItemsArray.forEach(c => c.style.opacity = '0.5');
                }, 0);
                return;
            }

            const header = e.target.closest('.group-header');
            if (header) {
                draggedGroupHeader = header;
                e.dataTransfer.effectAllowed = 'move';
                // 少し遅らせて薄くする (理由は機器の札の場合と同じ)
                setTimeout(() => { header.closest('.group-section').style.opacity = '0.5'; }, 0);
            }
        });

        // ドラッグの終了: 見た目を戻して、新しい並び順を保存する
        deviceListEl.addEventListener('dragend', (e) => {
            if (draggedGroupHeader) {
                draggedGroupHeader.closest('.group-section').style.opacity = '1';
                draggedGroupHeader = null;
                saveGroupOrder();
                return;
            }

            if (!draggedItem) return;
            
            const parent = draggedItem.parentNode;
            let currentRef = draggedItem.nextSibling;
            
            draggedItemsArray.forEach(c => {
                c.style.opacity = '1';
                c.classList.remove('selected');
                if (c !== draggedItem && parent) {
                    parent.insertBefore(c, currentRef);
                }
            });

            draggedItem = null;
            draggedItemsArray = [];
            saveReorderedDevices();
        });

        // ドラッグの途中: マウスの位置から入れる場所を決めて、表示の上で移動させる。e.preventDefault() が無いと、ここに落とせない
        deviceListEl.addEventListener('dragover', (e) => {
            e.preventDefault();
            
            if (draggedGroupHeader) {
                const targetSection = e.target.closest('.group-section');
                if (targetSection && targetSection !== draggedGroupHeader.closest('.group-section')) {
                    if (targetSection.id === 'add-group-section') {
                        targetSection.parentNode.insertBefore(draggedGroupHeader.closest('.group-section'), targetSection);
                        return;
                    }
                    const rect = targetSection.getBoundingClientRect();
                    const next = (e.clientX - rect.left) > (rect.width / 2);
                    if (next) {
                        targetSection.parentNode.insertBefore(draggedGroupHeader.closest('.group-section'), targetSection.nextSibling);
                    } else {
                        targetSection.parentNode.insertBefore(draggedGroupHeader.closest('.group-section'), targetSection);
                    }
                }
                return;
            }

            const card = e.target.closest('.device-card');
            const grid = e.target.closest('.group-grid');
            if (card && !draggedItemsArray.includes(card)) {
                const rect = card.getBoundingClientRect();
                const next = (e.clientY - rect.top) > (rect.height / 2);
                if (next) {
                    card.parentNode.insertBefore(draggedItem, card.nextSibling);
                } else {
                    card.parentNode.insertBefore(draggedItem, card);
                }
            } else if (grid && !card) {
                grid.appendChild(draggedItem);
            }
        });
    }



    // グループの並び順をブラウザに記憶する (サーバーには保存しない)。
    function saveGroupOrder() {
        const order = [];
        deviceListEl.querySelectorAll('.group-header > span').forEach(span => {
            if (span.textContent) order.push(span.textContent);
        });
        localStorage.setItem('groupOrder', JSON.stringify(order));
        window.userCreatedGroups = order;
    }

    // ドラッグで並べ替えた機器の順番とグループをサーバーへ保存する。
    async function saveReorderedDevices() {
        const payload = [];
        deviceListEl.querySelectorAll('.group-grid').forEach(grid => {
            const groupName = grid.getAttribute('data-group');
            grid.querySelectorAll('.device-card').forEach(card => {
                const ip = card.getAttribute('data-ip');
                if (ip) {
                    payload.push({ ip: ip, group: groupName });
                }
            });
        });
        
        // Update local array order & group
        devices.forEach(d => {
            const found = payload.find(p => p.ip === d.ip);
            if (found) d.group = found.group;
        });
        devices.sort((a, b) => {
            const idxA = payload.findIndex(p => p.ip === a.ip);
            const idxB = payload.findIndex(p => p.ip === b.ip);
            return (idxA === -1 ? 999 : idxA) - (idxB === -1 ? 999 : idxB);
        });

        try {
            await fetch('/api/devices/reorder', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });
        } catch (err) {
            console.error('Failed to reorder devices', err);
        }
    }

    // Modal Logic (Manage view is now handled by tabs)
    const manageModal = document.getElementById('manage-devices-modal');
    // Note: manageModal is now null as it was removed from index.html
    
    const devCheckTypeGlobal = document.getElementById('dev-check-type');
    const devPortGroupGlobal = document.getElementById('dev-tcp-port-group');
    if (devCheckTypeGlobal && devPortGroupGlobal) {
        // 監視の方式が TCP のときだけ、ポート番号の欄を出す
        devCheckTypeGlobal.addEventListener('change', () => {
            devPortGroupGlobal.classList.toggle('hidden', devCheckTypeGlobal.value !== 'tcp');
        });
    }

    // 機器のフォームの保存。編集中の機器があれば /api/device/edit、新しい機器なら /api/devices/bulk へ送る
    // IP の欄は「192.168.1.1, コアルーター」のように名前も一緒に書ける
    // 変更するときの注意: 項目を増やしたら、編集と新規の 2 か所の送信内容 (payload と payloads) を両方直すこと
    deviceForm.addEventListener('submit', async (e) => {
        e.preventDefault();
        
        let imageVal = '';
        if (devImageType.value === 'upload') {
            imageVal = devImageUrl.value;
        } else {
            imageVal = devImageType.value;
        }
        const devParentSel = document.getElementById('dev-parent-ip') || devConnectedTo;
        const connectedToVal1 = devParentSel ? (devParentSel.value || '') : '';
        const connectedToVal2 = devConnectedTo2 ? devConnectedTo2.value : '';
        const uniqueParents = [connectedToVal1, connectedToVal2]
            .map(ip => ip.trim())
            .filter((ip, idx, arr) => ip && arr.indexOf(ip) === idx);
        const connectedToVal = uniqueParents.join(',');
        // 親機器のポート (手動の指定)。空は「自動」。親がいないときは意味がないので空で送る
        const uplinkPortEl = document.getElementById('dev-uplink-port');
        const uplinkPortVal = (uniqueParents.length > 0 && uplinkPortEl) ? (uplinkPortEl.value || '') : '';

        // 使えないグループ名 ("constructor" など) なら、送らずに知らせる。入力した内容は消さずに残す
        const groupNameError = getGroupNameError(devGroupInput ? devGroupInput.value : '');
        if (groupNameError) {
            alert(groupNameError);
            return;
        }

        // IP Conflict Detection
        const targetIp = (editOldIpInput && editOldIpInput.value) ? devIpInput.value.trim().split(',')[0].trim() : null;
        if (targetIp && isIpConflicted(targetIp, editOldIpInput.value)) {
            alert(`IPアドレス ${targetIp} は既に登録されています。別のIPを指定してください。`);
            return;
        }

        // Remote Management Configuration Serialization (Milestone 2)
        const remoteConfig = {
            enabled: !!(devRemoteEnabled && devRemoteEnabled.checked),
            protocol: devRemoteProtocol ? devRemoteProtocol.value : 'ssh',
            host: devRemoteHost ? devRemoteHost.value.trim() : '',
            port: devRemotePort ? (parseInt(devRemotePort.value, 10) || (devRemoteProtocol && devRemoteProtocol.value === 'winrm' ? 5985 : 22)) : 22,
            authType: devRemoteAuthType ? devRemoteAuthType.value : 'password',
            user: devRemoteUser ? devRemoteUser.value.trim() : '',
            keyPath: devRemoteKeyPath ? devRemoteKeyPath.value.trim() : '',
            rebootCommand: devRemoteRebootCmd ? devRemoteRebootCmd.value.trim() : '',
            commands: currentFormRemoteCommands || []
        };
        const passVal = devRemotePass ? devRemotePass.value : '';
        if (passVal) {
            remoteConfig.password = passVal;
        } else if (editOldIpInput && editOldIpInput.value) {
            const existingDev = devices.find(x => x.ip === editOldIpInput.value);
            if (existingDev && existingDev.remote && existingDev.remote.password) {
                remoteConfig.password = existingDev.remote.password;
            }
        }

        if (editOldIpInput && editOldIpInput.value) {
            // Edit mode
            const newIpStr = devIpInput.value.trim();
            let newIp = newIpStr;
            let newName = devNameInput.value.trim();
            if (newIpStr.includes(',')) {
                const parts = newIpStr.split(',');
                newIp = parts[0].trim();
                if (parts.length > 1 && parts[1].trim() !== '') newName = parts.slice(1).join(',').trim();
            }
            const payload = {
                oldIp: editOldIpInput.value,
                newIp: newIp,
                name: newName,
                group: devGroupInput ? devGroupInput.value.trim() : "",
                webUrl: document.getElementById('dev-web-url') ? document.getElementById('dev-web-url').value.trim() : "",
                checkType: document.getElementById('dev-check-type') ? document.getElementById('dev-check-type').value : "icmp",
                port: document.getElementById('dev-port') ? parseInt(document.getElementById('dev-port').value, 10) || 0 : 0,
                community: devCommInput.value.trim(),
                enabled: devEnabledInput.checked,
                image: imageVal,
                connectedTo: connectedToVal,
                uplinkPort: uplinkPortVal,
                remote: remoteConfig,
                ...readSnmpFields()
            };

            try {
                const res = await fetch('/api/device/edit', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });
                if (res.ok) {
                    deviceForm.reset();
                    openDeviceModal(null);
                    await fetchDevices();
                    renderManageList();
                } else if (res.status === 409) {
                    alert(`IPアドレス ${payload.newIp} は別の機器で既に使われています。別のIPアドレスを指定してください。`);
                } else {
                    // サーバーが理由 (使えないグループ名など) を返したときは、それも出す
                    const err = await res.json().catch(() => null);
                    alert(err && err.error ? `機器情報の更新に失敗しました。\n\n${err.error}` : '機器情報の更新に失敗しました。');
                }
            } catch (err) {
                console.error('Error updating device:', err);
            }
            return;
        }

        let ip = devIpInput.value.trim();
        let name = devNameInput.value.trim();
        if (ip.includes(',')) {
            const parts = ip.split(',');
            ip = parts[0].trim();
            if (parts.length > 1 && parts[1].trim() !== '') name = parts.slice(1).join(',').trim();
        }
        const payloads = [{
            ip: ip,
            name: name,
            group: devGroupInput ? devGroupInput.value.trim() : "",
            webUrl: document.getElementById('dev-web-url') ? document.getElementById('dev-web-url').value.trim() : "",
            checkType: document.getElementById('dev-check-type') ? document.getElementById('dev-check-type').value : "icmp",
            port: document.getElementById('dev-port') ? parseInt(document.getElementById('dev-port').value, 10) || 0 : 0,
            community: devCommInput.value.trim(),
            enabled: devEnabledInput.checked,
            image: imageVal,
            connectedTo: connectedToVal,
            uplinkPort: uplinkPortVal,
            remote: remoteConfig,
            ...readSnmpFields()
        }];
        
        try {
            const res = await fetch('/api/devices/bulk', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payloads)
            });
            if (res.ok) {
                // 200 でも、行に問題があると登録されずに飛ばされる (skipped が 1)。そのときは失敗として知らせ、
                // 入力した内容を消さずに残す (消すと、入力し直しになるため)
                const result = describeBulkSkipped(await res.json().catch(() => null));
                if (result.skipped > 0) {
                    alert(`機器の登録に失敗しました。\n\n${result.message}`);
                    return;
                }
                deviceForm.reset();
                openDeviceModal(null);
                await fetchDevices();
                renderManageList();
            } else {
                alert('機器の登録に失敗しました。');
            }
        } catch (err) {
            console.error('Error saving device(s):', err);
        }
    });

    // 機器の管理の一覧を描き直す。登録できる台数の上限もここで確かめて表示する。
    function renderManageList() {
        manageDeviceList.innerHTML = '';
        // Refresh group dropdown options whenever the device list changes
        populateGroupDropdown(devGroupSelect ? devGroupSelect.value : undefined);

        // Update Capacity Indicator
        const MAX_DEVICES = 100;
        const currentCount = devices.length;
        const countEl = document.getElementById('current-device-count');
        const barEl = document.getElementById('device-capacity-bar');
        if (countEl) countEl.textContent = currentCount;
        if (barEl) {
            const pct = Math.min(100, (currentCount / MAX_DEVICES) * 100);
            barEl.style.width = `${pct}%`;
            if (pct > 90) barEl.style.background = '#ef4444';
            else if (pct > 75) barEl.style.background = '#f59e0b';
            else barEl.style.background = 'linear-gradient(90deg, #3b82f6, #10b981)';
        }

        // Group devices by their group name

        const groups = {};
        devices.forEach(d => {
            const g = d.group || 'グループなし';
            if (!groups[g]) groups[g] = [];
            groups[g].push(d);
        });

        const groupNames = Object.keys(groups);
        
        groupNames.forEach(groupName => {
            // Render Group Header
            const headerLi = document.createElement('li');
            headerLi.className = 'manage-group-header';
            headerLi.style.fontWeight = '700';
            headerLi.style.fontSize = '0.8rem';
            headerLi.style.color = 'var(--primary)';
            headerLi.style.padding = '8px 10px';
            headerLi.style.marginTop = '12px';
            headerLi.style.marginBottom = '4px';
            headerLi.style.background = 'rgba(59, 130, 246, 0.1)';
            headerLi.style.borderRadius = '6px';
            headerLi.style.border = '1px solid rgba(59, 130, 246, 0.15)';
            headerLi.style.listStyle = 'none';
            headerLi.style.userSelect = 'none';
            headerLi.textContent = `📁 グループ: ${groupName}`;
            manageDeviceList.appendChild(headerLi);

            // Render devices in this group
            groups[groupName].forEach(d => {
                const li = document.createElement('li');
                li.className = 'manage-item';
                li.style.padding = '8px 12px';
                li.style.borderBottom = '1px solid var(--glass-border)';
                li.style.display = 'flex';
                li.style.justifyContent = 'space-between';
                li.style.alignItems = 'center';
                li.style.marginLeft = '8px';
                li.style.borderRadius = '6px';
                li.style.transition = 'background 0.2s';
                
                const isEnabled = d.enabled !== false;
                const toggleIcon = isEnabled ? '⏸' : '▶️';
                const toggleColor = isEnabled ? 'var(--text-amber-strong)' : 'var(--text-emerald)';
                const toggleTitle = isEnabled ? '監視を一時停止' : '監視を再開';
                
                const safeName = escapeHTML(d.name || d.ip);
                const safeIp = escapeHTML(d.ip);

                li.innerHTML = `
                    <div style="overflow: hidden;">
                        <div style="font-weight: 600; font-size: 0.9rem; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 180px;" title="${safeName}">${safeName}</div>
                        <div style="font-size: 0.8rem; color: var(--text-muted);">${safeIp}${d.mac ? ` / MAC: ${escapeHTML(d.mac)}` : ''} ${!isEnabled ? '<span style="color:var(--text-amber-strong); margin-left:4px;">(一時停止中)</span>' : ''}</div>
                    </div>
                    <div style="display: flex; gap: 8px; flex-shrink: 0;">
                        <button class="edit-dev-btn" data-ip="${safeIp}" style="background:transparent; border:none; color:var(--primary); cursor:pointer; font-size: 1rem;" title="機器を編集">✎</button>
                        <button class="toggle-dev-btn" data-ip="${safeIp}" style="background:transparent; border:none; color:${toggleColor}; cursor:pointer; font-size: 1rem;" title="${toggleTitle}">${toggleIcon}</button>
                        <button class="delete-dev-btn" data-ip="${safeIp}" style="background:transparent; border:none; color:var(--error); cursor:pointer; font-size: 1rem;" title="機器を削除">🗑</button>
                    </div>
                `;
                
                // 一覧の「編集」: フォームにこの機器の内容を入れて、どの行を編集中かを色で示す
                li.querySelector('.edit-dev-btn').addEventListener('click', (e) => {
                    e.preventDefault();
                    openDeviceModal(d);
                    manageDeviceList.querySelectorAll('.manage-item').forEach(el => el.style.background = 'transparent');
                    li.style.background = 'rgba(59, 130, 246, 0.15)';
                });
                
                // 一覧の「監視の ON/OFF」: 切り替えたあと、機器一覧を読み直す
                li.querySelector('.toggle-dev-btn').addEventListener('click', async (e) => {
                    e.preventDefault();
                    try {
                        const res = await fetch('/api/device/toggle', {
                            method: 'POST',
                            headers: { 'Content-Type': 'application/json' },
                            body: JSON.stringify({ ip: d.ip })
                        });
                        if (res.ok) {
                            await fetchDevices();
                            renderManageList();
                        }
                    } catch (err) {
                        console.error('Failed to toggle device:', err);
                    }
                });
                
                li.setAttribute('draggable', 'true');
                li.setAttribute('data-ip', d.ip);
                
                // 一覧の「削除」: 確認のあと削除して、機器一覧を読み直す
                li.querySelector('.delete-dev-btn').addEventListener('click', async (e) => {
                    e.preventDefault();
                    if (confirm(`${d.ip} を削除してもよろしいですか？`)) {
                        try {
                            await fetch('/api/devices/delete', {
                                method: 'POST',
                                headers: { 'Content-Type': 'application/json' },
                                body: JSON.stringify({ ip: d.ip })
                            });
                            await fetchDevices();
                            renderManageList();
                        } catch (err) {
                            console.error('Failed to delete device:', err);
                        }
                    }
                });
                manageDeviceList.appendChild(li);
            });
        });

        // Add Drag & Drop listeners for manage list (only for .manage-item, not headers)
        let draggedManageItem = null;
        manageDeviceList.querySelectorAll('li.manage-item').forEach(li => {
            // 管理画面の一覧の並べ替え: 動かす行を覚える
            li.addEventListener('dragstart', (e) => {
                draggedManageItem = li;
                e.dataTransfer.effectAllowed = 'move';
                // 少し遅らせて薄くする。すぐ変えると、ドラッグ中に表示される画像まで薄くなるため
                setTimeout(() => { li.style.opacity = '0.5'; }, 0);
            });
            // 落としたら見た目を戻して、新しい順番を保存する
            li.addEventListener('dragend', (e) => {
                draggedManageItem = null;
                li.style.opacity = '1';
                saveManageReorderedDevices();
            });
            // マウスが相手の行の下半分にあれば後ろへ、上半分なら前へ入れる
            li.addEventListener('dragover', (e) => {
                e.preventDefault();
                const targetLi = e.target.closest('li.manage-item');
                if (targetLi && targetLi !== draggedManageItem) {
                    const rect = targetLi.getBoundingClientRect();
                    const next = (e.clientY - rect.top) > (rect.height / 2);
                    if (next) {
                        targetLi.parentNode.insertBefore(draggedManageItem, targetLi.nextSibling);
                    } else {
                        targetLi.parentNode.insertBefore(draggedManageItem, targetLi);
                    }
                }
            });
        });

        // IP のない機器 (ハブ) の欄も、機器の一覧と同じときに描き直す (親の名前の表示が機器の変更に追いつくように)
        renderHubList();
    }

    // ── 管理画面の「IP のない機器 (ハブ)」の欄 ─────────────────────────────────
    // 【目的】ハブの一覧を出し、登録・編集・削除をできるようにする。
    // 【流れ】「＋ IP のない機器を登録」か一覧の ✎ (構成図の右クリックの「機器の編集」も) → openHubForm でフォームを開く →
    //   保存で /api/hub (登録) か /api/hub/edit (編集) → fetchDevices で読み直す (一覧・構成図・親の選択肢がそろって新しくなる)。
    // 【なぜ機器のフォームと分けたか】ハブには IP・SNMP・リモート操作などの項目が無く、同じフォームだと
    //   入れても使われない欄が並んで紛らわしいため。
    // 【変更するときの注意】一覧の文字は escapeHTML を通して innerHTML に入れること (名前やメモに < などが入っても壊れないように)。
    //   要素は、この関数が呼ばれるたびに getElementById で探す (機器の一覧を描く処理から呼ばれるので、順番に左右されないように)。

    // 親の名前の見せ方。ハブは「名前 (種類)」、機器は「名前 (IP)」。どちらにも無い値は「(見つかりません)」を付ける
    function describeTopologyParent(id) {
        if (isHubId(id)) {
            const h = hubs.find(x => x.id === id);
            return h ? `${h.name} (${getHubKindLabel(h.kind)})` : `${id} (見つかりません)`;
        }
        const d = devices.find(x => x.ip === id);
        if (!d) return `${id} (見つかりません)`;
        return d.name && d.name !== d.ip ? `${d.name} (${d.ip})` : d.ip;
    }

    function renderHubList() {
        const list = document.getElementById('manage-hub-list');
        if (!list) return;
        list.innerHTML = '';
        if (hubs.length === 0) {
            const li = document.createElement('li');
            li.style.cssText = 'font-size:0.8rem; color:var(--text-muted); padding:6px 4px; list-style:none;';
            li.textContent = 'まだ登録されていません';
            list.appendChild(li);
            return;
        }
        hubs.forEach(h => {
            const li = document.createElement('li');
            // 機器の行の class (manage-item) は付けない。機器の並べ替え (ドラッグ) の対象に入らないようにするため
            li.className = 'manage-hub-item';
            li.style.cssText = 'padding:8px 12px; border-bottom:1px solid var(--glass-border); display:flex; justify-content:space-between; align-items:center; gap:8px; border-radius:6px; list-style:none;';
            const parentText = (h.connectedTo || '').split(',').map(p => p.trim()).filter(p => p).map(describeTopologyParent).join('、');
            const safeName = escapeHTML(h.name);
            // ポート: 使っている数 / ポート数。超えているとき (CSV やバックアップから取り込んだときに起こりうる) は赤で知らせる
            const used = countHubPortsUsed(h.id, devices, hubs);
            const portHtml = (typeof h.ports === 'number')
                ? (used > h.ports
                    ? `<div style="font-size: 0.78rem; color: var(--error); font-weight: 600;">⚠ ポート: ${used} / ${h.ports} (ポート数を超えています。線を外すか、ポート数を見直してください)</div>`
                    : `<div style="font-size: 0.78rem; color: var(--text-muted);">ポート: ${used} / ${h.ports} 使用</div>`)
                : `<div style="font-size: 0.78rem; color: var(--text-muted);">ポート: ${used} 本 (ポート数は未設定)</div>`;
            li.innerHTML = `
                <div style="overflow: hidden; min-width: 0;">
                    <div style="font-weight: 600; font-size: 0.9rem; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;" title="${safeName}">${safeName}</div>
                    <div style="font-size: 0.8rem; color: var(--text-muted);">${escapeHTML(getHubKindLabel(h.kind))}${h.group ? ` / グループ: ${escapeHTML(h.group)}` : ''}</div>
                    <div style="font-size: 0.78rem; color: var(--text-muted);">親: ${parentText ? escapeHTML(parentText) : 'なし'}</div>
                    ${portHtml}
                    ${h.memo ? `<div style="font-size: 0.78rem; color: var(--text-muted); white-space: nowrap; overflow: hidden; text-overflow: ellipsis;" title="${escapeHTML(h.memo)}">メモ: ${escapeHTML(h.memo)}</div>` : ''}
                </div>
                <div style="display: flex; gap: 8px; flex-shrink: 0;">
                    <button type="button" class="edit-hub-btn" style="background:transparent; border:none; color:var(--primary); cursor:pointer; font-size: 1rem;" title="編集">✎</button>
                    <button type="button" class="delete-hub-btn" style="background:transparent; border:none; color:var(--error); cursor:pointer; font-size: 1rem;" title="削除">🗑</button>
                </div>
            `;
            li.querySelector('.edit-hub-btn').addEventListener('click', () => openHubForm(h));
            li.querySelector('.delete-hub-btn').addEventListener('click', () => deleteHub(h));
            list.appendChild(li);
        });
    }

    // 登録・編集のフォームを開く。hub を渡すと編集、渡さないと新しい登録
    function openHubForm(hub = null) {
        const form = document.getElementById('hub-form');
        if (!form) return;
        form.classList.remove('hidden');
        document.getElementById('hub-id').value = hub ? hub.id : '';
        document.getElementById('hub-name').value = hub ? (hub.name || '') : '';
        document.getElementById('hub-kind').value = (hub && HUB_KIND_LABELS[hub.kind]) ? hub.kind : 'switch';
        // ポート数。決めていないハブは空にする
        document.getElementById('hub-ports').value = (hub && typeof hub.ports === 'number') ? String(hub.ports) : '';
        document.getElementById('hub-group').value = hub ? (hub.group || '') : '';
        document.getElementById('hub-memo').value = hub ? (hub.memo || '') : '';
        // グループの入力の候補は、今ある機器とハブのグループ名 (新しい名前も入力できる)
        const groupOptions = document.getElementById('hub-group-options');
        if (groupOptions) {
            groupOptions.innerHTML = '';
            [...new Set(devices.map(d => d.group).concat(hubs.map(x => x.group)).filter(g => g))].forEach(g => {
                const opt = document.createElement('option');
                opt.value = g;
                groupOptions.appendChild(opt);
            });
        }
        // 親の選択肢。編集中のハブ自身は選べなくする。消された親など、選択肢に無い値は「なし」になる
        const parents = hub ? (hub.connectedTo || '').split(',').map(p => p.trim()).filter(p => p) : [];
        ['hub-parent-1', 'hub-parent-2'].forEach((selId, i) => {
            const sel = document.getElementById(selId);
            if (!sel) return;
            fillParentOptions(sel, hub ? hub.id : '', 'なし (最上位)');
            sel.value = parents[i] || '';
            if (sel.value !== (parents[i] || '')) sel.value = '';
        });
        const submitBtn = document.getElementById('hub-submit-btn');
        if (submitBtn) submitBtn.textContent = hub ? '変更を保存' : '登録する';
        const nameInput = document.getElementById('hub-name');
        if (nameInput) {
            nameInput.scrollIntoView({ behavior: 'smooth', block: 'center' });
            nameInput.focus();
        }
    }

    // ハブを消す。消したハブを親にしていた機器とハブからは、サーバーが親を外す (つなぎ直しはしない)
    async function deleteHub(hub) {
        if (!confirm(`「${hub.name}」を削除してもよろしいですか？\nこの機器を親にしていた機器からは、親の設定が外れます。`)) return;
        try {
            const res = await fetch('/api/hub/delete', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ id: hub.id })
            });
            const body = await res.json().catch(() => null);
            if (!res.ok) {
                alert(`削除できませんでした。\n\n${body && body.error ? body.error : 'HTTP ' + res.status}`);
            }
            const form = document.getElementById('hub-form');
            if (form && document.getElementById('hub-id').value === hub.id) form.classList.add('hidden');
            await fetchDevices();
        } catch (err) {
            console.error('Failed to delete hub:', err);
            alert('削除中にエラーが発生しました。');
        }
    }

    const manageNewHubBtn = document.getElementById('manage-new-hub-btn');
    if (manageNewHubBtn) manageNewHubBtn.addEventListener('click', () => openHubForm(null));
    const hubCancelBtn = document.getElementById('hub-cancel-btn');
    if (hubCancelBtn) {
        hubCancelBtn.addEventListener('click', () => {
            const form = document.getElementById('hub-form');
            if (form) form.classList.add('hidden');
        });
    }
    const hubFormEl = document.getElementById('hub-form');
    if (hubFormEl) {
        // 保存: 入力を確かめてから送る。サーバーも同じことを確かめるので、ここで漏れても登録はされない
        hubFormEl.addEventListener('submit', async (e) => {
            e.preventDefault();
            const id = document.getElementById('hub-id').value;
            const name = document.getElementById('hub-name').value.trim();
            const group = document.getElementById('hub-group').value.trim();
            if (!name) {
                alert('名前を入れてください。');
                return;
            }
            const groupError = getGroupNameError(group);
            if (groupError) {
                alert(groupError);
                return;
            }
            // ポート数: 空 (決めない) か 1〜256 の整数。つながっている数より少なくできるかは、サーバーが確かめる
            const portsText = document.getElementById('hub-ports').value.trim();
            const portsOk = portsText === '' || (/^\d+$/.test(portsText) && Number(portsText) >= 1 && Number(portsText) <= 256);
            if (!portsOk) {
                alert('ポート数は 1〜256 の数で入れてください (決めないときは空にします)。');
                return;
            }
            const p1 = document.getElementById('hub-parent-1').value;
            const p2 = document.getElementById('hub-parent-2').value;
            const payload = {
                name,
                kind: document.getElementById('hub-kind').value,
                ports: portsText,
                group,
                memo: document.getElementById('hub-memo').value,
                connectedTo: [p1, p2].filter((p, i, arr) => p && arr.indexOf(p) === i).join(',')
            };
            if (id) payload.id = id;
            try {
                const res = await fetch(id ? '/api/hub/edit' : '/api/hub', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });
                const body = await res.json().catch(() => null);
                if (!res.ok) {
                    alert(`保存できませんでした。\n\n${body && body.error ? body.error : 'HTTP ' + res.status}`);
                    // 500 は「動作中は変わったが、ファイルに保存できなかった」なので、画面も読み直してそろえる
                    if (res.status === 500) await fetchDevices();
                    return;
                }
                hubFormEl.classList.add('hidden');
                showToast('success', id ? 'IP のない機器を変更しました' : 'IP のない機器を登録しました', name);
                await fetchDevices();
            } catch (err) {
                console.error('Failed to save hub:', err);
                alert('保存中にエラーが発生しました。');
            }
        });
    }

    // 機器の管理の一覧で並べ替えた順番をサーバーへ保存する。
    async function saveManageReorderedDevices() {
        const payload = [];
        manageDeviceList.querySelectorAll('li').forEach(li => {
            const ip = li.getAttribute('data-ip');
            if (ip) {
                // Find original device to preserve its group
                const originalDev = devices.find(d => d.ip === ip);
                payload.push({ ip: ip, group: originalDev ? (originalDev.group || '') : '' });
            }
        });
        
        // Update local array order
        devices.sort((a, b) => {
            const idxA = payload.findIndex(p => p.ip === a.ip);
            const idxB = payload.findIndex(p => p.ip === b.ip);
            return (idxA === -1 ? 999 : idxA) - (idxB === -1 ? 999 : idxB);
        });

        try {
            const res = await fetch('/api/devices/reorder', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            renderDeviceGrid(); // Re-render main grid to reflect new order
        } catch (err) {
            console.error('Failed to reorder manage list devices', err);
            // 保存できなかったことを知らせる (以前は何も出ず、開き直すと順番が戻って初めて気づく形だった)
            showToast('error', '並び順を保存できませんでした', '画面を開き直すと、元の順番に戻ります。');
        }
    }

    // ── グループ内の機器の並べ替え (名前順・種類順・IP アドレス順) ───────────────────
    // 【目的】「登録済み機器一覧」の上のボタンで、グループの中の機器の順番を一度に並べ替える。
    // 【しくみ】並べ替えた順番を「登録順」として保存する (利用者と決めた仕様)。表示だけを変えるのではないので、
    //   ダッシュボードのカードなど、登録順を使うほかの画面の順番も変わる。元の順番には戻せないので、押したときに確認する。
    //   並べ替えたあとも、行のドラッグで細かく直せる。
    // 【変わらないもの】グループの並び順 (一覧で最初に出てくる順) と、機器の所属グループ。
    //   所属グループを変えずに送るので、構成図の機器の位置も保たれる (/api/devices/reorder はグループが変わったときだけ位置を消す)。
    // 【変更するときの注意】種類を増やしたときは DEVICE_TYPE_SORT_ORDER にも足すこと。足さないと「その他」として最後に並ぶ。

    // 種類順の並び。ネットワークの上流 (インターネット側) から下流 (端末側) の順。
    // 'switch' は登録画面の選択肢には無いが、古い登録や一括登録で使われることがあるので、ルーターと同じ位置に入れる
    const DEVICE_TYPE_SORT_ORDER = ['cloud', 'router', 'switch', 'bridge', 'ap', 'server', 'camera', 'decoder', 'controller', 'pc'];

    // 名前の比べ方。英字は ABC 順 (大文字小文字は区別しない)、かなはあいうえお順で、「SW-2」と「SW-10」のような数字は
    // 数の大きさで比べる (文字のままだと 10 が 2 より前になる)。
    // 注意: 漢字は読みがわからないので、読みの順ではなく文字コードの順になる (ブラウザーの部品にできるのはここまで)
    const deviceNameCollator = new Intl.Collator('ja', { numeric: true, sensitivity: 'base' });
    function compareDeviceName(a, b) {
        return deviceNameCollator.compare(a.name || a.ip, b.name || b.ip);
    }

    // IP アドレスの比べ方。4 つの数を順に比べる (文字のまま比べると 192.168.1.10 が 192.168.1.9 より前になるため)
    function compareDeviceIp(a, b) {
        const pa = String(a.ip || '').split('.').map(n => parseInt(n, 10) || 0);
        const pb = String(b.ip || '').split('.').map(n => parseInt(n, 10) || 0);
        for (let i = 0; i < 4; i++) {
            if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) - (pb[i] || 0);
        }
        return 0;
    }

    // 種類の比べ方。一覧に無い種類 (読み込んだ画像を使っている機器など) は最後。同じ種類の中は名前順、さらに IP 順
    function compareDeviceType(a, b) {
        const rank = d => {
            const i = DEVICE_TYPE_SORT_ORDER.indexOf(String(d.image || '').toLowerCase());
            return i === -1 ? DEVICE_TYPE_SORT_ORDER.length : i;
        };
        return (rank(a) - rank(b)) || compareDeviceName(a, b) || compareDeviceIp(a, b);
    }

    // グループの中だけを並べ替えた新しい順番を返す。入力: 機器の配列と比べ方  結果: 新しい配列 (元の配列は変えない)
    function sortDevicesWithinGroups(list, compare) {
        const groupOrder = [];
        const byGroup = {};
        list.forEach(d => {
            const g = d.group || '';
            if (!byGroup[g]) { byGroup[g] = []; groupOrder.push(g); }
            byGroup[g].push(d);
        });
        return groupOrder.flatMap(g => byGroup[g].slice().sort(compare));
    }

    const DEVICE_SORT_MODES = {
        name: { label: '名前順', compare: (a, b) => compareDeviceName(a, b) || compareDeviceIp(a, b) },
        type: { label: '種類順', compare: compareDeviceType },
        ip:   { label: 'IP アドレス順', compare: compareDeviceIp }
    };

    // ボタンを押したとき: 確認 → 並べ替え → 一覧を描き直す → 保存 (保存は行のドラッグと同じ処理を使う)
    document.querySelectorAll('.manage-sort-btn').forEach(btn => {
        btn.addEventListener('click', () => {
            const mode = DEVICE_SORT_MODES[btn.dataset.sort];
            if (!mode || devices.length === 0) return;
            if (!confirm(`グループの中の機器を「${mode.label}」に並べ替えて保存します。\nダッシュボードのカードなどの順番も変わり、元の順番には戻せません。よろしいですか？`)) return;
            devices = sortDevicesWithinGroups(devices, mode.compare);
            renderManageList();
            saveManageReorderedDevices();
        });
    });


    // API Calls
    async function fetchDevices(skipRebuildTopology = false) {
        try {
            const res = await fetch('/api/devices');
            const data = await res.json();
            devices = data.devices || [];
            // IP のない機器 (ハブ)。機器と同じ応答で届く (上の「IP アドレスのない機器」の説明を参照)
            hubs = Array.isArray(data.hubs) ? data.hubs.filter(h => h && isHubId(h.id)) : [];
            updateSuspectedHubs();
            // 「親の機器」の選択肢を、今の機器とハブで作り直す (選んでいる値は残る)。
            // 以前は機器のフォームを開いたときだけ作っていたので、あとから登録したハブや機器が、開き直すまで選べなかった。
            // 編集中の機器は自分を親に選べないよう、編集中の IP (editOldIpInput) を外す
            populateConnectionsDropdown(editOldIpInput ? editOldIpInput.value : '');
            renderDeviceGrid();
            renderManageList();
            // Keep high-freq target dropdown in sync with current device list (preserve current selection)
            const ip1 = highFreqTargetSelect1 ? highFreqTargetSelect1.value : '';
            const ip2 = highFreqTargetSelect2 ? highFreqTargetSelect2.value : '';
            const currentlySelectedIps = [ip1, ip2].filter(Boolean).join(',');
            populateHighFreqTargetDropdown(currentlySelectedIps);
            if (!skipRebuildTopology) {
                const viewTopo = document.getElementById('view-topology');
                if (viewTopo && viewTopo.classList.contains('active')) initTopology();
            }
        } catch (err) { console.error('Error fetching devices:', err); }
    }

    let isFetchingStatus = false;
    let dismissedConflicts = new Set();

    // IP アドレスの重複の警告を更新する。1 件のときサーバーは配列でなく返すことがあるので、形を揃えている。
    function updateIpConflicts(conflicts) {
        const banner = document.getElementById('ip-conflict-banner');
        const detailsEl = document.getElementById('ip-conflict-details');
        if (!banner || !detailsEl) return;

        // サーバーからは配列で届く想定だが、0件や1件のときに {} や単体の値で届いても動くようにそろえる
        if (conflicts && !Array.isArray(conflicts)) {
            conflicts = conflicts.ip ? [conflicts] : Object.values(conflicts);
        }

        if (!conflicts || conflicts.length === 0) {
            banner.style.display = 'none';
            dismissedConflicts.clear();
            return;
        }

        const activeConflicts = conflicts.filter(c => !dismissedConflicts.has(c.ip));
        if (activeConflicts.length === 0) {
            banner.style.display = 'none';
            return;
        }

        banner.style.display = 'block';
        detailsEl.innerHTML = activeConflicts.map(c => `
            <div style="margin-top:2px;">
                <strong>${escapeHTML(c.deviceName || c.ip)} (${escapeHTML(c.ip)})</strong>: 
                <span style="color:var(--text-red-soft);">${escapeHTML(c.reason || '競合')}</span>
                <span style="color:var(--text-muted); font-size:0.8rem; margin-left:6px;">[検知: ${escapeHTML(c.detectedAt || '')}]</span>
            </div>
        `).join('');

        const dismissBtn = document.getElementById('btn-dismiss-conflict');
        if (dismissBtn && !dismissBtn._hasListener) {
            dismissBtn._hasListener = true;
            // IP の重複の知らせを閉じる。今の機器を確認済みとして覚え、同じ重複では再び出さない
            dismissBtn.addEventListener('click', () => {
                activeConflicts.forEach(c => dismissedConflicts.add(c.ip));
                banner.style.display = 'none';
            });
        }
    }

    // 閉じた知らせの種類と、右上の通知を出した種類。その種類の知らせが消えたら忘れる
    // (同じ問題が再び起きたときは、もう一度知らせるため)
    const dismissedRecordingKinds = new Set();
    const toastedRecordingKinds = new Set();

    // 記録の見守りの知らせを画面に出す。
    // 入力: /api/status の _recording (kind / severity / title / message の一覧)  結果: 帯の表示と、新しい異常の右上の通知
    //   障害の通知 (Webhook・メール) を送れていないことの知らせも、ここに入ってくる (title が「障害の通知」のもの)
    // 変更するときの注意: message はサーバーが作る文章だが、機器の名前などが入り得るので escapeHTML を通すこと
    function updateRecordingAlerts(issues) {
        const banner = document.getElementById('recording-alert-banner');
        const detailsEl = document.getElementById('recording-alert-details');
        if (!banner || !detailsEl) return;

        const list = Array.isArray(issues) ? issues : (issues && issues.kind ? [issues] : []);
        const activeKinds = new Set(list.map(i => i.kind));
        [dismissedRecordingKinds, toastedRecordingKinds].forEach(kinds => {
            [...kinds].filter(k => !activeKinds.has(k)).forEach(k => kinds.delete(k));
        });

        // 別のタブを見ていても気づけるよう、右上にも出す。設定どおりの状態 (info) は出さない
        list.filter(i => i.severity !== 'info' && !toastedRecordingKinds.has(i.kind)).forEach(i => {
            toastedRecordingKinds.add(i.kind);
            showToast(i.severity === 'critical' ? 'error' : 'warning', i.title || '監視データの記録', i.message, 12000);
        });

        const visible = list.filter(i => !dismissedRecordingKinds.has(i.kind));
        if (visible.length === 0) {
            banner.style.display = 'none';
            return;
        }
        banner.style.display = 'block';
        detailsEl.innerHTML = visible.map(i => `<div>${i.severity === 'critical' ? '🔴' : (i.severity === 'info' ? 'ℹ️' : '⚠️')} ${escapeHTML(i.message)}</div>`).join('');
    }

    const dismissRecordingBtn = document.getElementById('btn-dismiss-recording');
    if (dismissRecordingBtn) {
        // 今出ている知らせを閉じる。残り時間の数字が変わっても、同じ種類なら再び出さない
        dismissRecordingBtn.addEventListener('click', () => {
            const statusNow = window.lastStatusData && window.lastStatusData._recording;
            (Array.isArray(statusNow) ? statusNow : []).forEach(i => dismissedRecordingKinds.add(i.kind));
            document.getElementById('recording-alert-banner').style.display = 'none';
        });
    }

    // 監視データを定期的に取得して画面へ反映する、画面の更新の中心。
    // サーバーが遅いときに要求が重ならないよう、実行中は次を始めない。
    async function fetchStatus() {
        if (devices.length === 0) return;
        if (isFetchingStatus) return; // prevent parallel requests when server is slow
        isFetchingStatus = true;

        if (statusAbortController) {
            try { statusAbortController.abort(); } catch (e) {}
        }
        statusAbortController = new AbortController();
        const currentController = statusAbortController;
        // 応答が 4 秒無ければ、この問い合わせを打ち切る。待ち続けて次の更新が止まらないようにするため
        const timeoutId = setTimeout(() => {
            try { currentController.abort(); } catch (e) {}
        }, 4000);

        try {
            const res = await fetch('/api/status', { signal: currentController.signal });
            clearTimeout(timeoutId);
            if (!res.ok) {
                throw new Error(`HTTP ${res.status} ${res.statusText}`);
            }
            const statusData = await res.json();

            // Reconnection recovery handling
            if (isOfflineBannerShown || consecutiveFetchErrors >= 3) {
                const banner = document.getElementById('network-offline-banner');
                if (banner) {
                    banner.style.display = 'none';
                }
                document.body.classList.remove('backend-offline');
                isOfflineBannerShown = false;
                restoreStatusLoop();
                showToast('success', '再接続完了', '✅ サーバーとの再接続が完了しました', 4000);
            }
            consecutiveFetchErrors = 0;
            // つながったので、次に切断したときはバナーを「再接続を試行しています」の文言から始める
            if (offlineSinceMs !== null) {
                offlineSinceMs = null;
                updateOfflineBannerText();
            }

            // 画面描画中の例外はサーバー切断ではないため、通信エラーとして数えない
            // (数えると3回で「サーバーとの接続が途切れています」と誤表示され、更新も3.5秒間隔に落ちる)
            try {
                // 構成図の色・遅延・通信量・無線状況や、親機器障害時の通知抑止は、この最新の状態を参照する
                // (以前はここで保存しておらず、構成図は状態が更新されないままだった)
                window.lastStatusData = statusData;
                // 止まった場所の推定 (原因の可能性があるハブ) も、この状態で作り直す。構成図の色と線は、この結果を使う
                updateSuspectedHubs();
                updateDeviceData(statusData);
                updateTopologyStatus();
                updateIpConflicts(statusData._ipConflicts);
                updateRecordingAlerts(statusData._recording);
            } catch (renderErr) {
                console.error('Error rendering status:', renderErr);
            }
        } catch (err) {
            clearTimeout(timeoutId);
            console.warn('Error fetching status:', err);
            consecutiveFetchErrors++;
            if (offlineSinceMs === null) offlineSinceMs = Date.now();
            if (consecutiveFetchErrors >= 3 && !isOfflineBannerShown) {
                isOfflineBannerShown = true;
                throttleStatusLoop(3500);
                document.body.classList.add('backend-offline');
                const banner = document.getElementById('network-offline-banner');
                if (banner) {
                    banner.style.display = 'flex';
                }
            }
            // 切断が長く続いたら、再起動の手順を案内する文言に切り替える (3.5 秒ごとの再試行のたびに確かめる)
            if (isOfflineBannerShown) updateOfflineBannerText();
        } finally {
            if (statusAbortController === currentController) {
                statusAbortController = null;
            }
            isFetchingStatus = false;
        }
    }

    const bannerReconnectBtn = document.getElementById('btn-banner-reconnect');
    if (bannerReconnectBtn) {
        // 「再接続」: 待っている問い合わせをやめて、すぐ状態を取り直す
        bannerReconnectBtn.addEventListener('click', () => {
            if (statusAbortController) {
                try { statusAbortController.abort(); } catch (e) {}
                statusAbortController = null;
            }
            isFetchingStatus = false;
            fetchStatus();
        });
    }

    // 機器のカードとグラフを作り直す。すべて作り直すので、値の更新は updateDeviceData に任せる。
    function renderDeviceGrid() {
        const deviceList = document.getElementById('device-list');
        if (!deviceList) return;
        deviceList.innerHTML = '';
        const CHART_LINE_COLORS = ['#3b82f6','#10b981','#f59e0b','#ec4899','#8b5cf6','#06b6d4','#f43f5e','#14b8a6'];
        Object.values(charts).forEach(c => { if (c) c.destroy(); });
        charts = {};
        if (dashboardUnifiedChart) {
            try { dashboardUnifiedChart.destroy(); } catch (e) {}
            dashboardUnifiedChart = null;
        }
        const groups = {};
        devices.forEach(d => {
            const g = d.group || 'Ungrouped';
            if (!groups[g]) groups[g] = [];
            groups[g].push(d);
        });
        if (groups['Ungrouped'] && groups['Ungrouped'].length === 0) delete groups['Ungrouped'];
        const savedOrderStr = localStorage.getItem('groupOrder');
        let savedOrder = [];
        try { if (savedOrderStr) savedOrder = JSON.parse(savedOrderStr); } catch (e) {}
        const groupNames = Object.keys(groups).sort((a, b) => {
            const idxA = savedOrder.indexOf(a), idxB = savedOrder.indexOf(b);
            return (idxA === -1 && idxB === -1) ? 0 : (idxA === -1) ? 1 : (idxB === -1) ? -1 : idxA - idxB;
        });
        let activeTab = localStorage.getItem('activeDashboardTab') || 'all';
        if (activeTab !== 'all' && !groupNames.includes(activeTab)) activeTab = 'all';

        const tabsContainer = document.getElementById('dashboard-group-tabs');
        if (tabsContainer) {
            tabsContainer.innerHTML = '';
            ['all', ...groupNames].forEach(tab => {
                const btn = document.createElement('button');
                btn.className = `btn secondary-btn dashboard-tab-btn ${activeTab === tab ? 'active' : ''}`;
                btn.textContent = tab === 'all' ? 'すべてのグループ' : tab;
                // 選んだタブを覚えて (次に開いたときも同じタブにする)、表示を作り直す
                btn.addEventListener('click', () => { localStorage.setItem('activeDashboardTab', tab); renderDeviceGrid(); });
                tabsContainer.appendChild(btn);
            });
        }

        const monitoredGlobal = devices.filter(d => {
            if (d.enabled === false) return false;
            if (ultraHighFreqActive && ultraHighFreqTargetSet.size > 0) {
                return ultraHighFreqTargetSet.has(d.ip);
            }
            return true;
        });
        // グラフに描く機器: 超高頻度モードでも、5.0s間隔で監視を続けている機器を含めて表示する
        // (0.1s対象機器を先頭にして、カードの色とグラフの線の色をそろえる)
        const chartGlobal = monitoredGlobal.concat(devices.filter(d => d.enabled !== false && !monitoredGlobal.includes(d)));
        const chartColorOf = (d) => CHART_LINE_COLORS[Math.max(0, chartGlobal.indexOf(d)) % CHART_LINE_COLORS.length] || '#3b82f6';
        for (const groupName of groupNames) {
            let groupDevices = groups[groupName].slice().sort((a, b) => (a.enabled !== false ? 0 : 1) - (b.enabled !== false ? 0 : 1));
            if (activeTab === 'all') {
                groupDevices = groupDevices.filter(d => monitoredGlobal.includes(d));
            }
            if (groupDevices.length === 0) continue;

            const section = document.createElement('div');
            section.className = 'group-section';
            section.style.display = (activeTab === 'all' || groupName === activeTab) ? 'flex' : 'none';
            section.innerHTML = `<div class="group-header" style="font-size:1.1rem; font-weight:700; color:var(--text-main); border-bottom:2px solid var(--glass-border); padding-bottom:5px; margin-bottom:10px;"><span>${escapeHTML(groupName)}</span></div>`;
            const grid = document.createElement('div');
            grid.className = 'group-grid';
            grid.style.display = 'flex'; grid.style.flexDirection = 'column'; grid.style.gap = '8px';
            groupDevices.forEach(d => {
                const ip = d.ip, safeIpId = ip.replace(/\./g, '-');
                // ── Dual-rate mode check ──
                const isUltraTarget = ultraHighFreqActive && ultraHighFreqTargetSet.has(ip);
                const isPausedState = (d.enabled === false);

                const row = document.createElement('div');
                row.className = 'device-card glass-card' + (isPausedState ? ' paused' : '');
                row.id = `card-${safeIpId}`;
                row.style.position = 'relative';
                const color = !isPausedState ? chartColorOf(d) : 'transparent';
                const displayName = escapeHTML(d.name || ip);
                const rateBadge = ultraHighFreqActive ? (isUltraTarget ? '<span style="font-size:0.72rem; padding:1px 5px; border-radius:4px; background:rgba(251,191,36,0.2); color:var(--text-amber); font-weight:700; margin-left:4px;">0.1s</span>' : '<span style="font-size:0.72rem; padding:1px 5px; border-radius:4px; background:rgba(148,163,184,0.15); color:var(--text-slate); margin-left:4px;">5.0s</span>') : '';
                const checkBadge = (d.checkType === 'tcp' && d.port > 0) ? `<span style="font-size:0.72rem; padding:1px 5px; border-radius:4px; background:rgba(99,102,241,0.2); color:var(--text-indigo); font-weight:700; margin-left:4px;" title="TCPポート ${d.port} 死活監視">TCP:${d.port}</span>` : '';
                const conflictBadge = `<span id="conflict-badge-${safeIpId}" style="display:none; font-size:0.72rem; padding:1px 6px; border-radius:4px; background:rgba(239,68,68,0.25); color:var(--text-red); border:1px solid rgba(239,68,68,0.4); font-weight:700; margin-left:4px;" title="IPアドレス競合を検知中">🚨 IP競合</span>`;
                
                row.innerHTML = `
                    ${!isPausedState ? `<div style="position:absolute;left:0;top:0;bottom:0;width:4px;background:${color};border-radius:8px 0 0 8px;"></div>` : ''}
                    <div style="display:flex;align-items:center;gap:8px;flex:2.2;min-width:0;">
                        <div class="status-dot" id="dot-${safeIpId}"></div>
                        <div style="display:flex;flex-direction:column;overflow:hidden;">
                            <div style="display:flex;align-items:center;">
                                <span style="font-weight:600; font-size:0.98rem; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;" title="${displayName}">${displayName}</span>
                                ${rateBadge}
                                ${checkBadge}
                                ${conflictBadge}
                            </div>
                            <span style="font-size:0.78rem;color:var(--text-muted);">${escapeHTML(ip)}<span id="mac-${safeIpId}" style="font-family:monospace;">${d.mac ? ` / MAC: ${escapeHTML(d.mac)}` : ''}</span></span>
                        </div>
                    </div>
                    <div style="flex:1.1; min-width:0; display:flex; flex-direction:column; gap:3px;">
                        <span id="traffic-tx-${safeIpId}" style="font-size:0.78rem; color:var(--text-blue); white-space:nowrap;" title="SNMP 送信トラフィック速度 (Tx Mbps)">↑ TX: -</span>
                        <span id="traffic-rx-${safeIpId}" style="font-size:0.78rem; color:var(--text-green); white-space:nowrap;" title="SNMP 受信トラフィック速度 (Rx Mbps)">↓ RX: -</span>
                    </div>
                    <div style="flex:1.1; min-width:0; display:flex; flex-direction:column; gap:3px;">
                        <span id="loss-${safeIpId}" style="font-size:0.78rem; color:var(--text-slate); white-space:nowrap;" title="パケット損失率: 直近30回のPing送信に対する失敗割合 (%)">ロス: 0.0%</span>
                        <span id="jitter-${safeIpId}" style="font-size:0.78rem; color:var(--text-slate); white-space:nowrap;" title="ジッター (ms): 応答時間のブレ・揺らぎ (RFC 3550)。5ms未満が理想">揺らぎ: -</span>
                        ${d.obrEnabled ? `<button type="button" id="obr-${safeIpId}" class="obr-history-btn" style="font-size:0.78rem; color:var(--text-slate);" title="押すと無線履歴を表示します">📶 無線: 確認中...</button>` : ''}
</div>
                    <div style="display:flex;flex-direction:column;align-items:flex-end;gap:3px;flex-shrink:0;min-width:120px;">
                        <span class="header-latency" id="latency-${safeIpId}" style="min-width:50px;text-align:right;font-weight:700;" title="現在のPing応答遅延時間 (ms)">-</span>
                        <span id="minmax-${safeIpId}" style="font-size:0.78rem;white-space:nowrap;" title="セッション中の最大応答遅延 / 最小応答遅延 (ms)"><span style="color:var(--text-orange);">最大-</span> / <span style="color:var(--text-cyan);">最小-</span></span>
                        <span id="outage-${safeIpId}" style="font-size:0.78rem;white-space:nowrap;color:var(--text-slate);" title="最大瞬断時間: 連続してPingが途絶えた最長ミリ秒数 (ms)">瞬断最大: -</span>
                    </div>
                    <div style="display:flex;align-items:center;gap:6px;flex-shrink:0;">
                        <button class="device-detail-btn" data-ip="${ip}" title="ポート通信量・MTR経路・24h履歴の詳細診断を開きます">🔍 詳細</button>
                        <button class="toggle-monitor-btn" data-ip="${ip}" style="background:transparent;border:none;color:${!isPausedState ? 'var(--text-amber-strong)' : 'var(--text-emerald)'};cursor:pointer;font-size:1.1rem;" title="${!isPausedState ? '監視を一時停止' : '監視を再開'}">${!isPausedState ? '⏸' : '▶'}</button>
                    </div>`;
                grid.appendChild(row);
                ensureHistory(ip);
                if (!latencyStats[ip]) { latencyStats[ip] = { min: null, max: null }; }
                
                // Hover focus highlight on unified chart
                row.addEventListener('mouseenter', () => highlightChartDevice(ip));
                row.addEventListener('mouseleave', () => resetChartHighlight());

                const detailBtn = row.querySelector('.device-detail-btn');
                if (detailBtn) {
                    // 詳細を開く。e.stopPropagation() は、行そのもののクリックの処理まで動かないようにするため
                    detailBtn.addEventListener('click', (e) => {
                        e.stopPropagation();
                        openSnmpDetailsModal(d);
                    });
                }

                const obrHistoryBtn = row.querySelector('.obr-history-btn');
                if (obrHistoryBtn) {
                    // OBR の無線の履歴を開く
                    obrHistoryBtn.addEventListener('click', (e) => {
                        e.stopPropagation();
                        openObrHistoryModal(ip, d.name || ip);
                    });
                    // 素早く 2 回押しても、機器の詳細画面まで開かないようにする
                    obrHistoryBtn.addEventListener('dblclick', (e) => e.stopPropagation());
                }

                // 監視の ON/OFF を切り替えて、機器一覧を読み直す
                row.querySelector('.toggle-monitor-btn').addEventListener('click', async (e) => {
                    e.stopPropagation();
                    const res = await fetch('/api/device/toggle', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ip: ip }) });
                    if (res.ok) fetchDevices();
                });
                row.addEventListener('dblclick', () => openSnmpDetailsModal(d));
            });
            section.appendChild(grid);
            deviceList.appendChild(section);
        }

        applyFailureSort();

        // グラフ描画: 'all' なら全監視デバイス、個別グループ選択中ならそのグループのデバイスを表示
        let chartDevices = (activeTab === 'all')
            ? chartGlobal
            : chartGlobal.filter(d => ((d.group && d.group.trim()) ? d.group.trim() : 'Ungrouped') === activeTab);
        
        // グループ内に有効な監視デバイスがない場合のフォールバック（グループ内の全機器または全監視機器）
        if (chartDevices.length === 0) {
            if (activeTab !== 'all') {
                const inGroup = devices.filter(d => ((d.group && d.group.trim()) ? d.group.trim() : 'Ungrouped') === activeTab);
                chartDevices = inGroup.length > 0 ? inGroup : monitoredGlobal;
            } else {
                chartDevices = devices;
            }
        }

        const unifiedChartContainer = document.getElementById('dashboard-unified-chart-container');
        if (unifiedChartContainer) {
            unifiedChartContainer.innerHTML = '';
            if (chartDevices.length > 0) {
                const chartTitle = (activeTab === 'all') ? '全デバイス の遅延推移 (ms)' : `グループ [${activeTab}] の遅延推移 (ms)`;
                const unifiedChartDiv = document.createElement('div');
                unifiedChartDiv.className = 'dashboard-unified-chart';
                unifiedChartDiv.innerHTML = `<div style="font-size:0.8rem;color:var(--text-muted);font-weight:600;margin-bottom:10px;">${escapeHTML(chartTitle)}</div><div style="flex:1;position:relative;width:100%;height:calc(100% - 25px);"><canvas id="dashboard-unified-canvas"></canvas></div>`;
                unifiedChartContainer.appendChild(unifiedChartDiv);
                // 超高頻度モードで5.0s間隔の機器は、点線と「(5.0s)」の表記で0.1s対象と見分けられるようにする
                const isSlowRate = (d) => ultraHighFreqActive && ultraHighFreqTargetSet.size > 0 && !ultraHighFreqTargetSet.has(d.ip);
                const datasets = chartDevices.map(d => ({
                    label: (d.name || d.ip) + (isSlowRate(d) ? ' (5.0s)' : ''),
                    deviceIp: d.ip,
                    data: (latencyHistory[d.ip] && latencyHistory[d.ip].length > 0) ? latencyHistory[d.ip].slice() : Array(getHistoryLength()).fill(null),
                    borderColor: chartColorOf(d),
                    originalColor: chartColorOf(d),
                    borderDash: isSlowRate(d) ? [6, 4] : [],
                    backgroundColor: 'transparent', 
                    borderWidth: 2, 
                    pointRadius: getHistoryLength() > 30 ? 0 : 2, 
                    fill: false, 
                    spanGaps: false,
                    tension: getHistoryLength() > 30 ? 0.2 : 0.4 
                }));
                const labelIp = (chartDevices[0] && chartDevices[0].ip && timeHistory[chartDevices[0].ip]) ? chartDevices[0].ip : (monitoredGlobal[0] ? monitoredGlobal[0].ip : null);
                const chartLabels = (labelIp && timeHistory[labelIp]) ? timeHistory[labelIp] : Array(getHistoryLength()).fill('');
                const isDayTheme = (document.documentElement.getAttribute('data-theme') === 'day');
                const uTick = isDayTheme ? '#1e293b' : 'rgba(200,210,230,0.9)';
                const uGrid = isDayTheme ? 'rgba(15, 23, 42, 0.25)' : 'rgba(200,210,230,0.25)';
                const uBorder = isDayTheme ? 'rgba(15, 23, 42, 0.6)' : 'rgba(200,210,230,0.6)';
                const uLegend = isDayTheme ? '#0f172a' : 'rgba(200,210,230,0.9)';
                dashboardUnifiedChart = new Chart(unifiedChartDiv.querySelector('canvas').getContext('2d'), {
                    type: 'line', data: { labels: chartLabels, datasets },
                    options: { responsive: true, maintainAspectRatio: false, animation: { duration: 0 },
                        scales: {
                            x: {
                                ticks: { maxTicksLimit: 10, font: { size: 12 }, color: uTick },
                                grid: { color: uGrid, lineWidth: 1 },
                                border: { color: uBorder, width: 1 }
                            },
                            y: {
                                min: 0, grace: '15%',
                                ticks: { font: { size: 12 }, color: uTick },
                                grid: { color: uGrid, lineWidth: 1 },
                                border: { color: uBorder, width: 1 }
                            }
                        },
                        plugins: { 
                            legend: { 
                                display: true, 
                                position: 'bottom', 
                                labels: { font: { size: 11 }, color: uLegend, usePointStyle: true, boxWidth: 15 },
                                onClick: (e, legendItem, legend) => {
                                    const index = legendItem.datasetIndex;
                                    const ci = legend.chart;
                                    const meta = ci.getDatasetMeta(index);
                                    meta.hidden = meta.hidden === null ? !ci.data.datasets[index].hidden : null;
                                    ci.update();
                                }
                            }, 
                            tooltip: { enabled: true, mode: 'index', intersect: false } 
                        }
                    }
                });
            }
        }
    }

    // Chart Focus Highlight Helpers
    function highlightChartDevice(targetIp) {
        if (!dashboardUnifiedChart) return;
        dashboardUnifiedChart.data.datasets.forEach(ds => {
            if (ds.deviceIp === targetIp) {
                ds.borderColor = ds.originalColor || ds.borderColor;
                ds.borderWidth = 3;
            } else {
                ds.borderColor = 'rgba(148, 163, 184, 0.12)';
                ds.borderWidth = 1;
            }
        });
        dashboardUnifiedChart.update('none');
    }

    // 全機器のグラフで強調した線を、元の色と太さに戻す。
    function resetChartHighlight() {
        if (!dashboardUnifiedChart) return;
        dashboardUnifiedChart.data.datasets.forEach(ds => {
            ds.borderColor = ds.originalColor || ds.borderColor;
            ds.borderWidth = 2;
        });
        dashboardUnifiedChart.update('none');
    }

    // Helper to start iperf from Dashboard
    function startIperfFromDashboard(ip) {
        const duration = 10;
        const iperfViewBwInp = document.getElementById('iperf-view-bw-thresh');
        const bwThresh = (iperfViewBwInp && iperfViewBwInp.value) ? parseFloat(iperfViewBwInp.value) || 10 : (systemConfig.bwThreshMbps || 10);
        showToast('info', '🚀 Iperf計測開始', `${ip} に対して帯域計測を開始します (閾値: ${bwThresh} Mbps)...`, 2000);
        fetch(`/api/iperf?action=start&ip=${encodeURIComponent(ip)}&t=${duration}&bw=${bwThresh}`)
            .then(res => res.json())
            .then(data => {
                if (data.status !== 'started') showToast('error', '❌ 計測失敗', data.error || '計測を開始できませんでした。');
            });
    }

    // ── Sidebar Status Summary Updater ─────────────────────────────────────
    function updateSidebarSummary(statusData) {
        let onlineCount = 0;
        let offlineCount = 0;
        let pausedCount = 0;

        devices.forEach(d => {
            if (d.enabled === false) {
                pausedCount++;
            } else {
                const data = statusData[d.ip];
                if (data && data.status === "Success") {
                    onlineCount++;
                } else if (data && (data.status === "Failed" || data.status === "Error")) {
                    offlineCount++;
                } else if (data && data.status === "Paused") {
                    pausedCount++;
                } else {
                    onlineCount++; // Default optimistic state
                }
            }
        });

        const onlineEl = document.getElementById('summary-online-count');
        const offlineEl = document.getElementById('summary-offline-count');
        const pausedEl = document.getElementById('summary-paused-count');

        if (onlineEl) onlineEl.textContent = onlineCount;
        if (offlineEl) offlineEl.textContent = offlineCount;
        if (pausedEl) pausedEl.textContent = pausedCount;
    }

    // ── Heatmap / Timeline Component Updater ────────────────────────────────
    function updateHeatmapTimeline(statusData) {
        const container = document.getElementById('dashboard-heatmap-container');
        if (!container) return;

        const monitoredDevices = devices.filter(d => d.enabled !== false);
        if (monitoredDevices.length === 0) {
            container.innerHTML = '<div style="font-size:0.8rem; color:var(--text-muted); padding:4px;">監視中の機器はありません。</div>';
            return;
        }

        const warnLat = parseFloat(threshLatencyEl ? threshLatencyEl.value : 100) || 100;

        // Prune stale device elements that are no longer active
        const activeSafeIds = new Set(monitoredDevices.map(d => `heatmap-item-${d.ip.replace(/\./g, '-')}`));
        Array.from(container.children).forEach(child => {
            if (!child.id || !child.id.startsWith('heatmap-item-')) {
                child.remove();
            } else if (!activeSafeIds.has(child.id)) {
                child.remove();
            }
        });

        monitoredDevices.forEach(d => {
            const ip = d.ip, safeIpId = ip.replace(/\./g, '-');
            let itemEl = document.getElementById(`heatmap-item-${safeIpId}`);
            if (!itemEl) {
                itemEl = document.createElement('div');
                itemEl.className = 'heatmap-device-item';
                itemEl.id = `heatmap-item-${safeIpId}`;
                itemEl.innerHTML = `
                    <span class="heatmap-device-name" title="${escapeHTML(d.name || ip)}">${escapeHTML(d.name || ip)}</span>
                    <div class="heatmap-bars" id="heatmap-bars-${safeIpId}"></div>
                `;
                container.appendChild(itemEl);
            }

            const barsEl = document.getElementById(`heatmap-bars-${safeIpId}`);
            if (barsEl && latencyHistory[ip]) {
                const history = latencyHistory[ip].slice(-HEATMAP_BAR_COUNT);
                const stHist = (statusHistory[ip] || []).slice(-HEATMAP_BAR_COUNT);
                const barsHtml = history.map((lat, idx) => {
                    let bg = '#64748b'; // paused / null
                    let title = '停止 / データなし';
                    if (lat !== null) {
                        // 遅延は閾値未満でも、揺らぎ・ロス率で「警告」判定された時点は黄色で表示する
                        if (lat >= warnLat || stHist[idx] === 'Warning') {
                            bg = '#f59e0b';
                            title = (lat >= warnLat) ? `高遅延: ${lat}ms` : `警告 (揺らぎ/ロス): ${lat}ms`;
                        } else {
                            bg = '#10b981';
                            title = `正常: ${lat}ms`;
                        }
                    } else {
                        const st = statusData[ip]?.status;
                        if (st === 'Failed' || st === 'Error') {
                            bg = '#ef4444';
                            title = '障害 / オフライン';
                        }
                    }
                    return `<div class="heatmap-bar-seg" style="background:${bg};" title="${title}"></div>`;
                }).join('');
                barsEl.innerHTML = barsHtml;
            }
        });
    }

    // 機器の状態に応じて画面の通知 (トースト) と警告音を出す
    // (カードを表示していない機器 = 超高頻度モードの5.0s間隔の機器 にも通知が出るよう、カード更新とは分けている)
    // ※ 状態データ (data) には機器名が含まれないため、名前は機器一覧 (d.name) から取る (以前は常にIPが表示されていた)
    // OBR の無線接続状況を、画面に出す文字にする (カード・構成図の共通処理)
    function describeObrStatus(obr) {
        if (!obr) return { text: '📶 無線: 確認中...', short: '無線: 確認中', detail: '', color: '#94a3b8' };
        switch (obr.state) {
            case 'Connected': {
                const signal = (obr.signalDbm !== null && obr.signalDbm !== undefined) ? `${obr.signalDbm} dBm` : '';
                // 電波の強さの目安: -67 dBm より弱いと通信が不安定になりやすい
                const color = (obr.signalDbm !== null && obr.signalDbm !== undefined && obr.signalDbm < -75) ? '#f87171'
                    : (obr.signalDbm !== null && obr.signalDbm !== undefined && obr.signalDbm < -67) ? '#f59e0b' : '#10b981';
                // lines: カードと構成図で「1 行目 = SSID、2 行目 = 電波の強さ」に分けて表示するための値。
                //   1 行にまとめると、長い SSID のときに隣の欄 (応答時間など) へはみ出して重なっていた。
                // 「接続速度」は OBR と親機の間の電波で出せる上限の速さ (リンク速度) で、
                //   実際に流れている通信量 (↑TX / ↓RX) とは別の値。混同しないよう「接続」と書いている。
                return {
                    text: `📶 ${obr.ssid} / ${signal} / 接続 ${obr.txBitrate}`,
                    short: `${obr.ssid} ${signal}`,
                    // 2 行目が空 (電波の強さも接続速度もない) ときは行ごと入れない。空の行を入れると、カードに空白の行が出て高さがずれる
                    lines: [`📶 ${obr.ssid}`, [signal, obr.txBitrate ? `接続 ${obr.txBitrate}` : ''].filter(Boolean).join(' / ')].filter(Boolean),
                    ssid: obr.ssid,
                    signal,
                    detail: `SSID: ${obr.ssid}\nアクセスポイント: ${obr.bssid || '-'}\nチャンネル: ${obr.channel}\n電波の強さ: ${signal}\n接続速度 (電波で出せる上限。実際の通信量ではありません): ${obr.txBitrate}\n確認日時: ${obr.checkedAt}`,
                    color
                };
            }
            case 'Disconnected': return { text: '📵 無線: 未接続', short: '無線: 未接続', detail: `アクセスポイントに接続していません\n確認日時: ${obr.checkedAt}`, color: '#f87171' };
            case 'LoginFailed': return { text: '🔒 無線: ログイン失敗', short: '無線: ログイン失敗', detail: 'OBR にログインできません。パスワードを確認してください（5分おきに再確認します）', color: '#f59e0b' };
            case 'NoPassword': return { text: '🔒 無線: パスワード未設定', short: '無線: PW未設定', detail: '機器の編集画面で OBR のパスワードを設定してください', color: '#f59e0b' };
            case 'DecryptFailed': return { text: '🔒 無線: パスワード復号不可', short: '無線: 復号不可', detail: 'パスワードを保存した Windows ユーザーで起動してください', color: '#f59e0b' };
            default: return { text: '📶 無線: 取得不可', short: '無線: 取得不可', detail: `OBR の管理画面に接続できません\n確認日時: ${obr.checkedAt}`, color: '#94a3b8' };
        }
    }

    // 機器の状態を見て、通知と警告音を出す。親の機器の障害で抑えているときは出さない (同じ原因の通知が並ばないように)。
    function raiseDeviceAlerts(d, data) {
const ip = d.ip;
        const label = d.name || ip;
        const isSuppressed = isAlertSuppressed(ip) || data.isSuppressed;
        if (isSuppressed) return;
        if ((data.status === "Failed" || data.status === "Error") && canAlert(ip, 'offline')) {
            showToast('error', `🔴 ${label} オフライン`, `IP: ${ip} 応答なし`, 5000);
            playAlertSound('error');
        } else if (data.status === "Warning" && canAlert(ip, 'warning')) {
            showToast('warning', `⚠️ ${label} 警告状態 (遅延/瞬断)`, `IP: ${ip} 遅延: ${data.latency != null ? data.latency + 'ms' : '単発断'}`, 4000);
            playAlertSound('warning');
        }
        const warnLat = parseFloat(threshLatencyEl.value) || 100;
        if ((data.status === "Success" || data.status === "Warning") && data.latency !== null && data.latency >= warnLat && canAlert(ip, 'latency')) {
            showToast('warning', `⚠️ ${label} 高遅延検知`, `IP: ${ip} 遅延: ${data.latency}ms (閾値: ${warnLat}ms)`, 5000);
            playAlertSound('warning');
        }
        if (d.obrEnabled && data.obr) {
            if (data.obr.state === 'Disconnected' && canAlert(ip, 'obr')) {
                showToast('warning', `📵 ${label} 無線未接続`, `IP: ${ip} アクセスポイントに接続していません`, 5000);
                playAlertSound('warning');
            } else if (data.obr.state === 'LoginFailed' && canAlert(ip, 'obrLogin')) {
                showToast('warning', `🔒 ${label} ログイン失敗`, `IP: ${ip} OBR のパスワードを確認してください`, 5000);
            }
        }
}

    // 取得した監視データをカードとグラフへ反映する。頻繁に呼ばれるので、作り直さず値だけを書き換える。
    function updateDeviceData(statusData) {
        devices.forEach(d => {
            const ip = d.ip, safeIpId = ip.replace(/\./g, '-');
            let data = statusData[ip];
            
            // Backup valid status data for topology
            if (data && data.status && data.status !== "Paused") {
                topologyLastValidStatus[ip] = { ...data };
            }

            const dotEl = document.getElementById(`dot-${safeIpId}`), latencyEl = document.getElementById(`latency-${safeIpId}`);
            if (!dotEl || !latencyEl) {
                // 画面にカードがない機器 (超高頻度モードで5.0s間隔の機器など) も、グラフ用の履歴だけは記録する
                if (data && d.enabled !== false) {
                    pushLatencyHistory(ip, data);
                    raiseDeviceAlerts(d, data);
                }
                return;
            }

            if (data) {
                const isSuppressed = isAlertSuppressed(ip) || data.isSuppressed;
                const statusClass = (data.status === "Success" || data.status === "Online") 
                    ? 'success' 
                    : (data.status === "Warning")
                        ? 'warning'
                        : (data.status === "Failed" || data.status === "Error" || data.status === "Offline") 
                            ? (isSuppressed ? 'unreachable' : 'error') 
                            : 'paused';
                dotEl.className = 'status-dot ' + statusClass;

                raiseDeviceAlerts(d, data);

                const warnLat = parseFloat(threshLatencyEl.value) || 100;
                if ((data.status === "Success" || data.status === "Warning") && data.latency !== null) {
                    latencyEl.textContent = `${data.latency} ms`;
                    latencyEl.className = 'header-latency' + (data.status === "Warning" || data.latency >= warnLat ? ' bad' : '');
                    // Update per-session min/max
                    if (!latencyStats[ip]) latencyStats[ip] = { min: null, max: null };
                    if (latencyStats[ip].min === null || data.latency < latencyStats[ip].min) latencyStats[ip].min = data.latency;
                    if (latencyStats[ip].max === null || data.latency > latencyStats[ip].max) latencyStats[ip].max = data.latency;
                } else {
                    if (data.status === "Paused") {
                        latencyEl.textContent = '-- ms';
                        latencyEl.className = 'header-latency paused-text';
                    } else if (data.status === "Failed" || data.status === "Error" || data.status === "Offline") {
                        latencyEl.textContent = isSuppressed ? '到達不能 (親障害)' : 'タイムアウト';
                        latencyEl.className = 'header-latency ' + (isSuppressed ? 'unreachable-text' : 'bad');
                    } else {
                        latencyEl.textContent = '-- ms';
                        latencyEl.className = 'header-latency';
                    }
                }
                // Refresh min/max display
                const minmaxEl = document.getElementById(`minmax-${safeIpId}`);
                if (minmaxEl && latencyStats[ip]) {
                    const mn = latencyStats[ip].min, mx = latencyStats[ip].max;
                    minmaxEl.innerHTML = `<span style="color:var(--text-orange);">最大${mx !== null ? mx + ' ms' : '-'}</span> / <span style="color:var(--text-cyan);">最小${mn !== null ? mn + ' ms' : '-'}</span>`;
                }
                // Refresh Packet Loss & Jitter display
                const obrEl = document.getElementById(`obr-${safeIpId}`);
                if (obrEl) {
                    const obrView = describeObrStatus(data.obr);
                    // 接続中は「SSID」と「電波の強さ / 接続速度」を 2 行に分ける (改行は CSS の white-space: pre-line で表示される)
                    obrEl.textContent = obrView.lines ? obrView.lines.join('\n') : obrView.text;
                    obrEl.style.color = themeTextColor(obrView.color);
                    obrEl.title = (obrView.detail ? obrView.detail + '\n' : '') + '押すと無線履歴を表示します';
                }
                const lossEl = document.getElementById(`loss-${safeIpId}`);
const jitterEl = document.getElementById(`jitter-${safeIpId}`);
                if (lossEl) {
                    const lossRate = (data.packetLossRate != null) ? data.packetLossRate : 0.0;
                    lossEl.textContent = `ロス: ${lossRate.toFixed(1)}%`;
                    lossEl.style.color = (lossRate > 0) ? 'var(--text-red)' : 'var(--text-muted)';
                }
                if (jitterEl) {
                    const jit = (data.avgJitter != null && data.avgJitter > 0) ? data.avgJitter : null;
                    jitterEl.textContent = `揺らぎ: ${jit !== null ? jit.toFixed(1) + 'ms' : '-'}`;
                    jitterEl.title = jit !== null ? `平均ジッター: ${jit.toFixed(2)}ms` : '';
                    jitterEl.style.color = (jit !== null && jit > 20) ? 'var(--text-amber)' : 'var(--text-muted)';
                }

                // Update max outage display
                const outageEl = document.getElementById(`outage-${safeIpId}`);
                if (outageEl) {
                    const maxSec   = (data.maxOutageSec     != null && data.maxOutageSec > 0)     ? data.maxOutageSec     : null;
                    const curSec   = (data.currentOutageSec != null && data.currentOutageSec > 0) ? data.currentOutageSec : 0;
                    const cnt600   = (data.outage600msCount != null) ? data.outage600msCount : 0;
                    const cnt5s    = (data.outage5sCount    != null) ? data.outage5sCount    : 0;
                    const fmtOutageMs = s => {
                        if (s == null || s <= 0) return '-';
                        const ms = Math.round(s * 1000);
                        return `${ms}ms`;
                    };
                    
                    // Build threshold labels from current config
                    const t1ms = (systemConfig.outageThresh1Ms) || 600;
                    const t2ms = (systemConfig.outageThresh2Ms) || 5000;
                    const fmtMs = ms => `${ms}ms`;
                    const cntParts = [];
                    if (cnt600 > 0) cntParts.push(`${fmtMs(t1ms)}以上: ${cnt600}回`);
                    if (cnt5s  > 0) cntParts.push(`${fmtMs(t2ms)}以上: ${cnt5s}回`);
                    const cntStr = cntParts.length > 0 ? cntParts.join(' / ') : '';

                    const isOffline = (data.status === 'Failed' || data.status === 'Error') && curSec > 0;
                    const evs = data.outageEvents || [];
                    let lastEvStr = '';
                    if (evs.length > 0) {
                        const lastEv = evs[evs.length - 1];
                        const sTime = (lastEv.StartTime || '').substring(11);
                        const eTime = (lastEv.EndTime || '').substring(11);
                        lastEvStr = `直近瞬断: ${sTime}～${eTime} (${lastEv.DurationMs}ms)`;
                    }

                    if (isOffline) {
                        outageEl.style.color = 'var(--text-red-strong)';
                        outageEl.textContent = `瞬断中: ${fmtOutageMs(curSec)}`;
                        let tooltip = `現在オフライン継続中: ${fmtOutageMs(curSec)}${curSec >= 1 ? ` (${curSec.toFixed(1)}秒)` : ''}`;
                        if (maxSec !== null) tooltip += ` / 過去最大瞬断: ${fmtOutageMs(maxSec)}`;
                        if (cntStr) tooltip += ` / ${cntStr}`;
                        if (lastEvStr) tooltip += ` / ${lastEvStr}`;
                        outageEl.title = tooltip;
                    } else if (maxSec !== null) {
                        outageEl.style.color = 'var(--text-orange)';
                        outageEl.textContent = `瞬断最大: ${fmtOutageMs(maxSec)}`;
                        let tooltip = `最大瞬断時間: ${fmtOutageMs(maxSec)}${maxSec >= 1 ? ` (${maxSec.toFixed(1)}秒)` : ''}`;
                        if (cntStr) tooltip += ` / ${cntStr}`;
                        if (lastEvStr) tooltip += ` / ${lastEvStr}`;
                        outageEl.title = tooltip;
                    } else {
                        outageEl.style.color = 'var(--text-slate)';
                        outageEl.textContent = '瞬断最大: -';
                        outageEl.title = data.status === 'Paused' ? '監視一時停止中' : '瞬断の発生なし（連続正常稼働中）';
                    }
                }
                pushLatencyHistory(ip, data);
                // ── TX / RX display ─────────────────
                const txEl = document.getElementById(`traffic-tx-${safeIpId}`);
                const rxEl = document.getElementById(`traffic-rx-${safeIpId}`);
                if (txEl && rxEl) {
                    // 構成図と同じ formatTrafficRate で丸め、カードと構成図の数字の桁をそろえる
                    txEl.textContent = `↑ TX: ${formatTrafficRate(data.tx) || '-'}`;
                    txEl.style.color = 'var(--text-blue)';
                    txEl.style.display = '';
                    rxEl.textContent = `↓ RX: ${formatTrafficRate(data.rx) || '-'}`;
                    rxEl.style.color  = 'var(--text-green)';
                    rxEl.style.display = '';
                }
                const macEl = document.getElementById(`mac-${safeIpId}`);
                if (macEl && data.mac && !macEl.textContent) {
                    macEl.textContent = ` / MAC: ${data.mac}`;
                }

                // ── IP競合バッジ・枠線警告の更新 ──
                const conflictBadgeEl = document.getElementById(`conflict-badge-${safeIpId}`);
                const cardEl = document.getElementById(`card-${safeIpId}`);
                if (data.ipConflict) {
                    if (conflictBadgeEl) {
                        conflictBadgeEl.style.display = 'inline-block';
                        conflictBadgeEl.title = `【IP競合検知】${data.ipConflict.reason} (検出MAC: ${data.ipConflict.detectedMac})`;
                    }
                    if (cardEl) {
                        cardEl.style.border = '1px solid rgba(239,68,68,0.6)';
                        cardEl.style.boxShadow = '0 0 12px rgba(239,68,68,0.2)';
                    }
                } else {
                    if (conflictBadgeEl) conflictBadgeEl.style.display = 'none';
                    if (cardEl && !cardEl.classList.contains('paused')) {
                        cardEl.style.border = '';
                        cardEl.style.boxShadow = '';
                    }
                }
            }
        });

        // 障害優先ソートが有効ならリアルタイムに順序更新
        applyFailureSort();

        // Update Sidebar Summary Chips
        updateSidebarSummary(statusData);

        // Update Heatmap / Timeline Component
        updateHeatmapTimeline(statusData);

        if (dashboardUnifiedChart) {
            const tab = localStorage.getItem('activeDashboardTab') || 'all';
            const mon = devices.filter(d => d.enabled !== false);
            const inTab = (tab === 'all') ? mon : mon.filter(d => ((d.group && d.group.trim()) ? d.group.trim() : 'Ungrouped') === tab);
            const targetDevices = inTab.length > 0 ? inTab : (mon.length > 0 ? mon : devices);
            const labelIp = (targetDevices[0] && targetDevices[0].ip && timeHistory[targetDevices[0].ip]) ? targetDevices[0].ip : (mon[0] ? mon[0].ip : null);
            if (labelIp && timeHistory[labelIp]) {
                dashboardUnifiedChart.data.labels = timeHistory[labelIp];
            }
            dashboardUnifiedChart.data.datasets.forEach(s => {
                if (latencyHistory[s.deviceIp]) {
                    s.data = latencyHistory[s.deviceIp];
                }
            });
            const vDash = document.getElementById('view-dashboard');
            if (vDash && vDash.classList.contains('active') && !document.hidden) {
                dashboardUnifiedChart.update('none');
            }
        }
        if (topologyLatencyChart) {
            const mon = devices.filter(d => d.enabled !== false);
            if (mon.length > 0) {
                topologyLatencyChart.data.labels = timeHistory[mon[0].ip] || Array(getHistoryLength()).fill('');
                const vTopo = document.getElementById('view-topology');
                if (vTopo && vTopo.classList.contains('active') && !document.hidden) {
                    topologyLatencyChart.update('none');
                }
            }
        }
    }

    // Tabs navigation click handlers
    const tabDashboard = document.getElementById('tab-dashboard');
    const tabTopology = document.getElementById('tab-topology');
    const tabIperf = document.getElementById('tab-iperf');
    const tabSyslog = document.getElementById('tab-syslog');
    const tabManage = document.getElementById('tab-manage');
    
    const viewDashboard = document.getElementById('view-dashboard');
    const viewTopology = document.getElementById('view-topology');
    const viewIperf = document.getElementById('view-iperf');
    const viewSyslog = document.getElementById('view-syslog');
    const viewManage = document.getElementById('view-manage');

    // 画面の上のタブを切り替える。
    function switchTab(tabId) {
        const tabs = [
            { btn: tabDashboard, view: viewDashboard },
            { btn: tabTopology, view: viewTopology },
            { btn: tabIperf, view: viewIperf },
            { btn: tabSyslog, view: viewSyslog },
            { btn: tabManage, view: viewManage }
        ];

        tabs.forEach(t => {
            if (t.btn && t.view) {
                if (t.btn.id === tabId) {
                    t.btn.classList.add('active');
                    t.btn.style.color = 'var(--text-main)';
                    t.view.classList.add('active');
                } else {
                    t.btn.classList.remove('active');
                    t.btn.style.color = 'var(--text-muted)';
                    t.view.classList.remove('active');
                }
            }
        });

        deactivateAllModes();
        stopFlowAnimation();
        if (tabId !== 'tab-topology' && isTheaterMode) {
            toggleTheaterMode();
        }
        
        if (tabId === 'tab-dashboard') {
            if (dashboardUnifiedChart && !document.hidden) {
                dashboardUnifiedChart.update('none');
            }
        } else if (tabId === 'tab-topology') {
            initTopology();
            if (animationFxEnabled && !document.hidden) {
                startFlowAnimation();
            }
        } else if (tabId === 'tab-iperf') {
            populateIperfDeviceList();
        } else if (tabId === 'tab-syslog') {
            fetchSyslogLogs();
            loadNtpStatus();   // NTP サーバーの状態は、開くたびに読み直す (bat で設定を変えたあとも最新を出すため)
        } else if (tabId === 'tab-manage') {
            renderManageList();
            populateConnectionsDropdown();
        }
    }

    if (tabDashboard) {
        tabDashboard.addEventListener('click', () => switchTab('tab-dashboard'));
    }
    if (tabTopology) {
        tabTopology.addEventListener('click', () => switchTab('tab-topology'));
    }
    if (tabIperf) {
        tabIperf.addEventListener('click', () => switchTab('tab-iperf'));
    }
    if (tabSyslog) {
        tabSyslog.addEventListener('click', () => switchTab('tab-syslog'));
    }
    if (tabManage) {
        tabManage.addEventListener('click', () => switchTab('tab-manage'));
    }

    // ── 開いた画面が、前から続いている監視のものかを知らせる ──
    // 目的: 画面を閉じても監視は続くので、開き直したときに「いつ始めた監視の続きか」がわかるようにする。
    //   新しく始めたつもりで、前の日からの記録に続けて記録してしまうのに気づけるようにするため。
    // 入力: health = /api/health の内容 (uptimeSec と sessionTimestamp を使う)
    // 結果: お知らせの文。始めたばかり (1 分未満) のときや、始めた時刻がわからないときは空の文字 (お知らせを出さない)
    function describeContinuedSession(health) {
        const uptimeSec = Number(health && health.uptimeSec) || 0;
        const m = /^(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})\d{2}$/.exec(String((health && health.sessionTimestamp) || ''));
        if (uptimeSec < 60 || !m) return '';
        const minutes = Math.floor(uptimeSec / 60);
        const hours = Math.floor(minutes / 60);
        const days = Math.floor(hours / 24);
        const elapsed = days > 0 ? `${days} 日 ${hours % 24} 時間` : hours > 0 ? `${hours} 時間 ${minutes % 60} 分` : `${minutes} 分`;
        return `この画面は、${Number(m[2])}/${Number(m[3])} ${m[4]}:${m[5]} に始めた監視の続きです（${elapsed}経過）。新しく始めるときは、「🛑 監視終了＆報告書」で終えてから Start-Monitor.bat を起動してください。`;
    }

    // 画面を新しく開いたときに 1 回だけ出す。再読み込み (F5) のたびに出ないよう、知らせた監視をタブごとに覚えておく
    // (sessionStorage はタブを閉じると消えるので、開き直したときにはまた出る)
    async function notifyContinuedSession() {
        try {
            const health = await (await fetch('/api/health', { cache: 'no-store' })).json();
            const seenKey = 'ndmSeenSession';
            let seen = '';
            try { seen = sessionStorage.getItem(seenKey) || ''; } catch (e) { /* 覚えられない設定のブラウザーでは、毎回出す */ }
            if (seen === health.sessionTimestamp) return;
            try { sessionStorage.setItem(seenKey, health.sessionTimestamp || ''); } catch (e) { /* 同上 */ }
            const message = describeContinuedSession(health);
            if (message) showToast('info', '監視は続いています', message, 15000);
        } catch (e) { /* お知らせが出ないだけなので、何もしない */ }
    }
    notifyContinuedSession();

    // ── Client Heartbeat & Auto-shutdown on browser close ──
    // Send periodic heartbeat every 2.5s to keep server alive.
    // Uses a Web Worker timer so Chrome/Edge background tab throttling (60s+) never interrupts heartbeats during long-term runs.
    const triggerHeartbeatFetch = () => {
        if (navigator.onLine !== false) {
            fetch('/api/heartbeat', { method: 'GET', cache: 'no-store' }).catch(() => {});
        }
    };
    let heartbeatWorkerStarted = false;
    try {
        if (window.Worker && window.Blob && window.URL) {
            const workerCode = 'setInterval(function(){ postMessage("hb"); }, 2500);';
            const blob = new Blob([workerCode], { type: 'application/javascript' });
            const hbWorker = new Worker(URL.createObjectURL(blob));
            hbWorker.onmessage = triggerHeartbeatFetch;
            heartbeatWorkerStarted = true;
        }
    } catch (e) {}
    if (!heartbeatWorkerStarted) {
        setInterval(triggerHeartbeatFetch, 2500);
    }

    // Send immediate heartbeat & refresh status when tab becomes visible or focused
    const sendImmediateHeartbeat = () => {
        if (navigator.onLine !== false && !document.hidden) {
            fetch('/api/heartbeat', { method: 'GET', cache: 'no-store' }).catch(() => {});
            if (typeof fetchStatus === 'function') {
                fetchStatus();
            }
        }
    };
    // 別のタブから戻ったとき: すぐ接続の合図を送り、表示中の構成図のアニメーションやグラフを最新に戻す
    document.addEventListener('visibilitychange', () => {
        if (!document.hidden) {
            sendImmediateHeartbeat();
            const viewTopo = document.getElementById('view-topology');
            if (viewTopo && viewTopo.classList.contains('active') && animationFxEnabled) {
                startFlowAnimation();
            }
            const viewDash = document.getElementById('view-dashboard');
            if (viewDash && viewDash.classList.contains('active') && dashboardUnifiedChart) {
                dashboardUnifiedChart.update('none');
            }
        } else {
            stopFlowAnimation();
        }
    });
    window.addEventListener('focus', sendImmediateHeartbeat);

    // 画面 (タブ) を閉じたことをサーバーに知らせる。監視を続けるか終えるかは、サーバーが設定で決める (標準は、続ける)
    const sendShutdownBeacon = (e) => {
        if (e && e.persisted) return;
        try {
            if (navigator.sendBeacon) {
                // reason=unload: ブラウザを閉じた・再読み込みしたときの合図 (監視を続ける設定では、サーバーは終わらない)
                navigator.sendBeacon('/api/shutdown?reason=unload');
            } else {
                fetch('/api/shutdown?reason=unload', { method: 'POST', keepalive: true }).catch(() => {});
            }
        } catch (err) {}
    };

    window.addEventListener('beforeunload', sendShutdownBeacon);
    // e.persisted は「戻る」ボタンで復帰できるように保存された場合で、閉じたわけではないので終了の合図を送らない
    window.addEventListener('pagehide', (e) => {
        if (e && e.persisted) return;
        sendShutdownBeacon(e);
    });

    // File Upload event listeners
    if (devImageFile) {
        // 機器の画像を選んだらすぐ /api/device/upload-image で送り、返った URL をフォームに入れる
        devImageFile.addEventListener('change', async (e) => {
            const file = e.target.files[0];
            if (!file) return;

            const ip = devIpInput.value.trim() || 'temp_device';
            const sanitizedIp = ip.split('\n')[0].split(',')[0].trim().replace(/\s/g, '_');

            const headers = {
                'X-Device-IP': sanitizedIp,
                'X-File-Name': encodeURIComponent(file.name)  // 日本語のファイル名もヘッダーで送れるようにする
            };

            try {
                submitDeviceBtn.disabled = true;
                submitDeviceBtn.textContent = '画像をアップロード中...';

                const response = await fetch('/api/device/upload-image', {
                    method: 'POST',
                    headers: headers,
                    body: file
                });

                if (response.ok) {
                    const data = await response.json();
                    if (data.path) {
                        devImageUrl.value = data.path;
                    }
                } else {
                    let reason = '';
                    try { reason = (await response.json()).error || ''; } catch (_) {}
                    alert('画像のアップロードに失敗しました。' + (reason ? '\n' + reason : ''));
                }
            } catch (err) {
                console.error('Error uploading file:', err);
                alert('画像のアップロードに失敗しました。');
            } finally {
                submitDeviceBtn.disabled = false;
                submitDeviceBtn.textContent = editOldIpInput.value ? '機器情報を更新' : '機器を保存';
            }
        });
    }

    if (devImageType) {
        // 画像の種類で「アップロード」を選んだときだけ、ファイルの選択欄を出す
        // (アップロード欄は最初 class="hidden" なので、setElementShown で出し入れする)
        devImageType.addEventListener('change', () => {
            if (devImageType.value === 'upload') {
                setElementShown(devImageUploadContainer, true);
            } else {
                setElementShown(devImageUploadContainer, false);
                devImageUrl.value = '';
            }
        });
    }

    // Connections / Parent Dropdown populator helper
    function populateConnectionsDropdown(excludeIp = '') {
        const parentSelects = [
            document.getElementById('dev-parent-ip'),
            document.getElementById('dev-connected-to'),
            document.getElementById('dev-connected-to-2'),
            document.getElementById('topo-parent-ip'),
            document.getElementById('topo-connected-to'),
            document.getElementById('topo-connected-to-2')
        ].filter(Boolean);

        parentSelects.forEach(sel => {
            const currentVal = sel.value;
            // 機器と、IP のない機器 (ハブ) を選べるようにする (fillParentOptions)
            // 2 本目の親の欄 (id が「-2」で終わるもの) の「なし」は、「最上位」の意味にならないので短くする
            const emptyLabel = sel.id.endsWith('-2') ? 'なし' : 'なし (最上位 / ルート機器)';
            fillParentOptions(sel, excludeIp, emptyLabel);
            if (currentVal && currentVal !== excludeIp) {
                // 選んであった親が一時停止中などで選択肢から消えたときも、選んだままにする (keepParentOption)
                keepParentOption(sel, currentVal, devices);
                sel.value = currentVal;
            }
        });
    }

    // Iperf View logic
    const iperfTargetSelect = document.getElementById('iperf-target-device');
    const iperfCustomTargetInput = document.getElementById('iperf-custom-target');
    const iperfToggleCustomBtn = document.getElementById('iperf-toggle-custom-target');
    const runIperfViewBtn = document.getElementById('run-iperf-view-btn');
    const stopIperfViewBtn = document.getElementById('stop-iperf-view-btn');
    const iperfViewDurationInput = document.getElementById('iperf-view-duration');
    const iperfViewOptionsInput = document.getElementById('iperf-view-options');
    const iperfViewBwThreshInput = document.getElementById('iperf-view-bw-thresh');
    const iperfViewResultContainer = document.getElementById('iperf-view-result-container');
    const iperfViewLoading = document.getElementById('iperf-view-loading');
    const iperfViewCountdown = document.getElementById('iperf-view-countdown');
    const iperfViewSummary = document.getElementById('iperf-view-summary');
    const iperfViewExecutedCommand = document.getElementById('iperf-view-executed-command');
    const iperfLiveConsole = document.getElementById('iperf-live-console');

    // MTR Logic Elements
    const runMtrBtn = document.getElementById('run-mtr-btn');
    const mtrLoading = document.getElementById('mtr-loading');
    const mtrConsole = document.getElementById('mtr-console');
    let mtrPollInterval = null;

    // History Logic Elements
    let historyLatencyChart = null;
    let historyTrafficChart = null;
    let iperfChart = null;

    let iperfUseCustomTarget = false;

    if (iperfToggleCustomBtn) {
        // 計測の相手を「登録した機器から選ぶ」か「手で入力する」かを切り替える
        iperfToggleCustomBtn.addEventListener('click', () => {
            iperfUseCustomTarget = !iperfUseCustomTarget;
            if (iperfUseCustomTarget) {
                iperfTargetSelect.style.display = 'none';
                iperfCustomTargetInput.classList.remove('hidden');
                iperfCustomTargetInput.style.display = 'block';
                iperfToggleCustomBtn.textContent = '登録デバイスから選択';
                iperfCustomTargetInput.focus();
            } else {
                iperfTargetSelect.style.display = 'block';
                iperfCustomTargetInput.classList.add('hidden');
                iperfCustomTargetInput.style.display = 'none';
                iperfToggleCustomBtn.textContent = 'カスタム入力に切替';
            }
        });
    }

    // 帯域測定の相手の一覧を作る。種類が PC の機器だけを出す。
    function populateIperfDeviceList() {
        if (!iperfTargetSelect) return;
        const currentVal = iperfTargetSelect.value;
        iperfTargetSelect.innerHTML = '<option value="">デバイスを選択してください</option>';
        
        // Filter only PC devices
        const pcDevices = devices.filter(d => d.image === 'pc');
        const sortedDevices = [...pcDevices].sort((a, b) => (a.name || a.ip).localeCompare(b.name || b.ip));
        sortedDevices.forEach(d => {
            const opt = document.createElement('option');
            opt.value = d.ip;
            opt.textContent = `${d.name && d.name !== d.ip ? d.name + ' (' + d.ip + ')' : d.ip}`;
            iperfTargetSelect.appendChild(opt);
        });
        
        if (currentVal) iperfTargetSelect.value = currentVal;
    }

    if (runIperfViewBtn) {
        // 帯域の計測の開始: /api/iperf で開始 → 0.2 秒ごとに action=status で出力を読んで表示 → 終わるか止められたら結果を表示する
        // 停止ボタンの処理は、この中で _stopHandler に入れる (計測ごとの変数を使うため)
        runIperfViewBtn.addEventListener('click', async () => {
            const ip = iperfUseCustomTarget ? iperfCustomTargetInput.value.trim() : iperfTargetSelect.value;
            if (!ip) {
                showToast('error', '❌ ターゲット未入力', '計測対象のデバイスを選択するか、ホスト名を入力してください。');
                return;
            }
            const duration = Math.min(3600, Math.max(1, parseInt(iperfViewDurationInput.value) || 5));   // サーバー側の上限 (1〜3600秒) に合わせる
            const options = iperfViewOptionsInput ? iperfViewOptionsInput.value : '';
            
            // UI Reset for new run
            runIperfViewBtn.disabled = true;
            if (stopIperfViewBtn) stopIperfViewBtn.style.display = 'inline-flex';
            if (iperfViewOptionsInput) iperfViewOptionsInput.disabled = true;
            if (iperfCustomTargetInput) iperfCustomTargetInput.disabled = true;
            if (iperfTargetSelect) iperfTargetSelect.disabled = true;
            
            iperfViewResultContainer.classList.remove('hidden');
            iperfViewResultContainer.style.display = 'block';
            
            iperfViewLoading.classList.remove('hidden');
            iperfViewLoading.style.display = 'flex';
            
            iperfLiveConsole.classList.remove('hidden');
            iperfLiveConsole.style.display = 'block';
            
            const liveSpeedCard = document.getElementById('iperf-live-speed-card');
            const liveSpeedVal = document.getElementById('iperf-live-speed-val');
            const liveSpeedUnit = document.getElementById('iperf-live-speed-unit');
            if (liveSpeedCard) {
                liveSpeedCard.classList.remove('hidden');
                liveSpeedCard.style.display = 'flex';
            }
            if (liveSpeedVal) liveSpeedVal.textContent = '0.00';

            iperfViewExecutedCommand.classList.add('hidden');
            iperfViewExecutedCommand.style.display = 'none';

            // Initialize iperf realtime chart
            if (iperfChart) {
                iperfChart.destroy();
                iperfChart = null;
            }
            const iperfChartContainer = document.getElementById('iperf-chart-container');
            if (iperfChartContainer) {
                iperfChartContainer.classList.remove('hidden');
                iperfChartContainer.style.display = 'block';
            }
            const iperfCtx = document.getElementById('iperf-realtime-chart');
            if (iperfCtx) {
                const isDayMode = document.documentElement.getAttribute('data-theme') === 'day';
                iperfChart = new Chart(iperfCtx.getContext('2d'), {
                    type: 'line',
                    data: {
                        labels: [],
                        datasets: [{
                            label: '帯域スループット (Mbps)',
                            data: [],
                            borderColor: '#3b82f6', // Beautiful Blue
                            backgroundColor: isDayMode ? 'rgba(59, 130, 246, 0.05)' : 'rgba(59, 130, 246, 0.1)',
                            borderWidth: 3,
                            pointRadius: 4,
                            pointBackgroundColor: '#60a5fa',
                            fill: true,
                            tension: 0.35
                        }]
                    },
                    options: {
                        responsive: true,
                        maintainAspectRatio: false,
                        animation: { duration: 150 },
                        scales: {
                            x: {
                                grid: { color: isDayMode ? 'rgba(15, 23, 42, 0.12)' : 'rgba(255, 255, 255, 0.05)' },
                                ticks: { color: isDayMode ? '#4b5563' : 'rgba(200, 210, 230, 0.8)', font: { size: 12 } }
                            },
                            y: {
                                beginAtZero: true,
                                grid: { color: isDayMode ? 'rgba(15, 23, 42, 0.12)' : 'rgba(255, 255, 255, 0.05)' },
                                ticks: { color: isDayMode ? '#4b5563' : 'rgba(200, 210, 230, 0.8)', font: { size: 12 } },
                                title: { display: true, text: 'Mbps', color: isDayMode ? '#0f172a' : 'rgba(200, 210, 230, 0.8)', font: { size: 12, weight: 'bold' } }
                            }
                        },
                        plugins: {
                            legend: { display: false },
                            tooltip: { enabled: true, mode: 'index', intersect: false }
                        }
                    }
                });
            }
            
            iperfViewSummary.innerHTML = ''; // Explicitly clear summary HTML
            
            // Visual feedback of resetting
            iperfLiveConsole.innerHTML = `<span style="color: var(--text-muted);">[${new Date().toLocaleTimeString()}]</span> > 新しい計測セッションを開始しています...<br>`;
            iperfLiveConsole.innerHTML += `> ターゲット: <span style="color: var(--primary); font-weight: bold;">${escapeHTML(ip)}</span><br>`;
            iperfLiveConsole.scrollTop = 0;
            
            // Countdown timer
            let remaining = duration + 2;
            iperfViewCountdown.textContent = remaining;
            // 残り秒数の表示を 1 秒ごとに減らす。表示だけで、計測の実際の進み具合とは連動しない
            const timer = setInterval(() => {
                remaining--;
                if (remaining >= 0) iperfViewCountdown.textContent = remaining;
                if (remaining <= 0) clearInterval(timer);
            }, 1000);

            if (iperfViewBwThreshInput) iperfViewBwThreshInput.disabled = true;

            // Stop-requested flag (set when user clicks stop button)
            let isStopRequested = false;
            let pollAbortController = null;

            // Attach stop handler BEFORE the polling loop starts so the button works immediately
            if (stopIperfViewBtn) {
                stopIperfViewBtn.disabled = false;
                stopIperfViewBtn._stopHandler = async () => {
                    if (isStopRequested) return; // prevent double-fire
                    isStopRequested = true;
                    stopIperfViewBtn.disabled = true;
                    stopIperfViewBtn.textContent = '中断中...';
                    // Abort any in-flight status fetch so the loop exits immediately
                    if (pollAbortController) {
                        try { pollAbortController.abort(); } catch(e) {}
                    }
                    try {
                        await fetch('/api/iperf?action=stop');
                    } catch(e) { /* ignore */ }
                };
            }

            try {
                // Step 1: Start Iperf in background
                const bwThresh = parseFloat(iperfViewBwThreshInput ? iperfViewBwThreshInput.value : (threshBandwidthEl ? threshBandwidthEl.value : 10)) || 10;
                const startRes = await fetch(`/api/iperf?action=start&ip=${encodeURIComponent(ip)}&t=${duration}&opts=${encodeURIComponent(options)}&bw=${bwThresh}`);
                const startData = await startRes.json();
                
                if (startData.command) {
                    iperfViewExecutedCommand.textContent = `実行コマンド: ${startData.command}`;
                    iperfViewExecutedCommand.classList.remove('hidden');
                    iperfViewExecutedCommand.style.display = 'block';
                    iperfLiveConsole.innerHTML += `> コマンド実行: <span style="color: var(--text-slate);">${escapeHTML(startData.command)}</span>\n\n`;
                }

                if (startData.status === 'started') {
                    // Step 2: Poll for status and output (200ms interval for snappier stop response)
                    let isRunning = true;
                    while (isRunning && !isStopRequested) {
                        await new Promise(resolve => setTimeout(resolve, 200));
                        if (isStopRequested) break;
                        try {
                            pollAbortController = new AbortController();
                            const statusRes = await fetch(`/api/iperf?action=status`, { signal: pollAbortController.signal });
                            const statusData = await statusRes.json();
                            
                            if (statusData.output) {
                                iperfLiveConsole.textContent = statusData.output;
                                iperfLiveConsole.scrollTop = iperfLiveConsole.scrollHeight;
                                updateIperfChart(statusData.output);

                                const latestSpeed = parseLatestIperfSpeed(statusData.output);
                                if (latestSpeed && liveSpeedVal && liveSpeedUnit) {
                                    liveSpeedVal.textContent = latestSpeed.val;
                                    liveSpeedUnit.textContent = latestSpeed.unit;
                                }
                            }
                            
                            if (statusData.running === false) {
                                isRunning = false;
                            }
                        } catch (fetchErr) {
                            if (isStopRequested) break; // aborted by stop button — normal
                            throw fetchErr;             // real network error — propagate
                        }
                    }
                    
                    if (isStopRequested) {
                        // Wait briefly for server to finish flushing the log
                        await new Promise(resolve => setTimeout(resolve, 600));
                        try {
                            const finalStatus = await fetch(`/api/iperf?action=status`);
                            const finalData = await finalStatus.json();
                            if (finalData.output) {
                                iperfLiveConsole.textContent = finalData.output;
                                iperfLiveConsole.scrollTop = iperfLiveConsole.scrollHeight;
                                updateIperfChart(finalData.output);
                            }
                        } catch(e) { /* ignore final-flush errors */ }
                        iperfViewSummary.innerHTML = `
                            <div style="font-size: 1.3rem; color: var(--text-amber-strong); margin-bottom: 8px; font-weight: 700;">⏹ 計測中断</div>
                            <div style="font-size: 0.9rem; color: var(--text-muted); margin-bottom: 12px;">それまでの計測データはログに保存されています。（Reports フォルダ配下）</div>
                            <a href="/api/iperf/log" download="iperf_results.log" class="btn secondary-btn" style="display:inline-flex; align-items:center; gap:6px; text-decoration:none; padding:8px 16px; border-radius:8px; font-size:0.85rem; font-weight:600;">📥 計測ログをダウンロード (iperf_results.log)</a>
                        `;
                    } else {
                        iperfViewSummary.innerHTML = `
                            <div style="font-size: 1.3rem; color: var(--text-lime); margin-bottom: 8px; font-weight: 700;">✅ 計測完了</div>
                            <div style="font-size: 0.9rem; color: var(--text-muted); margin-bottom: 12px;">計測結果ログおよび統計サマリーが Reports フォルダ配下に保存されました。</div>
                            <a href="/api/iperf/log" download="iperf_results.log" class="btn primary-btn" style="display:inline-flex; align-items:center; gap:6px; text-decoration:none; padding:8px 16px; border-radius:8px; font-size:0.85rem; font-weight:600;">📥 計測ログをダウンロード (iperf_results.log)</a>
                        `;
                    }
                } else {
                    iperfViewSummary.innerHTML = `<span style="color: var(--error);">&#10060; エラー: ${escapeHTML(startData.error || '計測を開始できませんでした')}</span>`;
                }
            } catch (err) {
                if (!isStopRequested) {
                    console.error('Iperf error:', err);
                    iperfViewSummary.innerHTML = `<span style="color: var(--error);">&#10060; 通信エラーが発生しました</span>`;
                }
            } finally {
                pollAbortController = null;
                clearInterval(timer);
                iperfViewLoading.classList.add('hidden');
                iperfViewLoading.style.display = 'none';
                runIperfViewBtn.disabled = false;
                if (stopIperfViewBtn) {
                    stopIperfViewBtn.style.display = 'none';
                    stopIperfViewBtn.disabled = false;
                    stopIperfViewBtn.textContent = '⏹ 計測を停止';
                    stopIperfViewBtn._stopHandler = null;
                }
                if (iperfViewOptionsInput) iperfViewOptionsInput.disabled = false;
                if (iperfViewBwThreshInput) iperfViewBwThreshInput.disabled = false;
                if (iperfCustomTargetInput) iperfCustomTargetInput.disabled = false;
                if (iperfTargetSelect) iperfTargetSelect.disabled = false;
            }
        });
    }

    // Stop button: delegates to per-run handler via closure
    if (stopIperfViewBtn) {
        // 停止の中身は、計測の開始時に _stopHandler へ入れた処理
        stopIperfViewBtn.addEventListener('click', () => {
            if (stopIperfViewBtn._stopHandler) {
                stopIperfViewBtn._stopHandler();
            }
        });
    }

    // =========================================================================
    // Iperf Server Mode Logic
    // =========================================================================
    const iperfSubtabClient = document.getElementById('iperf-subtab-client');
    const iperfSubtabServer = document.getElementById('iperf-subtab-server');
    const iperfClientSection = document.getElementById('iperf-client-section');
    const iperfServerSection = document.getElementById('iperf-server-section');

    const iperfServerPort = document.getElementById('iperf-server-port');
    const iperfServerStatusBadge = document.getElementById('iperf-server-status-badge');
    const iperfServerStatusDot = document.getElementById('iperf-server-status-dot');
    const iperfServerStatusText = document.getElementById('iperf-server-status-text');
    const iperfServerStartBtn = document.getElementById('iperf-server-start-btn');
    const iperfServerStopBtn = document.getElementById('iperf-server-stop-btn');
    const iperfServerLiveConsole = document.getElementById('iperf-server-live-console');
    const iperfServerUptime = document.getElementById('iperf-server-uptime');
    const iperfServerClearLogBtn = document.getElementById('iperf-server-clear-log-btn');

    let iperfServerPollTimer = null;
    let isIperfServerRunning = false;

    // 帯域測定の、クライアントとサーバーの画面を切り替える。
    function switchIperfSubtab(mode) {
        if (mode === 'server') {
            if (iperfSubtabServer) {
                iperfSubtabServer.style.background = 'var(--primary)';
                iperfSubtabServer.style.color = '#fff';
                iperfSubtabServer.classList.add('active');
            }
            if (iperfSubtabClient) {
                iperfSubtabClient.style.background = 'var(--lift-06)';
                iperfSubtabClient.style.color = 'var(--text-muted)';
                iperfSubtabClient.classList.remove('active');
            }
            if (iperfClientSection) iperfClientSection.style.display = 'none';
            if (iperfServerSection) iperfServerSection.style.display = 'flex';
            checkIperfServerStatus();
        } else {
            if (iperfSubtabClient) {
                iperfSubtabClient.style.background = 'var(--primary)';
                iperfSubtabClient.style.color = '#fff';
                iperfSubtabClient.classList.add('active');
            }
            if (iperfSubtabServer) {
                iperfSubtabServer.style.background = 'var(--lift-06)';
                iperfSubtabServer.style.color = 'var(--text-muted)';
                iperfSubtabServer.classList.remove('active');
            }
            if (iperfClientSection) iperfClientSection.style.display = 'block';
            if (iperfServerSection) iperfServerSection.style.display = 'none';
        }
    }

    if (iperfSubtabClient) iperfSubtabClient.addEventListener('click', () => switchIperfSubtab('client'));
    if (iperfSubtabServer) iperfSubtabServer.addEventListener('click', () => switchIperfSubtab('server'));

    // iperf3 サーバーの動作状態に合わせて、ボタンと出力を更新する。
    function updateIperfServerUI(running, port, startTime, output) {
        isIperfServerRunning = running;
        if (running) {
            if (iperfServerStartBtn) iperfServerStartBtn.style.display = 'none';
            if (iperfServerStopBtn) iperfServerStopBtn.style.display = 'inline-block';
            if (iperfServerPort) iperfServerPort.disabled = true;
            if (iperfServerStatusBadge) {
                iperfServerStatusBadge.style.background = 'rgba(16, 185, 129, 0.15)';
                iperfServerStatusBadge.style.color = 'var(--text-emerald)';
            }
            if (iperfServerStatusDot) {
                iperfServerStatusDot.style.background = '#10b981';
            }
            if (iperfServerStatusText) {
                iperfServerStatusText.textContent = `待受中 (ポート ${port || 5201})`;
            }
            if (iperfServerUptime && startTime) {
                iperfServerUptime.textContent = `開始: ${startTime}`;
            }
        } else {
            if (iperfServerStartBtn) iperfServerStartBtn.style.display = 'inline-block';
            if (iperfServerStopBtn) iperfServerStopBtn.style.display = 'none';
            if (iperfServerPort) iperfServerPort.disabled = false;
            if (iperfServerStatusBadge) {
                iperfServerStatusBadge.style.background = 'rgba(148, 163, 184, 0.15)';
                iperfServerStatusBadge.style.color = 'var(--text-muted)';
            }
            if (iperfServerStatusDot) {
                iperfServerStatusDot.style.background = '#94a3b8';
            }
            if (iperfServerStatusText) {
                iperfServerStatusText.textContent = 'サーバー停止中';
            }
            if (iperfServerUptime) {
                iperfServerUptime.textContent = '';
            }
        }

        if (iperfServerLiveConsole && typeof output === 'string') {
            if (output.trim()) {
                iperfServerLiveConsole.textContent = output;
                iperfServerLiveConsole.scrollTop = iperfServerLiveConsole.scrollHeight;
            } else if (!running) {
                iperfServerLiveConsole.innerHTML = '<div style="color:#94a3b8; text-align:center; padding:40px;">サーバーは停止しています。「▶️ サーバー起動」を押すとクライアントからの受信待機を開始します。</div>';
            }
        }
    }

    // iperf3 サーバーの状態をサーバーに聞いて、画面に反映する。
    async function checkIperfServerStatus() {
        try {
            const res = await fetch('/api/iperf/server/status');
            if (res.ok) {
                const data = await res.json();
                updateIperfServerUI(data.running, data.port, data.startTime, data.output);
                if (data.running && !iperfServerPollTimer) {
                    startIperfServerPolling();
                } else if (!data.running && iperfServerPollTimer) {
                    stopIperfServerPolling();
                }
            }
        } catch (e) {}
    }

    // iperf3 サーバーの状態の確認を 1 秒ごとに始める。
    function startIperfServerPolling() {
        if (iperfServerPollTimer) clearInterval(iperfServerPollTimer);
        iperfServerPollTimer = setInterval(checkIperfServerStatus, 1000);
    }

    // iperf3 サーバーの状態の確認を止める。
    function stopIperfServerPolling() {
        if (iperfServerPollTimer) {
            clearInterval(iperfServerPollTimer);
            iperfServerPollTimer = null;
        }
    }

    if (iperfServerStartBtn) {
        // iperf3 サーバーの開始: 入力されたポート (標準は 5201) で /api/iperf/server/start を呼ぶ
        iperfServerStartBtn.addEventListener('click', async () => {
            const port = iperfServerPort ? parseInt(iperfServerPort.value, 10) || 5201 : 5201;
            iperfServerStartBtn.disabled = true;
            iperfServerStartBtn.textContent = '起動中...';
            try {
                const res = await fetch('/api/iperf/server/start', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ port: port })
                });
                const data = await res.json();
                if (res.ok && data.status === 'success') {
                    showToast('info', '🚀 iperf3 サーバー起動', `ポート ${port} で受信待機を開始しました。`, 3000);
                    updateIperfServerUI(true, port, new Date().toLocaleTimeString(), `=== iperf3 Server Started on Port ${port} ===\n`);
                    startIperfServerPolling();
                } else {
                    showToast('error', '❌ 起動失敗', data.error || 'サーバーの起動に失敗しました。');
                }
            } catch (err) {
                showToast('error', '❌ 通信エラー', 'サーバー起動リクエストに失敗しました。');
            } finally {
                iperfServerStartBtn.disabled = false;
                iperfServerStartBtn.textContent = '▶️ サーバー起動';
            }
        });
    }

    if (iperfServerStopBtn) {
        // iperf3 サーバーの停止: 止めたら状態の読み取りもやめる
        iperfServerStopBtn.addEventListener('click', async () => {
            iperfServerStopBtn.disabled = true;
            iperfServerStopBtn.textContent = '停止中...';
            try {
                const res = await fetch('/api/iperf/server/stop', { method: 'POST' });
                if (res.ok) {
                    showToast('info', '⏹ iperf3 サーバー停止', '受信待機サーバーを停止しました。', 2500);
                    stopIperfServerPolling();
                    checkIperfServerStatus();
                }
            } catch (err) {
                showToast('error', '❌ エラー', 'サーバー停止に失敗しました。');
            } finally {
                iperfServerStopBtn.disabled = false;
                iperfServerStopBtn.textContent = '⏹ サーバー停止';
            }
        });
    }

    if (iperfServerClearLogBtn) {
        // サーバーの出力の表示を消す。ログのファイルは消えない
        iperfServerClearLogBtn.addEventListener('click', async () => {
            await fetch('/api/iperf/server/clear-log', { method: 'POST' });
            if (iperfServerLiveConsole) {
                iperfServerLiveConsole.textContent = '=== Log Cleared ===\n';
            }
            showToast('info', 'ログ消去', 'サーバーログ表示を消去しました。', 2000);
        });
    }

    const topoFitBtn = document.getElementById('topo-fit-btn');
    if (topoFitBtn) {
        // 編集のモードを終えて、構成図の全体が見えるようにする
        topoFitBtn.addEventListener('click', () => {
            deactivateAllModes();
            if (networkInstance) networkInstance.fit();
        });
    }



    // Dynamic SVG node generator for Vis Network
    function createNodeSvg(name, ip, image, statusColor, txText, rxText, latencyText, isPaused = false, obrView = null) {
        const isDay = document.documentElement.getAttribute('data-theme') === 'day';
        
        let iconContent = '';
        const normalIconColor = isDay ? '#0f172a' : '#f8fafc';
        const mutedIconColor = isDay ? '#475569' : '#94a3b8';
        if (image && PREDEFINED_ICONS[image]) {
            iconContent = PREDEFINED_ICONS[image].replace(/#94a3b8/g, normalIconColor);
        } else if (image && image !== '') {
            iconContent = `<image href="${escapeXml(image)}" x="-2" y="-2" width="40" height="40" clip-path="url(#circle-clip)" preserveAspectRatio="xMidYMid slice"/>`;
        } else {
            iconContent = PREDEFINED_ICONS.server.replace(/#94a3b8/g, mutedIconColor);
        }

        const safeName = escapeXml(name || ip);
        const safeIp   = escapeXml(ip);
        const safeTx   = escapeXml(txText || '');
        const safeRx   = escapeXml(rxText || '');
        const safeLat  = escapeXml(latencyText || '');

        const txColor  = isDay ? '#1d4ed8' : '#60a5fa';  // blue
        const rxColor  = isDay ? '#047857' : '#34d399';  // green
        const latColor = themeTextColor(statusColor);

        // 文字の縦の位置 (SVG の高さは 175。外枠のカードは y=42〜173)
        //   アイコンの円の中心: y=80
        //   名前: y=122、IP: y=133
        //   応答時間: y=146 (あるとき)
        //   TX: y=158、RX: y=170 (あるとき)
        // 通信量の文字は以前 8.5 で小さく読みにくかったため 10.5 に大きくした。
        // 変更時の注意: 文字を大きくするときは、下の行 (y=170) がカードの枠 (y=173) からはみ出さないか確認する。
        let latTextHtml = '';
        let txTextHtml  = '';
        let rxTextHtml  = '';

        if (safeLat) {
            latTextHtml = `<text x="60" y="146" font-family="'Inter', sans-serif" font-size="11" font-weight="bold" fill="${latColor}" text-anchor="middle">${safeLat}</text>`;
        }
        if (safeTx) {
            txTextHtml = `<text x="60" y="158" font-family="'Inter', sans-serif" font-size="10.5" font-weight="bold" fill="${txColor}" text-anchor="middle">↑TX ${safeTx}</text>`;
        }
        if (safeRx) {
            rxTextHtml = `<text x="60" y="170" font-family="'Inter', sans-serif" font-size="10.5" font-weight="bold" fill="${rxColor}" text-anchor="middle">↓RX ${safeRx}</text>`;
        }
        // OBR は通信量の代わりに無線の接続状況を表示する (通信量はマウスを乗せると出る説明と、線の真ん中の数字に残る)
        // 接続中は「SSID」と「電波の強さ」を 2 行に分ける。1 行にまとめると長い SSID でカードの幅からはみ出していた。
        // 幅はカード (横 104) に収まるよう、半角 17 文字分で切り詰める (全角は 2 文字分)。
        if (obrView) {
            const obrColor = themeTextColor(obrView.color);
            const line1 = obrView.ssid !== undefined ? obrView.ssid : obrView.short;
            const line2 = obrView.ssid !== undefined ? obrView.signal : '';
            txTextHtml = `<text x="60" y="158" font-family="'Inter', sans-serif" font-size="10" font-weight="bold" fill="${obrColor}" text-anchor="middle">${escapeXml(truncateByWidth(line1, 17))}</text>`;
            rxTextHtml = line2 ? `<text x="60" y="170" font-family="'Inter', sans-serif" font-size="10" font-weight="bold" fill="${obrColor}" text-anchor="middle">${escapeXml(line2)}</text>` : '';
        }

        let cardBg = isDay ? 'rgba(255, 255, 255, 0.85)' : 'rgba(30, 41, 59, 0.6)';
        let cardStroke = isDay ? 'rgba(15, 23, 42, 0.12)' : 'rgba(255, 255, 255, 0.08)';
        let circleFill = isDay ? '#e2e8f0' : '#1e293b';
        let nameColor = isDay ? '#0f172a' : '#f8fafc';
        let ipColor = isDay ? '#475569' : '#94a3b8';

        if (isPaused) {
            cardBg = isDay ? 'rgba(255, 255, 255, 0.45)' : 'rgba(30, 41, 59, 0.35)';
            cardStroke = isDay ? 'rgba(15, 23, 42, 0.06)' : 'rgba(255, 255, 255, 0.05)';
        } else if (statusColor === '#ef4444') {
            cardBg = isDay ? 'rgba(220, 38, 38, 0.08)' : 'rgba(239, 68, 68, 0.15)';
            cardStroke = isDay ? 'rgba(220, 38, 38, 0.3)' : 'rgba(239, 68, 68, 0.3)';
        } else if (statusColor === '#f59e0b') {
            cardBg = isDay ? 'rgba(217, 119, 6, 0.08)' : 'rgba(245, 158, 11, 0.15)';
            cardStroke = isDay ? 'rgba(217, 119, 6, 0.3)' : 'rgba(245, 158, 11, 0.3)';
        } else if (statusColor === '#10b981') {
            cardBg = isDay ? 'rgba(255, 255, 255, 0.85)' : 'rgba(30, 41, 59, 0.6)';
            cardStroke = isDay ? 'rgba(16, 185, 129, 0.35)' : 'rgba(16, 185, 129, 0.3)';
        }

        return `
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="175" viewBox="0 0 120 175">
            <defs>
                <filter id="glow" x="-20%" y="-20%" width="140%" height="140%">
                    <feDropShadow dx="0" dy="0" stdDeviation="5" flood-color="${statusColor}" flood-opacity="0.8"/>
                </filter>
                <clipPath id="circle-clip">
                    <circle cx="18" cy="18" r="18"/>
                </clipPath>
            </defs>
            <rect x="8" y="42" width="104" height="131" rx="12" fill="${cardBg}" stroke="${cardStroke}" stroke-width="1.5" />
            <circle cx="60" cy="80" r="26" fill="${circleFill}" stroke="${statusColor}" stroke-width="4" filter="url(#glow)"/>
            <g transform="translate(42, 62)">
                ${iconContent}
            </g>
            <text x="60" y="122" font-family="'Inter', sans-serif" font-size="11" font-weight="bold" fill="${nameColor}" text-anchor="middle">${safeName}</text>
            <text x="60" y="133" font-family="'Inter', sans-serif" font-size="9" fill="${ipColor}" text-anchor="middle">${safeIp}</text>
            ${latTextHtml}
            ${txTextHtml}
            ${rxTextHtml}
        </svg>
        `;
    }

    // 機器の状態を構成図の色に変える。データがまだない機器は灰色。
    function getDeviceStatusColor(ip) {
        let data = window.lastStatusData ? window.lastStatusData[ip] : null;
        const threshLatency = parseFloat(threshLatencyEl.value) || 100;
        if (!data) return '#64748b';
        if (data.status === "Failed" || data.status === "Error" || data.status === "Offline") {
            if (isAlertSuppressed(ip) || data.isSuppressed) {
                return '#c084fc'; // 到達不能（紫）
            }
            return '#ef4444'; // 単独障害（赤）
        }
        // 警告 (遅延・揺らぎ・パケットロス) は応答がある状態なので、一時停止と同じ灰色にせず黄色で表示する
        if (data.status === "Warning") {
            return (data.latency !== null && data.latency >= threshLatency) ? '#ef4444' : '#f59e0b';
        }
        if (data.status === "Success" && data.latency !== null) {
            if (data.latency >= threshLatency) return '#ef4444';
            if (data.latency >= threshLatency * 0.7) return '#f59e0b';
            return '#10b981';
        }
        return '#64748b';
    }

    // 機器をつなぐ線の色と太さを、両端の機器の状態から決める。
    // 線の片方が IP のない機器 (ハブ) のときは、ハブには状態も通信量も無いので、機器の側の値で決まる:
    //   - 機器 → ハブ の線 (機器がハブの下): 機器自身の通信量を出す。機器が止まっていれば赤い点線
    //   - ハブ → 機器 の線 (ハブの上のスイッチなど): 通信量は「↑- / ↓-」(読み取れない)。スイッチが止まっていれば赤い点線
    //   - 原因の可能性があるハブ (suspectedHubIds) につながる線は、すべて赤い点線にする
    function getEdgeStyle(fromIp, toIp) {
        const fromDev = findTopologyItem(fromIp);
        const toDev = findTopologyItem(toIp);

        if (!fromDev || !toDev) {
            return {
                color: { color: '#3b82f6', highlight: '#60a5fa', hover: '#93c5fd' },
                width: 2.5,
                dashes: false,
                tx: 0, rx: 0, totalMbps: 0, isOffline: false
            };
        }

        const fromStatus = window.lastStatusData ? window.lastStatusData[fromIp] : null;
        const toStatus = window.lastStatusData ? window.lastStatusData[toIp] : null;
        const isOffline = ['Failed', 'Error'].includes(fromStatus?.status) || ['Failed', 'Error'].includes(toStatus?.status)
            || suspectedHubIds.has(fromIp) || suspectedHubIds.has(toIp);

        const hasWifiBand = (fromStatus?.wifiBand && fromStatus.wifiBand !== '') || 
                            (toStatus?.wifiBand && toStatus.wifiBand !== '');
        
        const isApToAp = (fromDev.image === 'ap' && toDev.image === 'ap');
        const isApToBridge = (fromDev.image === 'ap' && toDev.image === 'bridge') || 
                             (fromDev.image === 'bridge' && toDev.image === 'ap');
        
        const isWireless = hasWifiBand || isApToAp || isApToBridge;

        const warnLat = parseFloat(threshLatencyEl ? threshLatencyEl.value : 100) || 100;
        const fromLat = fromStatus?.latency || 0;
        const toLat = toStatus?.latency || 0;
        const isHighLatency = (fromLat >= warnLat) || (toLat >= warnLat);

        // 線の数字 (↑ = 子 → 親、↓ = 親 → 子) をどこから取るか:
        //   1. 親の機器 (スイッチなど) の「子がつながっているポート」の SNMP の値 (fromStatus.uplink)。
        //      サーバーが、手動で選んだポート → 親の MAC アドレス表から自動で見つけたポート の順に決める。
        //      線 1 本の量そのものなので、いちばん正確。子の機器が SNMP に対応していなくても出せる。
        //   2. 1 がないとき (親が SNMP 非対応・ポートが見つからない) は、子の機器自身の値。
        //      子の機器の全ポートの合計なので、子に複数の線があると線 1 本の量より多くなることがある。
        // 親の機器自身の値 (全ポートの合計) では補わない。線 1 本の量ではなく、数字が合わない原因になるため。
        // 線が 2 本目の親へのものなら uplink は使わない (uplink は最初の親へのポートの値のため)。
        const uplink = (fromStatus && fromStatus.uplink && fromStatus.uplink.parent === toIp) ? fromStatus.uplink : null;
        const uplinkHasRate = !!uplink && !isNaN(parseFloat(uplink.tx)) && !isNaN(parseFloat(uplink.rx));
        const src = uplinkHasRate ? uplink : fromStatus;
        let tx = 0, rx = 0;
        if (src) {
            if (src.tx && !isNaN(parseFloat(src.tx))) tx = parseFloat(src.tx);
            if (src.rx && !isNaN(parseFloat(src.rx))) rx = parseFloat(src.rx);
        }
        const totalMbps = tx + rx;
        // 通信量を実際に読み取れたか (読み取れて 0 Mbps の場合と、読み取れない場合を画面で区別するため)
        const hasTraffic = [src?.tx, src?.rx].some(v => !isNaN(parseFloat(v)));
        // 線の札に添えるポート名 (どのポートの値か利用者が確かめられるように)。親のポートの値を使っていないときは空
        const portLabel = uplinkHasRate ? (uplink.portName || '') : '';

        if (isOffline) {
            return {
                color: { color: '#ef4444', highlight: '#f87171', hover: '#fca5a5' },
                width: 2.5,
                dashes: [4, 4],
                tx, rx, totalMbps, isOffline: true
            };
        } else if (isHighLatency && totalMbps === 0) {
            return {
                color: { color: '#f59e0b', highlight: '#fbbf24', hover: '#fde047' },
                width: 3.0,
                dashes: isWireless ? [4, 4] : false,
                tx, rx, totalMbps, hasTraffic, portLabel, isOffline: false
            };
        } else {
            // Dynamic traffic heatmap coloring on edges (cyan/blue -> green -> orange -> magenta)
            let edgeColor, hlColor, hvColor, edgeWidth;

            if (totalMbps >= 75) {
                // Saturated / very heavy traffic: Magenta Glow
                edgeColor = '#d946ef';
                hlColor   = '#e879f9';
                hvColor   = '#f0abfc';
                edgeWidth = 4.0;
            } else if (totalMbps >= 25) {
                // Heavy traffic: Orange
                edgeColor = '#f97316';
                hlColor   = '#fb923c';
                hvColor   = '#fdba74';
                edgeWidth = 3.5;
            } else if (totalMbps >= 5) {
                // Moderate traffic: Green
                edgeColor = '#10b981';
                hlColor   = '#34d399';
                hvColor   = '#6ee7b7';
                edgeWidth = 3.0;
            } else {
                // Low / idle traffic: Cyan (wireless) or Blue (wired)
                edgeColor = isWireless ? '#06b6d4' : '#3b82f6';
                hlColor   = isWireless ? '#22d3ee' : '#60a5fa';
                hvColor   = isWireless ? '#67e8f9' : '#93c5fd';
                edgeWidth = 2.5;
            }

            return {
                color: { color: edgeColor, highlight: hlColor, hover: hvColor },
                width: edgeWidth,
                dashes: isWireless ? [6, 4] : false,
                tx, rx, totalMbps, hasTraffic, portLabel, isOffline: false
            };
        }
    }

    // 構成図を最初から作る。値の更新は updateTopologyStatus に任せる。
    function initTopology() {
        const container = document.getElementById('topology-container');
        if (!container) return;
        
        deactivateAllModes();

        container.innerHTML = '';
        if (networkInstance) {
            networkInstance.destroy();
            networkInstance = null;
        }

        const activeDevices = devices.filter(d => d.enabled !== false);
        // 構成図に描くもの: 監視中の機器 + IP のない機器 (ハブ)。ハブは ip にハブの id が入った形 (hubToTopologyItem)。
        // グループの枠・線・位置の保存は topoItems を使い、状態の色や波紋など「機器の状態」を使う処理は activeDevices を使う
        const topoItems = getTopologyItems(activeDevices);
        if (topoItems.length === 0) {
            container.innerHTML = '<div style="color: var(--text-muted); text-align: center; padding-top: 100px;">No active devices to display.</div>';
            return;
        }
        updateSuspectedHubs();


        const nodes = [];
        const edges = [];
        const deviceIpMap = new Map();

        topoItems.forEach(d => {
            deviceIpMap.set(d.ip, d);
        });

        // Group colors for Cisco Packet Tracer style backgrounds
        const isDayMode = document.documentElement.getAttribute('data-theme') === 'day';
        const GROUP_COLORS = isDayMode ? [
            { fill: 'rgba(76, 175, 80, 0.08)', stroke: 'rgba(76, 175, 80, 0.3)', label: '#2e7d32' },
            { fill: 'rgba(217, 119, 6, 0.07)', stroke: 'rgba(217, 119, 6, 0.3)', label: '#8a6100' },
            { fill: 'rgba(0, 188, 212, 0.07)', stroke: 'rgba(0, 188, 212, 0.3)', label: '#00838f' },
            { fill: 'rgba(33, 150, 243, 0.07)', stroke: 'rgba(33, 150, 243, 0.3)', label: '#1565c0' },
            { fill: 'rgba(171, 71, 188, 0.07)', stroke: 'rgba(171, 71, 188, 0.3)', label: '#6a1b9a' },
            { fill: 'rgba(255, 87, 34, 0.07)', stroke: 'rgba(255, 87, 34, 0.3)', label: '#c62828' }
        ] : [
            { fill: 'rgba(76, 175, 80, 0.15)', stroke: 'rgba(76, 175, 80, 0.35)', label: '#a5d6a7' },
            { fill: 'rgba(255, 193, 7, 0.12)', stroke: 'rgba(255, 193, 7, 0.35)', label: '#ffe082' },
            { fill: 'rgba(0, 188, 212, 0.13)', stroke: 'rgba(0, 188, 212, 0.35)', label: '#80deea' },
            { fill: 'rgba(33, 150, 243, 0.13)', stroke: 'rgba(33, 150, 243, 0.35)', label: '#90caf9' },
            { fill: 'rgba(171, 71, 188, 0.13)', stroke: 'rgba(171, 71, 188, 0.35)', label: '#ce93d8' },
            { fill: 'rgba(255, 87, 34, 0.13)', stroke: 'rgba(255, 87, 34, 0.35)', label: '#ffab91' },
        ];

        // Build group index and spaced centers to prevent overlap
        const groupSet = [...new Set(topoItems.map(d => d.group || 'Ungrouped'))];
        const numGroups = groupSet.length;
        const groupCenters = {};
        groupSet.forEach((groupName, idx) => {
            const angle = (idx / numGroups) * 2 * Math.PI;
            // Increase distance between groups for better readability
            groupCenters[groupName] = {
                x: Math.cos(angle) * 700,
                y: Math.sin(angle) * 700
            };
        });

        const groupNodeCounts = {};

        topoItems.forEach(d => {
            let nodeObj;
            if (d.isHub) {
                // IP のない機器 (ハブ): 状態が無いので、点線の絵と「見張りなし」の文字にする (createHubNodeSvg)
                const visual = buildHubNodeVisual(d, suspectedHubIds.has(d.ip));
                nodeObj = {
                    id: d.ip,
                    shape: 'image',
                    image: visual.svgUrl,
                    size: 110,
                    label: '',
                    group: d.group || 'Ungrouped',
                    title: visual.title
                };
            } else {
            let statusData = window.lastStatusData ? window.lastStatusData[d.ip] : null;
            const { txSvgText, rxSvgText, bandwidthText, latencySvgText, latencyTooltipText } = buildNodeStatusTexts(statusData);

            const isPaused = (d.enabled === false);
            const statusColor = getDeviceStatusColor(d.ip);
            const svgString = createNodeSvg(d.name || d.ip, d.ip, d.image, statusColor, txSvgText, rxSvgText, latencySvgText, isPaused, d.obrEnabled ? describeObrStatus(statusData && statusData.obr) : null);
            const svgUrl = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svgString);

            nodeObj = {
                id: d.ip,
                shape: 'image',
                image: svgUrl,
                size: 110,
                label: '',
                group: d.group || 'Ungrouped',
                title: `${d.name || d.ip}\nIP: ${d.ip}\nGroup: ${d.group || 'Ungrouped'}${latencyTooltipText}${bandwidthText}${d.obrEnabled ? '\n' + describeObrStatus(statusData && statusData.obr).detail : ''}`
            };
            }

            if (typeof d.x === 'number' && typeof d.y === 'number') {
                nodeObj.x = d.x;
                nodeObj.y = d.y;
            } else {
                const g = d.group || 'Ungrouped';
                const center = groupCenters[g] || { x: 0, y: 0 };
                if (!groupNodeCounts[g]) groupNodeCounts[g] = 0;
                
                const count = groupNodeCounts[g];
                const angle = count * 0.85;
                // Increase radius spread to avoid overlap with larger nodes
                const radius = 160 + Math.floor(count / 5) * 140;
                nodeObj.x = center.x + Math.cos(angle) * radius;
                nodeObj.y = center.y + Math.sin(angle) * radius;
                groupNodeCounts[g]++;
            }
            nodeObj.physics = false; // Disable physics for all nodes to prevent group drift & overlap
            nodes.push(nodeObj);
        });


        // Create edges only for real connectedTo relationships
        // 線には矢印を付けない。機器どうしの通信はふつう両方向 (送信と受信) なので、片方向の矢印は誤解を招くため
        // (以前は子 → 親の向きに矢印を付けていた)。通信の向きと量は、線の上を流れる光の粒と、真ん中の「↑送信 / ↓受信」の札で示す。
        // 変更するときの注意: 下のリンク追加 (edgesDataSet.add) でも同じ形で線を作るので、矢印を戻すときは両方を直すこと
        // IP のない機器 (ハブ) の線も同じ形で作る (線の名前は edge-子-親。ハブの id には「-」が無いので、分けて読める)
        topoItems.forEach(d => {
            if (d.connectedTo) {
                const parents = d.connectedTo.split(',').map(p => p.trim()).filter(p => p);
                parents.forEach(parentIp => {
                    if (deviceIpMap.has(parentIp)) {
                        const estyle = getEdgeStyle(d.ip, parentIp);
                        edges.push({
                            id: `edge-${d.ip}-${parentIp}`,
                            from: d.ip,
                            to: parentIp,
                            color: estyle.color,
                            width: estyle.width,
                            dashes: estyle.dashes,
                            smooth: false
                        });
                    }
                });
            }
        });

        nodesDataSet = new vis.DataSet(nodes);
        edgesDataSet = new vis.DataSet(edges);

        const data = {
            nodes: nodesDataSet,
            edges: edgesDataSet
        };

        const options = {
            nodes: {
                font: {
                    color: isDayMode ? '#0f172a' : '#f8fafc',
                    size: 13,
                    face: 'Inter, sans-serif',
                    strokeWidth: 3,
                    strokeColor: isDayMode ? '#ffffff' : '#0f172a'
                }
            },
            physics: {
                enabled: false,
                solver: 'barnesHut',
                barnesHut: {
                    gravitationalConstant: -2000,
                    centralGravity: 0.1,
                    springLength: 200,
                    springConstant: 0.04,
                    damping: 0.09,
                    avoidOverlap: 0.5
                },
                stabilization: {
                    iterations: 150
                }
            },
            interaction: {
                hover: true,
                dragNodes: true,
                zoomView: true,
                dragView: true,
                multiselect: false
            },
            manipulation: {
                enabled: false,
                // 【リンク追加で線を引いたとき】
                // 流れ: 上下と足せるかを決める (planTopologyLink) → 保存 (saveTopologyParents) → 線を 1 本足して知らせる。
                // 入力: edgeData.from / to = 引き始めた点と引いた先、callback = vis-network に結果を返す関数
                //   (いつも null を返して vis-network には線を作らせず、保存できたあとに自分で足す)
                // 変更するときの注意: 今ある線を、ここで消さないこと。以前は上の機器が 2 つあると古い線を黙って消しており、
                //   ハブから線を引くと、知らないうちに前の線が消えていた
                addEdge: function(edgeData, callback) {
                    callback(null); // Abort default edge (we handle drawing it)
                    // 続けて次の線を引けるよう、リンク追加のモードに戻す。vis-network は 1 本引くとモードを終えるので、どの終わり方でも
                    // 必ず呼ぶこと (呼ばないと、ボタンは「リンク追加中」のままなのに線が引けなくなる)。
                    // この処理が終わってから戻すため、少し遅らせる
                    const resumeLinkMode = () => setTimeout(() => { if (isLinkMode && networkInstance) networkInstance.addEdgeMode(); }, 0);

                    // 線は、機器とハブのどちらからでも、どちらへでも引ける (ハブの親は /api/hub/edit で保存する)。
                    // 今の一覧 (devices / hubs) から決める。構成図を作ったときの写しだと、続けて線を引いたときに
                    // 1 本前に足した親が入っておらず、上書きして消してしまうため
                    const plan = planTopologyLink(edgeData.from, edgeData.to, devices, hubs);
                    if (plan.error) {
                        if (plan.already) showToast('info', 'すでにつながっています', plan.error, 5000);
                        else showToast('error', '線を引けませんでした', plan.error);
                        resumeLinkMode();
                        return;
                    }

                    // Save connection via API (機器は /api/device/edit、ハブは /api/hub/edit。saveTopologyParents を参照)
                    saveTopologyParents(findTopologyItem(plan.childId), plan.parents.join(',')).then(async res => {
                        if (!res.ok) {
                            // ハブの親子が輪になるときなど、サーバーが断った理由を知らせる。
                            // 画面の一覧が古かったのかもしれないので、構成図を保存済みの内容で作り直す
                            const err = await res.json().catch(() => null);
                            showToast('error', '線を引けませんでした', (err && err.error) ? err.error : `HTTP ${res.status}`);
                            await fetchDevices();
                            return;
                        }
                        // Update local devices data without resetting the network layout
                        await fetchDevices(true);

                        // Manually add the new edge to the dataset
                        // (待っている間に構成図が作り直されて、もう線があることもある。同じ名前で add すると止まるので update を使う)
                        const estyle = getEdgeStyle(plan.childId, plan.parentId);
                        edgesDataSet.update({
                            id: `edge-${plan.childId}-${plan.parentId}`,
                            from: plan.childId,
                            to: plan.parentId,
                            color: estyle.color,
                            width: estyle.width,
                            dashes: estyle.dashes,
                            smooth: false   // 矢印は付けない (上の「Create edges」の説明を参照)
                        });

                        // どちらが上になったかと、ポートの使用数を知らせる (線に矢印が無く、図を見ても上下がわからないため)
                        const nameOf = id => { const item = findTopologyItem(id); return (item && item.name) || id; };
                        const portTexts = [plan.parentId, plan.childId].map(id => hubs.find(h => h.id === id))
                            .filter(h => h && typeof h.ports === 'number')
                            .map(h => `「${h.name}」のポート: ${countHubPortsUsed(h.id, devices, hubs)} / ${h.ports} 使用`);
                        showToast('success', '線を引きました', [`上: 「${nameOf(plan.parentId)}」 ／ 下: 「${nameOf(plan.childId)}」`].concat(portTexts).join('。'), 5000);
                        // ハブの絵の「3/5」を、次の状態の更新を待たずに直す
                        hubs.filter(h => h.id === plan.parentId || h.id === plan.childId).forEach(h => {
                            const visual = buildHubNodeVisual(hubToTopologyItem(h), suspectedHubIds.has(h.id));
                            nodesDataSet.update({ id: h.id, image: visual.svgUrl, title: visual.title });
                        });
                    }).catch(err => {
                        console.error('Failed to link devices:', err);
                        // 保存の前 (通信できない) と後 (画面の更新の失敗) のどちらで止まったかは、ここではわからないので、確かめてもらう
                        showToast('error', '線を引く処理が途中で止まりました', 'サーバーと通信できなかった可能性があります。画面を開き直して、線が引けているか確かめてください');
                    }).finally(resumeLinkMode);
                }
            }
        };

        networkInstance = new vis.Network(container, data, options);

        computeFullTracePath();

        let draggingGroup = null;
        let groupInitialPositions = {};
        let groupInitialFrame = null;   // Alt でグループを動かすとき、手で決めた枠も一緒に動かすための元の位置
        let dragStartPointer = null;

        // ── グループの枠の位置と大きさを求める ─────────────────────────────────
        // 【目的】枠を描く処理・Alt でのグループの移動・端での大きさの変更が、同じ枠の位置を使うようにする。
        // 【入力】positions: networkInstance.getPositions() の結果 (機器の IP → 中心の位置)
        // 【結果】グループごとに { name, idx, nodeBox, auto, rect } の配列。
        //   nodeBox: 機器の中心点を囲む範囲 (Alt での移動の当たり判定に使う)
        //   auto:    中の機器がちょうど収まる、自動の枠
        //   rect:    実際に描く枠。手で決めた枠 (getGroupFrames) と auto の両方を囲む、いちばん小さい長方形
        // 【なぜ両方を囲むか】利用者と決めた仕様で、手で広げた大きさは保ちつつ、機器を枠の外へ動かしたときは
        //   その分だけ枠が広がる (機器が枠からはみ出さない) ようにしたため。機器を戻すと、手で決めた大きさに戻る。
        // 【変更するときの注意】idx は色の番号。以前と同じく、機器の並び順で最初に出てきたグループから順に付ける。
        //   余白の数値を変えると、手で決めた枠の最小の大きさ (auto) も変わる。
        const FRAME_NODE_HALF_X = 130;   // 機器の中心から左右の端まで (機器の絵は横 120 で中心が真ん中。それに余白を足した値)
        const FRAME_NODE_HALF_TOP = 120; // 機器の中心から上の端まで
        const FRAME_NODE_HALF_BOT = 150; // 機器の中心から下の端まで (名前や応答時間の文字が中心の下に並ぶので、上より広くとる)
        const FRAME_LABEL_H = 40;        // 枠の左上に出すグループ名の札の高さ
        const FRAME_SIDE_MARGIN = 24;    // 左右の余白
        function computeGroupRects(positions) {
            const groups = {};
            // IP のない機器 (ハブ) も、グループの枠の中に入れる
            topoItems.forEach(d => {
                const pos = positions[d.ip];
                if (!pos) return;
                const g = d.group || 'Ungrouped';
                if (!groups[g]) groups[g] = [];
                groups[g].push(pos);
            });
            const frames = getGroupFrames();
            return Object.keys(groups).map((name, idx) => {
                let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
                groups[name].forEach(p => {
                    if (p.x < minX) minX = p.x;
                    if (p.x > maxX) maxX = p.x;
                    if (p.y < minY) minY = p.y;
                    if (p.y > maxY) maxY = p.y;
                });
                const auto = {
                    x: minX - FRAME_NODE_HALF_X - FRAME_SIDE_MARGIN,
                    y: minY - FRAME_NODE_HALF_TOP - FRAME_LABEL_H,
                    w: (maxX - minX) + 2 * (FRAME_NODE_HALF_X + FRAME_SIDE_MARGIN),
                    h: (maxY - minY) + FRAME_NODE_HALF_TOP + FRAME_NODE_HALF_BOT + FRAME_LABEL_H
                };
                const manual = frames[name];
                let rect = auto;
                if (manual) {
                    const left = Math.min(auto.x, manual.x);
                    const top = Math.min(auto.y, manual.y);
                    const right = Math.max(auto.x + auto.w, manual.x + manual.w);
                    const bottom = Math.max(auto.y + auto.h, manual.y + manual.h);
                    rect = { x: left, y: top, w: right - left, h: bottom - top };
                }
                return { name, idx, nodeBox: { minX, maxX, minY, maxY }, auto, rect };
            });
        }

        // ── 枠の端の当たり判定 ───────────────────────────────────────────
        // 【目的】マウスが、どのグループの枠の、どの端 (上下左右・四隅) にあるかを調べる。
        // 【入力】domX, domY: 構成図の左上からのマウスの位置 (画面の点の単位)
        // 【結果】{ group, rect, left, right, top, bottom } (どの端かを true/false で持つ)。端に無ければ null。
        // 【なぜ画面の点の単位で幅を決めるか】構成図を縮小表示すると、構成図の座標での 8 は画面では 1〜2 点になり、
        //   端をつかめなくなる。拡大率で割って、拡大縮小に関係なく画面の上でいつも 8 点の幅でつかめるようにしている。
        // 【変更するときの注意】枠が重なっているときは、後に描いた枠 (上に見えている枠) を先に調べる。
        const FRAME_EDGE_GRAB_PX = 8;
        function hitGroupFrameEdge(domX, domY) {
            if (!networkInstance) return null;
            const p = networkInstance.DOMtoCanvas({ x: domX, y: domY });
            const scale = networkInstance.getScale() || 1;
            const tol = FRAME_EDGE_GRAB_PX / scale;
            const rects = computeGroupRects(networkInstance.getPositions());
            for (let i = rects.length - 1; i >= 0; i--) {
                const r = rects[i].rect;
                const insideX = p.x >= r.x - tol && p.x <= r.x + r.w + tol;
                const insideY = p.y >= r.y - tol && p.y <= r.y + r.h + tol;
                if (!insideX || !insideY) continue;
                const hit = {
                    group: rects[i].name,
                    rect: { ...r },
                    auto: { ...rects[i].auto },
                    left: Math.abs(p.x - r.x) <= tol,
                    right: Math.abs(p.x - (r.x + r.w)) <= tol,
                    top: Math.abs(p.y - r.y) <= tol,
                    bottom: Math.abs(p.y - (r.y + r.h)) <= tol
                };
                if (hit.left || hit.right || hit.top || hit.bottom) return hit;
            }
            return null;
        }

        // 端の向きに合わせたマウスの形 (左右なら ↔、上下なら ↕、隅なら斜めの矢印)
        function frameEdgeCursor(hit) {
            if (!hit) return '';
            if ((hit.left && hit.top) || (hit.right && hit.bottom)) return 'nwse-resize';
            if ((hit.right && hit.top) || (hit.left && hit.bottom)) return 'nesw-resize';
            if (hit.left || hit.right) return 'ew-resize';
            return 'ns-resize';
        }

        // 0. Cyberpunk / CAD Tech Grid & Group Enclosure Backgrounds
        networkInstance.on('beforeDrawing', function(ctx) {
            const isDay = document.documentElement.getAttribute('data-theme') === 'day';
            const positions = networkInstance.getPositions();

            // Cyberpunk/CAD-like Tech Grid Background (scales with pan & zoom)
            try {
                const cWidth = container.clientWidth || 800;
                const cHeight = container.clientHeight || 600;
                const tl = networkInstance.DOMtoCanvas({ x: 0, y: 0 });
                const br = networkInstance.DOMtoCanvas({ x: cWidth, y: cHeight });
                const minX = Math.min(tl.x, br.x);
                const maxX = Math.max(tl.x, br.x);
                const minY = Math.min(tl.y, br.y);
                const maxY = Math.max(tl.y, br.y);

                const scale = (typeof networkInstance.getScale === 'function') ? networkInstance.getScale() : 1;
                ctx.save();
                const minorGrid = 50;
                const majorGrid = 250;

                const startMinorX = Math.floor(minX / minorGrid) * minorGrid;
                const endMinorX = Math.ceil(maxX / minorGrid) * minorGrid;
                const startMinorY = Math.floor(minY / minorGrid) * minorGrid;
                const endMinorY = Math.ceil(maxY / minorGrid) * minorGrid;

                const countMinorX = Math.round((endMinorX - startMinorX) / minorGrid);
                const countMinorY = Math.round((endMinorY - startMinorY) / minorGrid);

                // Minor Grid Lines (throttle/skip if zoomed out or excessive lines)
                if (scale >= 0.45 && countMinorX <= 80 && countMinorY <= 80) {
                    ctx.beginPath();
                    for (let gx = startMinorX; gx <= endMinorX; gx += minorGrid) {
                        ctx.moveTo(gx, minY);
                        ctx.lineTo(gx, maxY);
                    }
                    for (let gy = startMinorY; gy <= endMinorY; gy += minorGrid) {
                        ctx.moveTo(minX, gy);
                        ctx.lineTo(maxX, gy);
                    }
                    ctx.strokeStyle = isDay ? 'rgba(100, 116, 139, 0.06)' : 'rgba(56, 189, 248, 0.04)';
                    ctx.lineWidth = 1;
                    ctx.stroke();
                }

                // Major Grid Lines (capped)
                const startMajorX = Math.floor(minX / majorGrid) * majorGrid;
                const endMajorX = Math.ceil(maxX / majorGrid) * majorGrid;
                const startMajorY = Math.floor(minY / majorGrid) * majorGrid;
                const endMajorY = Math.ceil(maxY / majorGrid) * majorGrid;

                const countMajorX = Math.round((endMajorX - startMajorX) / majorGrid);
                const countMajorY = Math.round((endMajorY - startMajorY) / majorGrid);

                if (countMajorX <= 60 && countMajorY <= 60) {
                    ctx.beginPath();
                    for (let gx = startMajorX; gx <= endMajorX; gx += majorGrid) {
                        ctx.moveTo(gx, minY);
                        ctx.lineTo(gx, maxY);
                    }
                    for (let gy = startMajorY; gy <= endMajorY; gy += majorGrid) {
                        ctx.moveTo(minX, gy);
                        ctx.lineTo(maxX, gy);
                    }
                    ctx.strokeStyle = isDay ? 'rgba(100, 116, 139, 0.14)' : 'rgba(56, 189, 248, 0.09)';
                    ctx.lineWidth = 1.2;
                    ctx.stroke();

                    // Precision Crosshairs at major intersections (only if reasonable count)
                    if (countMajorX * countMajorY <= 150) {
                        ctx.beginPath();
                        const crossSize = 5;
                        for (let gx = startMajorX; gx <= endMajorX; gx += majorGrid) {
                            for (let gy = startMajorY; gy <= endMajorY; gy += majorGrid) {
                                ctx.moveTo(gx - crossSize, gy);
                                ctx.lineTo(gx + crossSize, gy);
                                ctx.moveTo(gx, gy - crossSize);
                                ctx.lineTo(gx, gy + crossSize);
                            }
                        }
                        ctx.strokeStyle = isDay ? 'rgba(71, 85, 105, 0.28)' : 'rgba(56, 189, 248, 0.28)';
                        ctx.lineWidth = 1.5;
                        ctx.stroke();
                    }
                }

                ctx.restore();
            } catch (err) {}

            // グループの背景の枠 (角の丸い長方形)。位置と大きさは computeGroupRects で決める
            // (手で決めた大きさがあればそれを保ち、機器がはみ出す分だけ広げる)
            computeGroupRects(positions).forEach(({ name: groupName, idx, rect }) => {
                const rectX = rect.x;
                const rectY = rect.y;
                const rectW = rect.w;
                const rectH = rect.h;

                const color = GROUP_COLORS[idx % GROUP_COLORS.length];

                // Filled Rounded Rectangle
                ctx.beginPath();
                if (typeof ctx.roundRect === 'function') {
                    ctx.roundRect(rectX, rectY, rectW, rectH, 20);
                } else {
                    ctx.rect(rectX, rectY, rectW, rectH);
                }
                ctx.fillStyle = color.fill;
                ctx.fill();
                ctx.strokeStyle = color.stroke;
                ctx.lineWidth = 2;
                ctx.stroke();

                // Draw group label badge — inside the rectangle at top-left
                const labelText = ` ${groupName} `;
                ctx.font = 'bold 13px Inter, sans-serif';
                const textWidth = ctx.measureText(labelText).width;
                const labelW = textWidth + 24;
                const labelH2 = 28;
                const labelX = rectX + 16;
                const labelY = rectY + 8;

                // Rounded label background
                ctx.fillStyle = isDayMode ? 'rgba(255, 255, 255, 0.94)' : 'rgba(15, 23, 42, 0.82)';
                ctx.strokeStyle = color.stroke;
                ctx.lineWidth = 1.5;
                ctx.beginPath();
                if (typeof ctx.roundRect === 'function') {
                    ctx.roundRect(labelX, labelY, labelW, labelH2, 14);
                } else {
                    ctx.rect(labelX, labelY, labelW, labelH2);
                }
                ctx.fill();
                ctx.stroke();

                // Label text
                ctx.fillStyle = color.label;
                ctx.textAlign = 'left';
                ctx.textBaseline = 'middle';
                ctx.fillText(labelText, labelX + 12, labelY + labelH2 / 2);
            });
        });
        
        networkInstance.once('afterDrawing', () => {
            networkInstance.fit();
        });

        // 1. Radar Ripple Rings on Failed / Warning Nodes
        // 2. Traceroute Hop Highlighting
        // 3. Dynamic Traffic Heatmap Glow & Directional Comet-Tail Animation
        // 4. Center Throughput Badges
        networkInstance.on('afterDrawing', function(ctx) {
            const positions = networkInstance.getPositions();
            const isDay = document.documentElement.getAttribute('data-theme') === 'day';
            const now = Date.now();

            // 🫀 Radar Ripple Rings around Failed (red) and Warning (yellow) nodes
            activeDevices.forEach(d => {
                const pos = positions[d.ip];
                if (!pos) return;
                const statusColor = getDeviceStatusColor(d.ip);
                const isFailed = (statusColor === '#ef4444');
                const isWarning = (statusColor === '#f59e0b');

                if (isFailed) {
                    ctx.save();
                    if (animationFxEnabled) {
                        // 3 concentric expanding radar ripple rings (optimized blur)
                        for (let w = 0; w < 3; w++) {
                            const wavePhase = ((now + w * 600) % 1800) / 1800;
                            const waveRadius = 40 + wavePhase * 50;
                            const waveAlpha = (1 - wavePhase) * 0.75;
                            ctx.beginPath();
                            ctx.arc(pos.x, pos.y, waveRadius, 0, 2 * Math.PI);
                            ctx.strokeStyle = `rgba(239, 68, 68, ${waveAlpha})`;
                            ctx.lineWidth = 2.0 * (1 - wavePhase * 0.5);
                            ctx.shadowColor = 'rgba(239, 68, 68, 0.8)';
                            ctx.shadowBlur = 4;
                            ctx.stroke();
                            ctx.shadowBlur = 0;
                        }
                        // Breathing halo core ring
                        const pulse = Math.sin(now / 180) * 4;
                        ctx.beginPath();
                        ctx.arc(pos.x, pos.y, 42 + pulse, 0, 2 * Math.PI);
                        ctx.strokeStyle = 'rgba(239, 68, 68, 0.95)';
                        ctx.lineWidth = 3.0;
                        ctx.shadowColor = 'rgba(239, 68, 68, 1.0)';
                        ctx.shadowBlur = 5;
                        ctx.stroke();
                        ctx.shadowBlur = 0;
                    } else {
                        // Static alert halo
                        ctx.beginPath();
                        ctx.arc(pos.x, pos.y, 44, 0, 2 * Math.PI);
                        ctx.strokeStyle = 'rgba(239, 68, 68, 0.85)';
                        ctx.lineWidth = 3;
                        ctx.stroke();
                    }
                    ctx.restore();
                } else if (isWarning) {
                    ctx.save();
                    if (animationFxEnabled) {
                        // 2 concentric expanding radar ripple rings (optimized blur)
                        for (let w = 0; w < 2; w++) {
                            const wavePhase = ((now + w * 1200) % 2400) / 2400;
                            const waveRadius = 40 + wavePhase * 40;
                            const waveAlpha = (1 - wavePhase) * 0.65;
                            ctx.beginPath();
                            ctx.arc(pos.x, pos.y, waveRadius, 0, 2 * Math.PI);
                            ctx.strokeStyle = `rgba(245, 158, 11, ${waveAlpha})`;
                            ctx.lineWidth = 1.8 * (1 - wavePhase * 0.4);
                            ctx.shadowColor = 'rgba(245, 158, 11, 0.8)';
                            ctx.shadowBlur = 4;
                            ctx.stroke();
                            ctx.shadowBlur = 0;
                        }
                        // Breathing halo core ring
                        const pulse = Math.sin(now / 260) * 3;
                        ctx.beginPath();
                        ctx.arc(pos.x, pos.y, 42 + pulse, 0, 2 * Math.PI);
                        ctx.strokeStyle = 'rgba(245, 158, 11, 0.9)';
                        ctx.lineWidth = 2.5;
                        ctx.shadowColor = 'rgba(245, 158, 11, 0.9)';
                        ctx.shadowBlur = 5;
                        ctx.stroke();
                        ctx.shadowBlur = 0;
                    } else {
                        // Static warning halo
                        ctx.beginPath();
                        ctx.arc(pos.x, pos.y, 43, 0, 2 * Math.PI);
                        ctx.strokeStyle = 'rgba(245, 158, 11, 0.8)';
                        ctx.lineWidth = 2.5;
                        ctx.stroke();
                    }
                    ctx.restore();
                }
            });

            // Draw glowing ring around all nodes in traceHighlightedNodes (routers, switches, APs)
            if (traceHighlightedNodes.size > 0) {
                traceHighlightedNodes.forEach((nodeIp) => {
                    const pos = positions[nodeIp];
                    if (pos) {
                        ctx.save();
                        ctx.beginPath();
                        ctx.arc(pos.x, pos.y, 45, 0, 2 * Math.PI);
                        ctx.strokeStyle = 'rgba(239, 68, 68, 0.8)'; // Neon red glow
                        ctx.lineWidth = 4 + Math.sin(Date.now() / 150) * 1.5; // Pulsing glow
                        ctx.shadowColor = 'rgba(239, 68, 68, 0.9)';
                        ctx.shadowBlur = 6;
                        ctx.stroke();
                        ctx.shadowBlur = 0;
                        ctx.restore();
                    }
                });
            }

            // Draw hop number badges ONLY on the actual Layer 3 hops from activeTraceHops
            if (activeTraceHops.length > 0) {
                activeTraceHops.forEach((hop, index) => {
                    const hopIp = typeof hop === 'string' ? hop : hop.ip;
                    const pos = positions[hopIp];
                    if (pos) {
                        const isLast = (index === activeTraceHops.length - 1);
                        
                        ctx.save();
                        // Special pulse for last hop
                        if (isLast) {
                            const pulse = Math.abs(Math.sin(Date.now() / 300)) * 20;
                            ctx.beginPath();
                            ctx.arc(pos.x, pos.y, 45 + pulse, 0, 2 * Math.PI);
                            ctx.strokeStyle = 'rgba(239, 68, 68, 0.4)';
                            ctx.lineWidth = 2;
                            ctx.stroke();
                        }

                        ctx.fillStyle = isLast ? '#ef4444' : 'rgba(239, 68, 68, 0.95)';
                        ctx.beginPath();
                        ctx.arc(pos.x - 30, pos.y - 30, 10, 0, 2 * Math.PI);
                        ctx.fill();
                        
                        ctx.font = 'bold 10px Inter, sans-serif';
                        ctx.fillStyle = '#ffffff';
                        ctx.textAlign = 'center';
                        ctx.textBaseline = 'middle';
                        ctx.fillText((index + 1).toString(), pos.x - 30, pos.y - 30);

                        if (isLast) {
                            ctx.font = 'bold 11px Inter, sans-serif';
                            ctx.fillStyle = '#ef4444';
                            ctx.fillText('TARGET', pos.x, pos.y + 60);
                        }
                        ctx.restore();
                    }
                });
            }

            // Edges: Dynamic Glow, Directional Comet-Tail Animation & Center Badges
            const edges = edgesDataSet.get();
            edges.forEach(edge => {
                const fromPos = positions[edge.from];
                const toPos = positions[edge.to];
                if (!fromPos || !toPos) return;

                const isTraced = isTraceEdge(edge.from, edge.to);
                const estyle = getEdgeStyle(edge.from, edge.to);
                const isWireless = !!edge.dashes;
                const isOffline = estyle.isOffline;
                const tx = estyle.tx || 0;
                const rx = estyle.rx || 0;
                const totalMbps = estyle.totalMbps || 0;

                // If trace path, draw custom neon highlight (optimized blur)
                if (isTraced) {
                    ctx.save();
                    ctx.beginPath();
                    ctx.moveTo(fromPos.x, fromPos.y);
                    ctx.lineTo(toPos.x, toPos.y);
                    ctx.strokeStyle = 'rgba(239, 68, 68, 0.85)';
                    ctx.lineWidth = 5;
                    ctx.shadowColor = 'rgba(239, 68, 68, 0.95)';
                    ctx.shadowBlur = 6;
                    ctx.stroke();
                    ctx.shadowBlur = 0;
                    ctx.restore();
                } else if (totalMbps >= 75) {
                    // Magenta glow for saturated lines
                    ctx.save();
                    ctx.beginPath();
                    ctx.moveTo(fromPos.x, fromPos.y);
                    ctx.lineTo(toPos.x, toPos.y);
                    ctx.strokeStyle = 'rgba(217, 70, 239, 0.45)';
                    ctx.lineWidth = 6.5;
                    ctx.shadowColor = '#d946ef';
                    ctx.shadowBlur = 6;
                    ctx.stroke();
                    ctx.shadowBlur = 0;
                    ctx.restore();
                } else if (totalMbps >= 25) {
                    // Orange glow for heavy lines
                    ctx.save();
                    ctx.beginPath();
                    ctx.moveTo(fromPos.x, fromPos.y);
                    ctx.lineTo(toPos.x, toPos.y);
                    ctx.strokeStyle = 'rgba(249, 115, 22, 0.35)';
                    ctx.lineWidth = 5.5;
                    ctx.shadowColor = '#f97316';
                    ctx.shadowBlur = 4;
                    ctx.stroke();
                    ctx.shadowBlur = 0;
                    ctx.restore();
                }

                // 🌊 Directional packet particle comet-tail animation
                if (animationFxEnabled && !isOffline) {
                    if (isTraced) {
                        const numDots = 3;
                        for (let i = 0; i < numDots; i++) {
                            const offset = i / numDots;
                            const prog = (flowAnimationProgress * 2.5 + offset) % 1.0;
                            drawCometParticle(ctx, fromPos, toPos, prog, '#f97316', true);
                        }
                    } else if (tx > 0 || rx > 0) {
                        // Forward flow: TX (fromPos -> toPos)
                        if (tx > 0) {
                            const txSpeed = 1.0 + Math.min(tx / 60, 2.5);
                            const txCount = tx >= 50 ? 3 : (tx >= 10 ? 2 : 1);
                            const txColor = tx >= 75 ? '#ec4899' : (tx >= 25 ? '#fb923c' : (isWireless ? '#38bdf8' : '#60a5fa'));
                            for (let i = 0; i < txCount; i++) {
                                const offset = i / txCount;
                                const prog = (flowAnimationProgress * txSpeed + offset) % 1.0;
                                drawCometParticle(ctx, fromPos, toPos, prog, txColor, false);
                            }
                        }
                        // Reverse flow: RX (toPos -> fromPos)
                        if (rx > 0) {
                            const rxSpeed = 1.0 + Math.min(rx / 60, 2.5);
                            const rxCount = rx >= 50 ? 3 : (rx >= 10 ? 2 : 1);
                            const rxColor = rx >= 75 ? '#d946ef' : (rx >= 25 ? '#f97316' : '#34d399');
                            for (let i = 0; i < rxCount; i++) {
                                const offset = i / rxCount;
                                const prog = (flowAnimationProgress * rxSpeed + offset) % 1.0;
                                drawCometParticle(ctx, toPos, fromPos, prog, rxColor, false);
                            }
                        }
                    } else {
                        // Idle baseline heartbeat ping packet
                        const idleColor = isWireless ? '#fbbf24' : '#38bdf8';
                        const prog = flowAnimationProgress % 1.0;
                        drawCometParticle(ctx, fromPos, toPos, prog, idleColor, false);
                    }
                }

                // 🎨 Small throughput pill badge at edge center (e.g. ↑12.4M / ↓45.8M)
                const mx = (fromPos.x + toPos.x) / 2;
                const my = (fromPos.y + toPos.y) / 2;

                let badgeText = '';
                if (isOffline) {
                    badgeText = '⚡ OFFLINE';
                } else if (tx > 0 || rx > 0) {
                    badgeText = `↑${formatMbps(tx)} / ↓${formatMbps(rx)}`;
                } else if (estyle.hasTraffic) {
                    badgeText = '↑0M / ↓0M';
                } else {
                    // SNMP がない機器など、通信量を読み取れない線
                    badgeText = '↑- / ↓-';
                }
                // 親のポートの値を出しているときは、先頭にポート名を添える (例: 「Gi0/3  ↑1.2M / ↓3.4M」)。
                // 長いポート名 (GigabitEthernet1/0/24 など) で札が長くなりすぎないよう、半角 14 文字分で切る
                if (!isOffline && estyle.portLabel) {
                    badgeText = `${truncateByWidth(estyle.portLabel, 14)}  ${badgeText}`;
                }

                // 線の真ん中の札。文字の大きさは、機器の名前・応答時間と同じに見えるようにする
                // (以前は 13px で、機器の名前より小さく読みにくかった)。
                // 【計算のしかた】機器の絵は横 120 の SVG で、名前と応答時間は font-size 11 で書いている (createNodeSvg)。
                //   vis-network は、この絵を横「size × 2」(size は nodeObj の 110 なので 220) に広げて描くので、
                //   構成図の上での名前の文字の大きさは 11 × 220 / 120 ≒ 20 になる。札も同じ 20 にする。
                // 【変更するときの注意】機器の絵の大きさ (nodeObj の size、SVG の横幅) や、名前の font-size を変えたときは、
                //   下の 3 つの数も合わせて直すこと。札の高さと左右の余白も、文字に合わせて決めている。
                const NODE_SVG_WIDTH = 120;          // createNodeSvg の SVG の横幅
                const NODE_DRAW_WIDTH = 110 * 2;     // 構成図に描かれる機器の絵の横幅 (nodeObj の size × 2)
                const NODE_NAME_FONT_SIZE = 11;      // createNodeSvg の名前と応答時間の font-size
                const badgeFontPx = Math.round(NODE_NAME_FONT_SIZE * NODE_DRAW_WIDTH / NODE_SVG_WIDTH);
                ctx.save();
                ctx.font = `bold ${badgeFontPx}px 'Inter', monospace, sans-serif`;
                const textMetrics = ctx.measureText(badgeText);
                const pillW = textMetrics.width + Math.round(badgeFontPx * 1.4);   // 左右の余白 (文字の大きさに合わせる)
                const pillH = Math.round(badgeFontPx * 1.8);                        // 札の高さ (文字の上下に少し余白)
                const pillX = mx - pillW / 2;
                const pillY = my - pillH / 2;

                ctx.fillStyle = isDay ? 'rgba(248, 250, 252, 0.94)' : 'rgba(15, 23, 42, 0.88)';
                ctx.strokeStyle = estyle.color.color || '#3b82f6';
                ctx.lineWidth = 1.3;
                ctx.shadowColor = 'rgba(0, 0, 0, 0.45)';
                ctx.shadowBlur = 3;

                ctx.beginPath();
                if (typeof ctx.roundRect === 'function') {
                    ctx.roundRect(pillX, pillY, pillW, pillH, pillH / 2);   // 角の丸みは高さの半分 (両端が半円になる)
                } else {
                    ctx.rect(pillX, pillY, pillW, pillH);
                }
                ctx.fill();
                ctx.shadowBlur = 0;
                ctx.stroke();

                ctx.fillStyle = isOffline ? themeTextColor('#ef4444') : (isDay ? '#0f172a' : '#f8fafc');
                ctx.textAlign = 'center';
                ctx.textBaseline = 'middle';
                ctx.fillText(badgeText, mx, my + 0.5);

                ctx.restore();
            });
        });

        // Raw pointer events to handle group dragging by clicking and dragging on the background circle.
        // We use capturing phase to intercept the event before vis-network starts its pan gesture.
        // 枠の端を押したときの大きさの変更も、ここで受け取る (下の startGroupFrameResize)
        function onTopologyPointerDown(e) {
            if (e.button !== 0) return; // Only handle left click
            if (!networkInstance) return;
            if (isLinkMode || isUnlinkMode) return; // Let vis-network handle all clicks during Link/Unlink modes!

            const rect = container.getBoundingClientRect();
            const domX = e.clientX - rect.left;
            const domY = e.clientY - rect.top;

            // Check if user clicked on an actual node first
            const clickedNode = networkInstance.getNodeAt({ x: domX, y: domY });
            if (clickedNode) {
                // Let vis-network handle dragging the node or opening the edit panel
                return;
            }

            // 枠の端を押したときは、枠の大きさの変更を始める (Alt キーは要らない)。
            // 構成図の移動 (パン) が始まらないよう、vis-network に届く前に止める
            const edgeHit = hitGroupFrameEdge(domX, domY);
            if (edgeHit) {
                e.stopPropagation();
                e.preventDefault();
                startGroupFrameResize(edgeHit, e);
                return;
            }

            // Group dragging now requires the Alt key to prevent accidental movement of multiple devices
            if (!e.altKey) return;

            const clickPos = networkInstance.DOMtoCanvas({ x: domX, y: domY });
            const positions = networkInstance.getPositions();

            // 機器の中心点を囲む範囲 (少し余白を付ける) を押したときだけ、グループごと動かす。
            // 枠全体ではなく機器のまわりに絞るのは、隣のグループの枠と重なった場所で、意図しないグループを動かさないため
            let clickedGroup = null;
            const paddingX = 40;
            const paddingY = 50;
            for (const g of computeGroupRects(positions)) {
                const box = g.nodeBox;
                const withinX = clickPos.x >= (box.minX - paddingX) && clickPos.x <= (box.maxX + paddingX);
                const withinY = clickPos.y >= (box.minY - paddingY) && clickPos.y <= (box.maxY + paddingY);
                if (withinX && withinY) {
                    clickedGroup = g.name;
                    break;
                }
            }

            if (clickedGroup) {
                // We clicked inside a group's background circle! Stop propagation so vis-network doesn't pan
                e.stopPropagation();

                draggingGroup = clickedGroup;
                dragStartPointer = { x: clickPos.x, y: clickPos.y };
                // 手で決めた枠があれば、機器と一緒に動かす (動かさないと、機器だけが枠の外へ出て枠が引き伸ばされる)
                const savedFrame = getGroupFrames()[clickedGroup];
                groupInitialFrame = savedFrame ? { ...savedFrame } : null;

                // グループごと動かすときは、IP のない機器 (ハブ) も一緒に動かす
                const groupDevices = topoItems.filter(d => (d.group || 'Ungrouped') === clickedGroup);
                groupInitialPositions = {};
                groupDevices.forEach(d => {
                    const pos = positions[d.ip];
                    if (pos) {
                        groupInitialPositions[d.ip] = { x: pos.x, y: pos.y };
                    }
                });

                // Attach temporary drag move & up listeners to document
                document.addEventListener('pointermove', onPointerMove);
                document.addEventListener('pointerup', onPointerUp);
            }
        }
        // 構成図は機器の変更などのたびに作り直される (この関数が何度も呼ばれる) が、container の要素は同じものを使い続ける。
        // 前回の受け取り役を外してから付ける。外さないと、1 回押しただけで古い受け取り役も一緒に動き、
        // 枠の大きさの変更やグループの移動が何重にも実行される
        if (container._ndmTopoPointerDown) container.removeEventListener('pointerdown', container._ndmTopoPointerDown, true);
        container._ndmTopoPointerDown = onTopologyPointerDown;
        container.addEventListener('pointerdown', onTopologyPointerDown, true);

        // ── 枠の大きさの変更 (端のドラッグ) ───────────────────────────────────
        // 【流れ】端を押す (startGroupFrameResize) → 動かす (onFrameResizeMove) → 離す (onFrameResizeUp) で保存。
        // 【決まり】押した端だけを動かし、反対側の端は動かさない。中の機器より小さくはできない
        //   (自動の枠 auto より内側には入れない)。利用者と決めた仕様による。
        // 【変更するときの注意】サーバーへの保存は離したときの 1 回だけにする。動かすたびに送ると、
        //   config.json の書き直しが 1 秒に何十回も起きるため。
        let frameResize = null;   // 変更中の情報 { group, start, startPointer, auto, left, right, top, bottom }
        function startGroupFrameResize(hit, e) {
            const rect = container.getBoundingClientRect();
            frameResize = {
                group: hit.group,
                start: hit.rect,
                auto: hit.auto,
                startPointer: networkInstance.DOMtoCanvas({ x: e.clientX - rect.left, y: e.clientY - rect.top }),
                left: hit.left, right: hit.right, top: hit.top, bottom: hit.bottom
            };
            document.addEventListener('pointermove', onFrameResizeMove);
            document.addEventListener('pointerup', onFrameResizeUp);
        }
        function onFrameResizeMove(e) {
            if (!frameResize || !networkInstance) return;
            const rect = container.getBoundingClientRect();
            const p = networkInstance.DOMtoCanvas({ x: e.clientX - rect.left, y: e.clientY - rect.top });
            const dx = p.x - frameResize.startPointer.x;
            const dy = p.y - frameResize.startPointer.y;
            const s = frameResize.start;
            const a = frameResize.auto;
            let left = s.x, right = s.x + s.w, top = s.y, bottom = s.y + s.h;
            // 押した端だけを動かす。Math.min / Math.max で、自動の枠 (機器がちょうど収まる範囲) より内側に入らないようにする
            if (frameResize.left) left = Math.min(s.x + dx, a.x);
            if (frameResize.right) right = Math.max(s.x + s.w + dx, a.x + a.w);
            if (frameResize.top) top = Math.min(s.y + dy, a.y);
            if (frameResize.bottom) bottom = Math.max(s.y + s.h + dy, a.y + a.h);
            getGroupFrames()[frameResize.group] = { x: left, y: top, w: right - left, h: bottom - top };
            networkInstance.redraw();
        }
        function onFrameResizeUp() {
            document.removeEventListener('pointermove', onFrameResizeMove);
            document.removeEventListener('pointerup', onFrameResizeUp);
            if (!frameResize) return;
            frameResize = null;
            saveGroupFrames();
        }

        // マウスを枠の端に乗せたら、マウスの形を「大きさを変える矢印」にする (端をつかめることが分かるように)。
        // vis-network は絵を描く canvas 要素にマウスの形を設定するので、canvas のほうを変える
        function onTopologyHover(e) {
            if (frameResize || draggingGroup || !networkInstance) return;
            const canvas = container.querySelector('canvas');
            if (!canvas) return;
            const rect = container.getBoundingClientRect();
            const domX = e.clientX - rect.left;
            const domY = e.clientY - rect.top;
            const onNode = networkInstance.getNodeAt({ x: domX, y: domY });
            const cursor = (isLinkMode || isUnlinkMode || onNode) ? '' : frameEdgeCursor(hitGroupFrameEdge(domX, domY));
            if (cursor) {
                canvas.style.cursor = cursor;
                container._ndmFrameCursor = true;
            } else if (container._ndmFrameCursor) {
                // 端から離れたら、こちらで変えた形だけを元に戻す (vis-network が付けた形は触らない)
                canvas.style.cursor = '';
                container._ndmFrameCursor = false;
            }
        }
        if (container._ndmTopoHover) container.removeEventListener('pointermove', container._ndmTopoHover);
        container._ndmTopoHover = onTopologyHover;
        container.addEventListener('pointermove', onTopologyHover);

        function onPointerMove(e) {
            if (!draggingGroup || !dragStartPointer) return;

            const rect = container.getBoundingClientRect();
            const domX = e.clientX - rect.left;
            const domY = e.clientY - rect.top;
            const currentPointer = networkInstance.DOMtoCanvas({ x: domX, y: domY });

            const dx = currentPointer.x - dragStartPointer.x;
            const dy = currentPointer.y - dragStartPointer.y;

            // 手で決めた枠があれば、機器と同じだけ動かす
            if (groupInitialFrame) {
                getGroupFrames()[draggingGroup] = { ...groupInitialFrame, x: groupInitialFrame.x + dx, y: groupInitialFrame.y + dy };
            }

            const updates = [];
            Object.keys(groupInitialPositions).forEach(ip => {
                const initPos = groupInitialPositions[ip];
                updates.push({
                    id: ip,
                    x: initPos.x + dx,
                    y: initPos.y + dy,
                    physics: false
                });
            });
            nodesDataSet.update(updates);
        }

        function onPointerUp(e) {
            if (draggingGroup) {
                const groupName = draggingGroup;
                draggingGroup = null;
                dragStartPointer = null;

                document.removeEventListener('pointermove', onPointerMove);
                document.removeEventListener('pointerup', onPointerUp);

                // Save positions (ハブの位置も同じ API で送る。サーバーがハブの id を見分けて config.json に保存する)
                const groupDevices = topoItems.filter(d => (d.group || 'Ungrouped') === groupName);
                const finalPositions = networkInstance.getPositions(groupDevices.map(d => d.ip));
                const payload = [];

                groupDevices.forEach(d => {
                    const pos = finalPositions[d.ip];
                    if (pos) {
                        rememberTopologyPosition(d.ip, pos.x, pos.y);
                        payload.push({ ip: d.ip, x: pos.x, y: pos.y });
                    }
                });

                fetch('/api/devices/positions', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                }).catch(err => console.error('Failed to save group node positions:', err));

                // 手で決めた枠も一緒に動かしたときは、その位置も保存する
                if (groupInitialFrame) {
                    groupInitialFrame = null;
                    saveGroupFrames();
                }
                groupInitialPositions = {};
            }
        }

        // 機器をクリックしたら、構成図の横に「機器設定」のパネルを開く
        networkInstance.on('selectNode', (params) => {
            if (isLinkMode || isUnlinkMode) return; // Don't open edit panel in link/unlink mode
            if (params.nodes.length > 0) {
                const nodeId = params.nodes[0];
                // 今の一覧 (devices) から探す。構成図を描いたときの写し (activeDevices) だと、
                // 別の画面で直した内容 (名前や親) が入っておらず、古い値をパネルに出して保存してしまうことがある
                const dev = devices.find(d => d.ip === nodeId);
                if (dev) {
                    openTopologyEditPanel(dev);
                } else {
                    // IP のない機器 (ハブ) はこのパネルでは直せない (編集は右クリックの「機器の編集」から)。
                    // 前に開いていた別の機器のパネルが残ると、どの機器の設定かわからなくなるので閉じる
                    setElementShown(document.getElementById('topology-edit-panel'), false);
                }
            }
        });

        // 選択が外れたら (何もない所や線をクリックしたとき) パネルを閉じる。
        // params.nodes は「外れたあとに選ばれている機器」。別の機器をクリックしたときは、
        // 新しい機器の selectNode のあとにこの知らせも来るので、何も選ばれていないときだけ閉じる
        // (いつも閉じると、別の機器をクリックしたとたんにパネルが消えてしまう)
        networkInstance.on('deselectNode', (params) => {
            if (params.nodes && params.nodes.length > 0) return;
            setElementShown(document.getElementById('topology-edit-panel'), false);
        });

        // Click event to handle Unlink Mode on nodes and edges
        // 機器とハブのどちらの線も外せる (外し方の決まりは unlinkTopologySelection を参照)
        networkInstance.on('click', (params) => {
            if (isUnlinkMode) {
                unlinkTopologySelection(params.nodes, params.edges);
                networkInstance.unselectAll();
            }
        });

        networkInstance.on('dragEnd', (params) => {

            if (params.nodes.length > 0) {
                const positions = networkInstance.getPositions(params.nodes);
                const payload = [];
                params.nodes.forEach(nodeId => {
                    const pos = positions[nodeId];
                    if (pos) {
                        // 機器でもハブでも、画面の中の一覧に位置を覚える (サーバーはハブの id を見分けて保存する)
                        rememberTopologyPosition(nodeId, pos.x, pos.y);
                        nodesDataSet.update({ id: nodeId, x: pos.x, y: pos.y, physics: false });
                        payload.push({ ip: nodeId, x: pos.x, y: pos.y });
                    }
                });
                
                fetch('/api/devices/positions', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                }).catch(err => console.error('Failed to save node positions:', err));
            }
        });

        // Right-click context menu
        networkInstance.on('oncontext', (params) => {
            params.event.preventDefault();
            const ctxMenu = document.getElementById('topo-context-menu');
            if (!ctxMenu) return;

            const nodeId = networkInstance.getNodeAt(params.pointer.DOM);
            const edgeId = networkInstance.getEdgeAt(params.pointer.DOM);

            if (nodeId) {
                const dev = findTopologyItem(nodeId);
                ctxMenu.dataset.nodeId = nodeId;
                ctxMenu.dataset.edgeId = '';
                document.getElementById('ctx-unlink').style.display = (dev && dev.connectedTo && dev.connectedTo.trim() !== '') ? 'block' : 'none';
                document.getElementById('ctx-edit').style.display = 'block';
                // IP のない機器 (ハブ) は経路を調べられない (traceroute には IP アドレスが要る) ので、経路トレースは出さない
                document.getElementById('ctx-trace').style.display = (dev && dev.isHub) ? 'none' : 'block';
            } else if (edgeId) {
                ctxMenu.dataset.edgeId = edgeId;
                ctxMenu.dataset.nodeId = '';
                document.getElementById('ctx-unlink').style.display = 'block';
                document.getElementById('ctx-edit').style.display = 'none';
                document.getElementById('ctx-trace').style.display = 'none';
            } else {
                ctxMenu.style.display = 'none';
                return;
            }

            ctxMenu.style.display = 'block';
            // メニューの位置は親要素が基準なので、画面上の座標から親要素の位置を引く (そのままだと右下にずれて表示される)
            const ctxParentRect = ctxMenu.offsetParent ? ctxMenu.offsetParent.getBoundingClientRect() : { left: 0, top: 0 };
            ctxMenu.style.left = (params.event.clientX - ctxParentRect.left) + 'px';
            ctxMenu.style.top = (params.event.clientY - ctxParentRect.top) + 'px';
        });

        // Setup visual topology controls
        const treeLayoutBtn = document.getElementById('topo-tree-layout-btn');
        // 構成図のボタン: 親子の順に並べ直す / 全画面表示 / 通信の流れのアニメーションの ON/OFF
        if (treeLayoutBtn) {
            treeLayoutBtn.onclick = () => applyHierarchicalTreeLayout();
        }
        const fullscreenBtn = document.getElementById('topo-fullscreen-btn');
        if (fullscreenBtn) {
            fullscreenBtn.onclick = () => toggleTheaterMode();
        }
        const fxToggleBtn = document.getElementById('topo-fx-toggle-btn');
        if (fxToggleBtn) {
            fxToggleBtn.onclick = () => toggleAnimationFx();
            updateFxButtonState();
        }

        startFlowAnimation();

        initTopologyLatencyChart();
    }

    // 構成図の横にある遅延のグラフを作る。
    function initTopologyLatencyChart() {
        const canvas = document.getElementById('topology-latency-chart');
        if (!canvas) return;

        if (topologyLatencyChart) {
            topologyLatencyChart.destroy();
            topologyLatencyChart = null;
        }

        const activeDevices = devices.filter(d => d.enabled !== false);
        if (activeDevices.length === 0) return;

        const CHART_LINE_COLORS = [
            '#3b82f6', // blue
            '#10b981', // green
            '#f59e0b', // orange
            '#ec4899', // pink
            '#8b5cf6', // purple
            '#06b6d4', // cyan
            '#f43f5e', // rose
            '#14b8a6'  // teal
        ];

        const datasets = activeDevices.map((d, index) => {
            const color = CHART_LINE_COLORS[index % CHART_LINE_COLORS.length];
            
            ensureHistory(d.ip);

            return {
                label: d.name || d.ip,
                deviceIp: d.ip,
                data: latencyHistory[d.ip],
                borderColor: color,
                backgroundColor: 'transparent',
                borderWidth: 2,
                pointRadius: getHistoryLength() > 30 ? 0 : 2,
                pointBackgroundColor: color,
                fill: false,
                tension: 0.4
            };
        });

        const currentTheme = document.documentElement.getAttribute('data-theme') || 'night';
        const isDayMode = (currentTheme === 'day');
        const initialTickColor = isDayMode ? '#1e293b' : '#cbd5e1';
        const initialGridColor = isDayMode ? 'rgba(15, 23, 42, 0.25)' : 'rgba(255, 255, 255, 0.30)';
        const initialBorderColor = isDayMode ? 'rgba(15, 23, 42, 0.6)' : 'rgba(255, 255, 255, 0.55)';
        const initialLegendColor = isDayMode ? '#0f172a' : '#e2e8f0';

        const ctx = canvas.getContext('2d');
        topologyLatencyChart = new Chart(ctx, {
            type: 'line',
            data: {
                labels: timeHistory[activeDevices[0].ip] || Array(getHistoryLength()).fill(''),
                datasets: datasets
            },
            options: {
                responsive: true,
                maintainAspectRatio: false,
                animation: { duration: 0 },
                scales: {
                    x: { 
                        display: true,
                        ticks: { color: initialTickColor, maxTicksLimit: 6, font: { size: 12 } },
                        grid: { color: initialGridColor, lineWidth: 1 },
                        border: { color: initialBorderColor, width: 1 }
                    },
                    y: { 
                        display: true, 
                        min: 0, 
                        grace: '15%',
                        ticks: { color: initialTickColor, font: { size: 12 } },
                        grid: { color: initialGridColor, lineWidth: 1 },
                        border: { color: initialBorderColor, width: 1 }
                    }
                },
                plugins: { 
                    legend: { 
                        display: true, 
                        position: 'bottom',
                        labels: {
                            color: initialLegendColor,
                            font: { size: 11, family: 'Inter, sans-serif' },
                            usePointStyle: true,
                            pointStyle: 'line',
                            boxWidth: 15,
                            padding: 6
                        }
                    }, 
                    tooltip: { enabled: true, mode: 'index', intersect: false }
                },
                layout: { padding: { top: 5, right: 15, bottom: 5, left: 5 } }
            }
        });
    }

    const topoNodeRenderCache = {};
    const topoEdgeRenderCache = {};

    let lastTopologyUpdateMs = 0;
    // 構成図の色と数字を最新の状態にする。図の描き直しは重いので、1 秒に 1 回までにしている。
    function updateTopologyStatus() {
        if (!networkInstance || !nodesDataSet || !viewTopology.classList.contains('active')) return;
        // 全機器の図を作り直す重い処理なので 1 秒に 1 回までにする (超高頻度モードの 0.2 秒更新で画面が重くならないように)
        const nowMs = Date.now();
        if (nowMs - lastTopologyUpdateMs < 1000) return;
        lastTopologyUpdateMs = nowMs;
const activeDevices = devices.filter(d => d.enabled !== false);
        activeDevices.forEach(d => {
            let statusData = window.lastStatusData ? window.lastStatusData[d.ip] : null;
            const { txSvgText, rxSvgText, bandwidthText, latencySvgText, latencyTooltipText } = buildNodeStatusTexts(statusData);

            const isPaused = (d.enabled === false);
            const statusColor = getDeviceStatusColor(d.ip);
            const svgString = createNodeSvg(d.name || d.ip, d.ip, d.image, statusColor, txSvgText, rxSvgText, latencySvgText, isPaused, d.obrEnabled ? describeObrStatus(statusData && statusData.obr) : null);
            const svgUrl = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svgString);
            
            const safeName = escapeXml(d.name || d.ip);
            const safeIp = escapeXml(d.ip);
            const safeGroup = escapeXml(d.group || 'Ungrouped');
            const safeLatencyTooltip = escapeXml(latencyTooltipText || '');
            const safeBandwidthTooltip = escapeXml(bandwidthText || '');
            const newTitle = `${safeName}\nIP: ${safeIp}\nGroup: ${safeGroup}${safeLatencyTooltip}${safeBandwidthTooltip}${d.obrEnabled ? escapeXml('\n' + describeObrStatus(statusData && statusData.obr).detail) : ''}`;

            // Diff check: only update nodesDataSet if SVG or tooltip has changed
            const cacheKey = d.ip;
            const prev = topoNodeRenderCache[cacheKey];
            if (!prev || prev.svgUrl !== svgUrl || prev.title !== newTitle) {
                topoNodeRenderCache[cacheKey] = { svgUrl: svgUrl, title: newTitle };
                try {
                    nodesDataSet.update({
                        id: d.ip,
                        image: svgUrl,
                        label: '',
                        title: newTitle
                    });
                } catch (e) {}
            }
        });

        // IP のない機器 (ハブ): 止まった場所の推定 (suspectedHubIds) が変わったときだけ絵を描き直す
        // 構成図にまだ無いハブ (作り直す前に登録したもの) は飛ばす。update は無い点を「形の決まっていない点」として足してしまうため
        hubs.forEach(h => {
            if (!nodesDataSet.get(h.id)) return;
            const item = hubToTopologyItem(h);
            const visual = buildHubNodeVisual(item, suspectedHubIds.has(h.id));
            const prev = topoNodeRenderCache[h.id];
            if (!prev || prev.svgUrl !== visual.svgUrl || prev.title !== visual.title) {
                topoNodeRenderCache[h.id] = { svgUrl: visual.svgUrl, title: visual.title };
                try {
                    nodesDataSet.update({ id: h.id, image: visual.svgUrl, label: '', title: visual.title });
                } catch (e) {}
            }
        });

        if (edgesDataSet) {
            try {
                const allEdges = edgesDataSet.get();
                allEdges.forEach(edge => {
                    const estyle = getEdgeStyle(edge.from, edge.to);
                    const edgeKey = edge.id;
                    const prevE = topoEdgeRenderCache[edgeKey];
                    const eColor = estyle.color;
                    const eWidth = estyle.width;
                    const eDashes = estyle.dashes;

                    const eColorHex = eColor.color;
                    if (!prevE || prevE.colorHex !== eColorHex || prevE.width !== eWidth || JSON.stringify(prevE.dashes) !== JSON.stringify(eDashes)) {
                        topoEdgeRenderCache[edgeKey] = { colorHex: eColorHex, width: eWidth, dashes: eDashes };
                        edgesDataSet.update({
                            id: edge.id,
                            color: eColor,
                            width: eWidth,
                            dashes: eDashes
                        });
                    }
                });
            } catch (e) {}
        }
    }

    // 機器の接続先を外して保存する。parentIp を渡すとその線だけ、渡さないとすべての線を外す。
    // dev は機器 (devices の 1 件) か、IP のない機器 (hubToTopologyItem の形)。保存先は saveTopologyParents が選ぶ
    async function unlinkDevice(dev, parentIp = null) {
        let newConnectedTo = '';
        if (parentIp && dev.connectedTo) {
            const parents = dev.connectedTo.split(',').map(ip => ip.trim()).filter(ip => ip);
            newConnectedTo = parents.filter(ip => ip !== parentIp).join(',');
        }

        try {
            const res = await saveTopologyParents(dev, newConnectedTo);
            if (res.ok) {
                await fetchDevices(true); // Skip rebuild
                
                // Find and remove the edge from edgesDataSet
                if (parentIp) {
                    edgesDataSet.remove(`edge-${dev.ip}-${parentIp}`);
                } else {
                    const edgesToRemove = edgesDataSet.get({
                        filter: function(item) {
                            return item.from === dev.ip;
                        }
                    });
                    edgesToRemove.forEach(e => edgesDataSet.remove(e.id));
                }
            } else {
                alert('接続の解除に失敗しました。');
            }
        } catch (err) {
            console.error('Error unlinking device:', err);
        }
    }

    // 【選んだ機器か線の、つながりを外す】
    // 目的: 「リンク削除」中のクリック・「リンク削除」を押したときの選択・右クリックの「接続を解除」で、同じ決まりを使う。
    // 入力: nodeIds / edgeIds = 選ばれている機器 (ハブ) と線の名前の配列 (線の名前は「edge-子-親」)
    // 結果: 機器が選ばれていれば、その機器から上への線をすべて外す。線だけなら、その線を外す
    // 必ず機器を先に見る理由: 機器をクリックすると、vis-network はその機器につながる線もすべて選んだものとして渡す。
    //   以前は線を先に見ていたので、ハブをクリックすると、ハブの下の機器の線 (最初の 1 本) が消えていた (2026-11-30 修正)
    // 変更するときの注意: テストは tests/app-functions.check.js
    function unlinkTopologySelection(nodeIds, edgeIds) {
        if (nodeIds && nodeIds.length > 0) {
            const item = findTopologyItem(nodeIds[0]);
            if (!item) return;
            if (item.connectedTo) {
                unlinkDevice(item);
            } else {
                showToast('info', '外せる線がありません', `「${item.name || item.ip}」から上の機器への線はありません。下の機器との線を外すときは、その線をクリックしてください`, 5000);
            }
            return;
        }
        if (edgeIds && edgeIds.length > 0) {
            const parts = String(edgeIds[0]).split('-');
            if (parts.length < 3) return;
            const item = findTopologyItem(parts[1]);
            if (item && item.connectedTo) unlinkDevice(item, parts[2]);
        }
    }

    // Link mode toggle
    const topoLinkBtn = document.getElementById('topo-link-btn');
    if (topoLinkBtn) {
        // リンクの追加のモードを切り替える。ON の間は、2 つを線で結ぶと接続先として登録する (上下の決め方は planTopologyLink を参照。
        // 削除のモードとは同時に使えない)
        topoLinkBtn.addEventListener('click', () => {
            if (!networkInstance) return;
            if (isLinkMode) {
                deactivateLinkMode();
            } else {
                deactivateUnlinkMode();
                isLinkMode = true;
                networkInstance.addEdgeMode();
                topoLinkBtn.classList.add('link-active');
                topoLinkBtn.textContent = '🔗 リンク追加中（もう一度押すと終了）';
                const modeText = document.getElementById('topo-mode-text');
                if (modeText) {
                    modeText.classList.remove('hidden');
                    modeText.style.display = 'inline';
                    modeText.innerHTML = '接続作成モード: ON <span style="font-size:0.8rem;">⚡ つなぐ 2 つをドラッグで結んでください（機器どうしは、下の機器 → 上の機器。ハブは、どちら向きでも同じ）</span>';
                    modeText.style.color = 'var(--warning)';
                }
            }
        });
    }

    // Unlink button
    const topoUnlinkBtn = document.getElementById('topo-unlink-btn');
    if (topoUnlinkBtn) {
        // リンクの削除のモードを切り替える。ON にした時点で線だけを選んでいれば、すぐそれを解除する
        topoUnlinkBtn.addEventListener('click', () => {
            if (!networkInstance) return;
            if (isUnlinkMode) {
                deactivateUnlinkMode();
            } else {
                deactivateLinkMode();
                isUnlinkMode = true;
                topoUnlinkBtn.classList.add('unlink-active');
                topoUnlinkBtn.textContent = '✖ リンク削除中（もう一度押すと終了）';
                const modeText = document.getElementById('topo-mode-text');
                if (modeText) {
                    modeText.classList.remove('hidden');
                    modeText.style.display = 'inline';
                    modeText.innerHTML = '接続解除モード: ON <span style="font-size:0.8rem;">❌ 外したい線をクリックしてください（機器をクリックすると、その機器から上への線をすべて外します）</span>';
                    modeText.style.color = 'var(--error)';
                }
                
                // If there is already a selection, process it immediately!
                // 機器が選ばれているときは、何も外さない。設定のパネルを見るために機器をクリックしただけのことが多く、
                // ボタンを押しただけで、その機器の線がまとめて消えてしまうため (外すときは、改めてクリックしてもらう)
                if (networkInstance.getSelectedNodes().length === 0) {
                    unlinkTopologySelection([], networkInstance.getSelectedEdges());
                }
                networkInstance.unselectAll();
            }
        });
    }

    // Context Menu operations
    const ctxUnlinkBtn = document.getElementById('ctx-unlink');
    if (ctxUnlinkBtn) {
        // 右クリックのメニューのリンクの解除: 押した機器または線の接続を外す
        ctxUnlinkBtn.addEventListener('click', (e) => {
            e.stopPropagation(); // prevent document click from hiding menu before we act
            const ctxMenu = document.getElementById('topo-context-menu');
            const nodeId = ctxMenu.dataset.nodeId;
            const edgeId = ctxMenu.dataset.edgeId;
            ctxMenu.style.display = 'none';

            unlinkTopologySelection(nodeId ? [nodeId] : [], edgeId ? [edgeId] : []);
        });
    }

    const ctxTraceBtn = document.getElementById('ctx-trace');
    if (ctxTraceBtn) {
        // 右クリックのメニューの経路の確認
        ctxTraceBtn.addEventListener('click', () => {
            const ctxMenu = document.getElementById('topo-context-menu');
            const nodeId = ctxMenu ? ctxMenu.dataset.nodeId : '';
            if (ctxMenu) ctxMenu.style.display = 'none';
            if (nodeId) startRouteTrace(nodeId);
        });
    }

    const ctxEditBtn = document.getElementById('ctx-edit');
    if (ctxEditBtn) {
        // 右クリックのメニューの編集: 管理のタブへ移り、編集フォームにこの機器の内容を入れる
        ctxEditBtn.addEventListener('click', (e) => {
            e.stopPropagation(); // prevent document click from hiding menu before we act
            const ctxMenu = document.getElementById('topo-context-menu');
            const nodeId = ctxMenu.dataset.nodeId;
            ctxMenu.style.display = 'none';
            // IP のない機器 (ハブ) は、管理のタブの「IP のない機器」の編集欄を開く
            if (nodeId && isHubId(nodeId)) {
                const hub = hubs.find(h => h.id === nodeId);
                if (hub) {
                    switchTab('tab-manage');
                    setTimeout(() => openHubForm(hub), 50);
                }
                return;
            }
            if (nodeId) {
                const dev = devices.find(d => d.ip === nodeId);
                if (dev) {
                    // 管理のタブへ移り、一覧の ✎ と同じ openDeviceModal で編集フォームに中身を入れる。
                    // なぜ openDeviceModal を使うか: 以前はここに別の入れ方があり、親機器・Web URL・SNMPv3・
                    //   リモート管理・親機器のポートなどを入れていなかった。そのため、前に編集した機器の値がフォームに残り、
                    //   保存するとその値で上書きしてしまっていた (親機器も入らず、前の機器の親のままになっていた)。
                    // 変更するときの注意: フォームの入れ方を変えるときは openDeviceModal だけを直す (ここに書き足さない)
                    switchTab('tab-manage');
                    setTimeout(() => {
                        openDeviceModal(dev);
                        // Highlight matching device row in manage list
                        const manageItems = document.querySelectorAll('.manage-item');
                        manageItems.forEach(el => el.style.background = 'transparent');
                        const targetItem = document.querySelector(`.manage-item [data-ip="${dev.ip}"]`);
                        if (targetItem) targetItem.closest('.manage-item').style.background = 'rgba(59, 130, 246, 0.15)';
                        // Scroll the edit form into view
                        if (devIpInput) devIpInput.scrollIntoView({ behavior: 'smooth', block: 'center' });
                    }, 50);
                }
            }
        });
    }

    // Hide context menu on click anywhere
    document.addEventListener('click', () => {
        const ctxMenu = document.getElementById('topo-context-menu');
        if (ctxMenu) ctxMenu.style.display = 'none';
    });


    // Register New Device button handler
    const manageNewDeviceBtn = document.getElementById('manage-new-device-btn');
    if (manageNewDeviceBtn) {
        // 新しい機器の登録: 編集中の内容を消して、フォームを新規登録の状態に戻す
        manageNewDeviceBtn.addEventListener('click', (e) => {
            e.preventDefault();
            deviceForm.reset();
            if (editOldIpInput) editOldIpInput.value = '';
            if (submitDeviceBtn) submitDeviceBtn.textContent = '機器を保存';
            if (devIpInput) devIpInput.placeholder = '例: 192.168.1.1 または 192.168.1.1, コアルーター';
            
            // Reset image selection
            if (devImageType) {
                devImageType.value = '';
                setElementShown(devImageUploadContainer, false);
                devImageUrl.value = '';
            }

            // Reset parent connections dropdown
            populateConnectionsDropdown();

            // Reset group dropdown to blank
            populateGroupDropdown('');
            if (devGroupNew) { devGroupNew.classList.add('hidden'); devGroupNew.value = ''; }
            if (devGroupInput) devGroupInput.value = '';

            // Clear active list highlights
            manageDeviceList.querySelectorAll('.manage-item').forEach(el => el.style.background = 'transparent');
        });
    }

    // Topology Edit Panel Event Listeners & Helper Functions
    const topoClosePanelBtn = document.getElementById('topo-close-panel-btn');
    if (topoClosePanelBtn) {
        // 構成図の編集パネルを閉じて、モードと選択を解除する
        topoClosePanelBtn.addEventListener('click', () => {
            deactivateAllModes();
            setElementShown(document.getElementById('topology-edit-panel'), false);
            if (networkInstance) networkInstance.unselectAll();
        });
    }

    const topoImageType = document.getElementById('topo-image-type');
    const topoImageUploadContainer = document.getElementById('topo-image-upload-container');
    const topoImageFile = document.getElementById('topo-image-file');
    const topoImageUrl = document.getElementById('topo-image-url');

    if (topoImageType) {
        // 画像の種類で「アップロード」を選んだときだけ、ファイルの選択欄を出す
        // (アップロード欄は最初 class="hidden" なので、setElementShown で出し入れする)
        topoImageType.addEventListener('change', () => {
            if (topoImageType.value === 'upload') {
                setElementShown(topoImageUploadContainer, true);
            } else {
                setElementShown(topoImageUploadContainer, false);
                topoImageUrl.value = '';
            }
        });
    }

    if (topoImageFile) {
        // 構成図の編集パネルから画像を送る。フォームの画像アップロードと同じ API を使う
        topoImageFile.addEventListener('change', async (e) => {
            const file = e.target.files[0];
            if (!file) return;

            const ip = document.getElementById('topo-ip').value;
            const sanitizedIp = ip.replace(/\s/g, '_');

            const headers = {
                'X-Device-IP': sanitizedIp,
                'X-File-Name': encodeURIComponent(file.name)  // 日本語のファイル名もヘッダーで送れるようにする
            };

            const submitBtn = document.querySelector('#topo-node-form button[type="submit"]');
            try {
                if (submitBtn) {
                    submitBtn.disabled = true;
                    submitBtn.textContent = 'アップロード中...';
                }

                const response = await fetch('/api/device/upload-image', {
                    method: 'POST',
                    headers: headers,
                    body: file
                });

                if (response.ok) {
                    const data = await response.json();
                    if (data.path) {
                        topoImageUrl.value = data.path;
                    }
                } else {
                    let reason = '';
                    try { reason = (await response.json()).error || ''; } catch (_) {}
                    alert('画像のアップロードに失敗しました。' + (reason ? '\n' + reason : ''));
                }
            } catch (err) {
                console.error('Error uploading file:', err);
                alert('画像のアップロードに失敗しました。');
            } finally {
                if (submitBtn) {
                    submitBtn.disabled = false;
                    submitBtn.textContent = '設定を保存';
                }
            }
        });
    }

    // 【構成図の「機器設定」のパネルを開く】
    // 目的: 構成図で機器をクリックしたときに、構成図の横で名前・グループ・親・絵を直せるようにする。
    // 入力: dev = 機器 (devices の 1 件)。 結果: なし (パネルに今の値を入れて出す)
    // パネルは最初 class="hidden" なので、setElementShown で出す (style.display では出てこない)。
    // 変更するときの注意: 保存 (topo-node-form の submit) は、ここで入れた値をそのまま送る。
    //   選択肢に無い値は「なし」として送られて消えるので、今の親は keepParentOption で必ず選択肢に残すこと
    function openTopologyEditPanel(dev) {
        const panel = document.getElementById('topology-edit-panel');
        if (!panel) return;
        setElementShown(panel, true);

        document.getElementById('topo-old-ip').value = dev.ip;
        document.getElementById('topo-ip').value = dev.ip;
        document.getElementById('topo-name').value = dev.name || '';
        document.getElementById('topo-group').value = dev.group || '';

        // Populate connected to dropdowns
        const topoParentSel = document.getElementById('topo-parent-ip') || document.getElementById('topo-connected-to');
        const topoConnectedTo2 = document.getElementById('topo-connected-to-2');
        
        const parents = dev.connectedTo ? dev.connectedTo.split(',').map(p => p.trim()).filter(p => p) : [];
        const parent1 = parents[0] || '';
        const parent2 = parents[1] || '';

        // 親の選択肢には、機器と IP のない機器 (ハブ) を入れる (fillParentOptions)。
        // 機器は 2 本まで親につなげる (構成図のリンク追加でも 2 本目ができる) ので、2 つ目の欄にも入れる。
        // 2 つ目の欄が無いと、2 本目の親を持つ機器を保存したときに、2 本目の線が消えてしまう
        if (topoParentSel) {
            fillParentOptions(topoParentSel, dev.ip, 'なし (最上位 / ルート)');
            keepParentOption(topoParentSel, parent1, devices);
            topoParentSel.value = parent1;
        }

        if (topoConnectedTo2) {
            fillParentOptions(topoConnectedTo2, dev.ip, 'なし');
            keepParentOption(topoConnectedTo2, parent2, devices);
            topoConnectedTo2.value = parent2;
        }

        // 絵の欄: 用意した絵ならその名前、それ以外 (アップロードした画像のパス) なら「アップロード」にして欄を出す
        if (dev.image) {
            if (PREDEFINED_ICONS[dev.image]) {
                topoImageType.value = dev.image;
                setElementShown(topoImageUploadContainer, false);
                topoImageUrl.value = '';
            } else {
                topoImageType.value = 'upload';
                setElementShown(topoImageUploadContainer, true);
                topoImageUrl.value = dev.image;
            }
        } else {
            topoImageType.value = '';
            setElementShown(topoImageUploadContainer, false);
            topoImageUrl.value = '';
        }
        // 前の機器で選んだファイルの名前が残らないように、ファイルの選択を空にする
        if (topoImageFile) topoImageFile.value = '';
    }

    const topoNodeForm = document.getElementById('topo-node-form');
    if (topoNodeForm) {
        // 構成図の編集パネルの保存: /api/device/edit で送る
        topoNodeForm.addEventListener('submit', async (e) => {
            e.preventDefault();

            const oldIp = document.getElementById('topo-old-ip').value;
            const name = document.getElementById('topo-name').value.trim();
            const group = document.getElementById('topo-group').value.trim();
            // 使えないグループ名 ("constructor" など) なら、送らずに知らせる
            const topoGroupError = getGroupNameError(group);
            if (topoGroupError) {
                alert(topoGroupError);
                return;
            }

            const topoParentSel = document.getElementById('topo-parent-ip') || document.getElementById('topo-connected-to');
            const connectedToVal1 = topoParentSel?.value || '';
            const connectedToVal2 = document.getElementById('topo-connected-to-2')?.value || '';
            const uniqueParents = [connectedToVal1, connectedToVal2]
                .map(ip => ip.trim())
                .filter((ip, idx, arr) => ip && arr.indexOf(ip) === idx);
            const connectedTo = uniqueParents.join(',');

            let imageVal = '';
            if (topoImageType.value === 'upload') {
                imageVal = topoImageUrl.value;
            } else {
                imageVal = topoImageType.value;
            }

            const originalDev = devices.find(d => d.ip === oldIp);
            const payload = {
                oldIp: oldIp,
                newIp: oldIp, // IP is read-only in topo panel
                name: name,
                group: group,
                community: originalDev ? originalDev.community : 'public',
                enabled: originalDev ? originalDev.enabled : true,
                image: imageVal,
                connectedTo: connectedTo
            };

            try {
                const res = await fetch('/api/device/edit', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });
                if (res.ok) {
                    setElementShown(document.getElementById('topology-edit-panel'), false);
                    await fetchDevices();
                    initTopology();
                } else {
                    // サーバーが理由 (使えないグループ名など) を返したときは、それも出す
                    const err = await res.json().catch(() => null);
                    alert(err && err.error ? `設定の保存に失敗しました。\n\n${err.error}` : '設定の保存に失敗しました。');
                }
            } catch (err) {
                console.error('Error saving settings:', err);
                alert('設定の保存中にエラーが発生しました。');
            }
        });
    }

    // ResizeObserver to handle dynamically resizing #topology-container
    const resizeObserverContainer = document.getElementById('topology-container');
    if (resizeObserverContainer) {
        const ro = new ResizeObserver(() => {
            if (networkInstance) {
                networkInstance.setSize('100%', '100%');
                networkInstance.redraw();
            }
        });
        ro.observe(resizeObserverContainer);
    }

    // ─── SNMP Detailed Modal Logic ───────────────────
    const snmpModal = document.getElementById('snmp-details-modal');
    const closeSnmpBtn = document.getElementById('close-snmp-btn');
    const closeSnmpFooterBtn = document.getElementById('close-snmp-footer-btn');
    let snmpPollInterval = null;
    let currentSnmpIp = null;

    // Iperf tools
    const runIperfBtn = document.getElementById('run-iperf-btn');
    const iperfDurationInput = document.getElementById('iperf-duration');
    const iperfResultContainer = document.getElementById('iperf-result-container');
    const iperfLoading = document.getElementById('iperf-loading');
    const iperfSummary = document.getElementById('iperf-summary');
    const iperfExecutedCommand = document.getElementById('iperf-executed-command');

    if (runIperfBtn) {
        // 機器の詳細画面からの帯域の計測: /api/iperf で開始し、action=status で経過を読んで表示する
        runIperfBtn.addEventListener('click', async () => {
            if (!currentSnmpIp) return;
            const duration = iperfDurationInput ? (iperfDurationInput.value || 5) : 5;
            
            runIperfBtn.disabled = true;
            if (iperfResultContainer) iperfResultContainer.style.display = 'block';
            if (iperfLoading) iperfLoading.style.display = 'flex';
            if (iperfExecutedCommand) iperfExecutedCommand.style.display = 'none';
            if (iperfSummary) {
                iperfSummary.innerHTML = `
                    <div style="margin-top: 10px; text-align: center;">
                        <div style="font-size: 0.85rem; color: var(--text-slate); margin-bottom: 4px;">⚡ 計測中 リアルタイム伝送速度</div>
                        <div style="font-size: 1.8rem; font-weight: 800; color: var(--text-sky);"><span id="modal-iperf-live-speed">0.00</span> <span style="font-size: 1rem;" id="modal-iperf-live-unit">Mbps</span></div>
                    </div>
                `;
            }
            
            try {
                const res = await fetch(`/api/iperf?action=start&ip=${encodeURIComponent(currentSnmpIp)}&t=${duration}`);
                const data = await res.json();
                
                if (data.command && iperfExecutedCommand) {
                    iperfExecutedCommand.textContent = `実行コマンド: ${data.command}`;
                    iperfExecutedCommand.style.display = 'block';
                }

                if (data.status === 'started') {
                    let isRunning = true;
                    let lastOutput = '';
                    while (isRunning) {
                        await new Promise(resolve => setTimeout(resolve, 800));
                        const statusRes = await fetch(`/api/iperf?action=status`);
                        const statusData = await statusRes.json();
                        
                        if (statusData.output) {
                            lastOutput = statusData.output;
                            const latestSpeed = parseLatestIperfSpeed(statusData.output);
                            const modalVal = document.getElementById('modal-iperf-live-speed');
                            const modalUnit = document.getElementById('modal-iperf-live-unit');
                            if (latestSpeed && modalVal && modalUnit) {
                                modalVal.textContent = latestSpeed.val;
                                modalUnit.textContent = latestSpeed.unit;
                            }
                        }
                        if (statusData.running === false) {
                            isRunning = false;
                        }
                    }
                    
                    const latestSpeed = parseLatestIperfSpeed(lastOutput);
                    if (iperfSummary) {
                        iperfSummary.innerHTML = `
                            <div style="font-size: 1.1rem; color: var(--text-lime); margin-bottom: 8px; font-weight: 700;">✅ 計測完了</div>
                            ${latestSpeed ? `<div>最終伝送速度: <span style="font-size: 1.3rem; font-weight: 800; color: var(--text-sky);">${latestSpeed.val} ${latestSpeed.unit}</span></div>` : ''}
                            <div style="font-size: 0.8rem; color: var(--text-muted); margin-top: 6px;">
                                詳細なグラフ・ログは「Iperf3 帯域計測」タブで確認できます。
                            </div>
                        `;
                    }
                } else {
                    if (iperfSummary) iperfSummary.innerHTML = `<span style="color: var(--error);">❌ エラー: ${escapeHTML(data.error || data.message || '計測に失敗しました')}</span>`;
                }
            } catch (err) {
                console.error('Iperf error:', err);
                if (iperfSummary) iperfSummary.innerHTML = `<span style="color: var(--error);">❌ 通信エラーが発生しました</span>`;
            } finally {
                if (iperfLoading) iperfLoading.style.display = 'none';
                runIperfBtn.disabled = false;
            }
        });
    }

    // SNMP 詳細の画面を閉じて、定期の更新を止める。
    function closeSnmpModal() {
        if (snmpModal) {
            snmpModal.classList.remove('active');
        }
        if (snmpPollInterval) {
            clearInterval(snmpPollInterval);
            snmpPollInterval = null;
        }
        if (mtrPollInterval) {
            clearInterval(mtrPollInterval);
            mtrPollInterval = null;
        }
        if (historyLatencyChart) {
            try { historyLatencyChart.destroy(); } catch (e) {}
            historyLatencyChart = null;
        }
        if (historyTrafficChart) {
            try { historyTrafficChart.destroy(); } catch (e) {}
            historyTrafficChart = null;
        }
        currentSnmpIp = null;
    }

    if (closeSnmpBtn) closeSnmpBtn.addEventListener('click', closeSnmpModal);
    if (closeSnmpFooterBtn) closeSnmpFooterBtn.addEventListener('click', closeSnmpModal);
    if (snmpModal) {
        // 画面の外側 (暗い部分) を押したら閉じる。中身を押したときは閉じない
        snmpModal.addEventListener('click', (e) => {
            if (e.target === snmpModal) {
                closeSnmpModal();
            }
        });
    }

    // Tab Switching
    const snmpTabBtns = document.querySelectorAll('.snmp-tab-btn');
    const snmpTabContents = document.querySelectorAll('.snmp-tab-content');

    snmpTabBtns.forEach(btn => {
        // 機器の詳細画面のタブの切り替え
        btn.addEventListener('click', () => {
            const targetTab = btn.getAttribute('data-tab');
            
            snmpTabBtns.forEach(b => b.classList.remove('active'));
            btn.classList.add('active');

            snmpTabContents.forEach(content => {
                if (content.id === targetTab) {
                    content.classList.add('active');
                } else {
                    content.classList.remove('active');
                }
            });

            if (targetTab === 'snmp-tab-history' && currentSnmpIp) {
                initHistoryCharts(currentSnmpIp);
            }
            if (targetTab === 'snmp-tab-mtr') {
                if (mtrConsole) mtrConsole.scrollTop = mtrConsole.scrollHeight;
            }
        });
    });

    // バイト数を読みやすい単位にする。SNMP で読めなかった値は「N/A」にする (0 と区別するため)。
    function formatBytes(bytes) {
        if (bytes === null || bytes === undefined || bytes === '') return 'N/A';
        const str = String(bytes).trim();
        if (str === '' || str.toLowerCase() === 'null' || str.toLowerCase() === 'n/a' || str === '-') return 'N/A';
        const num = Number(str);
        if (isNaN(num) || num < 0) return 'N/A';
        if (num < 1024) return num + ' B';
        const k = 1024;
        const sizes = ['B', 'KB', 'MB', 'GB', 'TB'];
        const i = Math.floor(Math.log(num) / Math.log(k));
        return parseFloat((num / Math.pow(k, i)).toFixed(2)) + ' ' + sizes[i];
    }

    // SNMP の値を表示用の文字にする。空や null は「読めなかった」として fallback を返す。
    function getSnmpValue(val, fallback = 'N/A') {
        if (val === null || val === undefined || val === '') return fallback;
        const str = String(val).trim();
        if (str === '' || str.toLowerCase() === 'null' || str.toLowerCase() === 'n/a' || str === '-') return fallback;
        return str;
    }

    // SNMP 詳細の画面を開いて、取得を始める。
    async function openSnmpDetailsModal(device) {
        if (!snmpModal) return;

        currentSnmpIp = device.ip;

        // Show Modal & set loading state
        snmpModal.classList.add('active');
        document.getElementById('snmp-loading').classList.remove('hidden');
        document.getElementById('snmp-error').classList.add('hidden');
        document.getElementById('snmp-content').classList.add('hidden');

        // Reset to Overview Tab
        snmpTabBtns.forEach(b => {
            if (b.getAttribute('data-tab') === 'snmp-tab-overview') {
                b.classList.add('active');
            } else {
                b.classList.remove('active');
            }
        });
        snmpTabContents.forEach(c => {
            if (c.id === 'snmp-tab-overview') {
                c.classList.add('active');
            } else {
                c.classList.remove('active');
            }
        });

        // Reset Iperf tools
        if (iperfResultContainer) iperfResultContainer.style.display = 'none';
        if (iperfSummary) iperfSummary.textContent = '';
        if (iperfDurationInput) iperfDurationInput.value = 5;

        // Set basic modal header
        document.getElementById('snmp-modal-title').textContent = `${device.name || device.ip} - SNMP詳細情報`;
        
        // Status dot coloring
        const statusDot = document.getElementById('snmp-modal-status-dot');
        if (statusDot) {
            statusDot.className = 'status-dot';
            const cardDot = document.getElementById(`dot-${device.ip.replace(/\./g, '-')}`);
            if (cardDot) {
                if (cardDot.classList.contains('success')) {
                    statusDot.classList.add('success');
                } else if (cardDot.classList.contains('error')) {
                    statusDot.classList.add('error');
                } else {
                    statusDot.classList.add('paused');
                }
            } else {
                statusDot.classList.add('success');
            }
        }

        // Fetch immediately
        await fetchSnmpDetails(device, false);

        // Start real-time polling every 3 seconds
        if (snmpPollInterval) clearInterval(snmpPollInterval);
        // 詳細画面を開いている間、3 秒ごとに情報を読み直す
        snmpPollInterval = setInterval(async () => {
            // 前回の取得 (全インターフェース・経路表の走査で数秒〜数十秒かかる) が終わるまで次を送らない
            // 重なるとサーバーの作業スレッドを占有し、機器にも問い合わせが殺到して取得失敗の原因になる
            if (currentSnmpIp === device.ip && !snmpFetchInFlight) {
                await fetchSnmpDetails(device, true);
            }
        }, 3000);
    }

    let snmpFetchInFlight = false;
    // SNMP 詳細を取得する入口。取得中の印を必ず元に戻すため、本体 (fetchSnmpDetailsInner) を包んでいる。
    async function fetchSnmpDetails(device, isQuiet) {
        snmpFetchInFlight = true;
        try {
            return await fetchSnmpDetailsInner(device, isQuiet);
        } finally {
            snmpFetchInFlight = false;
        }
    }

    // SNMP 詳細を取得して画面に反映する本体。isQuiet が true だと、定期の更新として読み込み中の表示を出さない。
    async function fetchSnmpDetailsInner(device, isQuiet) {
        if (!isQuiet) {
            document.getElementById('snmp-loading').classList.remove('hidden');
            document.getElementById('snmp-error').classList.add('hidden');
            document.getElementById('snmp-content').classList.add('hidden');
        }

        try {
            const res = await fetch(`/api/device/snmp-details?ip=${encodeURIComponent(device.ip)}`);
            if (!res.ok) {
                throw new Error(`HTTP error ${res.status}`);
            }
            const data = await res.json();
            if (data.error) {
                throw new Error(data.error);
            }

            // Check if user closed or switched modal while fetching
            if (currentSnmpIp !== device.ip) return;

            // Populate Overview Tab
            document.getElementById('snmp-sysName').textContent = getSnmpValue(data.sysName, device.name || 'N/A');
            document.getElementById('snmp-ip').textContent = device.ip;
            document.getElementById('snmp-sysUpTime').textContent = getSnmpValue(data.sysUpTime, 'N/A');
            // SNMP取得失敗時はサーバーが返す原因 (snmpError) を表示する
            document.getElementById('snmp-sysDescr').textContent = data.snmpError ? `⚠ ${data.snmpError}` : getSnmpValue(data.sysDescr, 'N/A');

            // CPU Progress
            const rawCpu = getSnmpValue(data.cpu, 'N/A');
            if (rawCpu !== 'N/A') {
                const cpuVal = Number(rawCpu);
                if (!isNaN(cpuVal)) {
                    document.getElementById('snmp-cpu-text').textContent = `${cpuVal}%`;
                    document.getElementById('snmp-cpu-bar').style.width = `${cpuVal}%`;
                } else {
                    document.getElementById('snmp-cpu-text').textContent = 'N/A';
                    document.getElementById('snmp-cpu-bar').style.width = '0%';
                }
            } else {
                document.getElementById('snmp-cpu-text').textContent = 'N/A';
                document.getElementById('snmp-cpu-bar').style.width = '0%';
            }

            // RAM Progress
            const ramTotal = Number(data.ramTotal);
            const ramUsed = Number(data.ramUsed);
            if (!isNaN(ramTotal) && ramTotal > 0 && !isNaN(ramUsed) && data.ramUsed !== null && data.ramUsed !== undefined && getSnmpValue(data.ramUsed, 'N/A') !== 'N/A' && getSnmpValue(data.ramTotal, 'N/A') !== 'N/A') {
                const ramUsedGb = (ramUsed / (1024 * 1024 * 1024)).toFixed(2);
                const ramTotalGb = (ramTotal / (1024 * 1024 * 1024)).toFixed(2);
                const ramPct = Math.round((ramUsed / ramTotal) * 100);
                document.getElementById('snmp-ram-text').textContent = `${ramUsedGb} / ${ramTotalGb} GB (${ramPct}%)`;
                document.getElementById('snmp-ram-bar').style.width = `${ramPct}%`;
            } else {
                document.getElementById('snmp-ram-text').textContent = 'N/A';
                document.getElementById('snmp-ram-bar').style.width = '0%';
            }

            // Storage Progress
            const diskTotal = Number(data.diskTotal);
            const diskUsed = Number(data.diskUsed);
            if (!isNaN(diskTotal) && diskTotal > 0 && !isNaN(diskUsed) && data.diskUsed !== null && data.diskUsed !== undefined && getSnmpValue(data.diskUsed, 'N/A') !== 'N/A' && getSnmpValue(data.diskTotal, 'N/A') !== 'N/A') {
                const diskUsedGb = (diskUsed / (1024 * 1024 * 1024)).toFixed(2);
                const diskTotalGb = (diskTotal / (1024 * 1024 * 1024)).toFixed(2);
                const diskPct = Math.round((diskUsed / diskTotal) * 100);
                document.getElementById('snmp-disk-text').textContent = `${diskUsedGb} / ${diskTotalGb} GB (${diskPct}%)`;
                document.getElementById('snmp-disk-bar').style.width = `${diskPct}%`;
            } else {
                document.getElementById('snmp-disk-text').textContent = 'N/A';
                document.getElementById('snmp-disk-bar').style.width = '0%';
            }

            // Populate Interfaces Table
            const ifBody = document.getElementById('snmp-interfaces-table-body');
            ifBody.innerHTML = '';
            if (data.interfaces && data.interfaces.length > 0) {
                data.interfaces.forEach(iface => {
                    const tr = document.createElement('tr');
                    tr.style.borderBottom = '1px solid var(--glass-border)';
                    
                    const hasStatus = iface.operStatus && iface.adminStatus;
                    const isUp = iface.operStatus === 'up';
                    const operStr = iface.operStatus ? (isUp ? '稼働 (UP)' : '停止 (DOWN)') : 'N/A';
                    const adminStr = iface.adminStatus ? (iface.adminStatus === 'up' ? '有効' : '無効') : 'N/A';
                    
                    let badgeBg = 'rgba(100,116,139,0.15)'; // gray
                    let badgeColor = 'var(--text-muted)';
                    let badgeBorder = 'rgba(100,116,139,0.3)';
                    let dotBg = 'var(--text-muted)';
                    
                    if (hasStatus) {
                        if (isUp) {
                            badgeBg = 'rgba(16,185,129,0.15)'; // green
                            badgeColor = 'var(--success)';
                            badgeBorder = 'rgba(16,185,129,0.3)';
                            dotBg = 'var(--success)';
                        } else {
                            badgeBg = 'rgba(239,68,68,0.15)'; // red
                            badgeColor = 'var(--error)';
                            badgeBorder = 'rgba(239,68,68,0.3)';
                            dotBg = 'var(--error)';
                        }
                    }
                    
                    const statusBadge = `<span style="display:inline-flex; align-items:center; gap:5px; padding:2px 8px; border-radius:12px; font-size:0.8rem; font-weight:600; background:${badgeBg}; color:${badgeColor}; border:1px solid ${badgeBorder};"><span style="width:6px; height:6px; border-radius:50%; background:${dotBg};"></span>${operStr} / ${adminStr}</span>`;
                    
                    // Errors and Discards (サーバーが data.interfaces の各要素に付与済み)
                    // ※ 以前ここで未定義の statusData を参照しており、インターフェースが1つでもあると
                    //   ReferenceError で SNMP詳細画面の描画全体が失敗していた
                    const inErr = getSnmpValue(iface.inErrors, '0');
                    const outErr = getSnmpValue(iface.outErrors, '0');
                    const inDisc = getSnmpValue(iface.inDiscards, '0');
                    const outDisc = getSnmpValue(iface.outDiscards, '0');
                    const dInErr = getSnmpValue(iface.deltaInErrors, '0');
                    const dOutErr = getSnmpValue(iface.deltaOutErrors, '0');
                    const dInDisc = getSnmpValue(iface.deltaInDiscards, '0');
                    const dOutDisc = getSnmpValue(iface.deltaOutDiscards, '0');

                    const hasRecentErrors = Number(dInErr) > 0 || Number(dOutErr) > 0 || Number(dInDisc) > 0 || Number(dOutDisc) > 0;
                    const errorText = `
                        <div style="font-size:0.8rem; line-height:1.2;">
                            <div title="合計エラー数 (受信/送信)">Err: <span style="color:${(Number(inErr)+Number(outErr)>0)?'var(--text-red)':'inherit'}">${inErr} / ${outErr}</span></div>
                            <div title="合計破棄パケット数 (受信/送信)">Disc: <span style="color:${(Number(inDisc)+Number(outDisc)>0)?'var(--text-amber)':'inherit'}">${inDisc} / ${outDisc}</span></div>
                            ${hasRecentErrors ? `<div style="margin-top:2px; color:var(--text-red); font-weight:bold; font-size:0.78rem;">⚠️ +${Number(dInErr)+Number(dOutErr)+Number(dInDisc)+Number(dOutDisc)} (1秒間)</div>` : ''}
                        </div>
                    `;
                    
                    // Clean bandwidth value
                    let bw = getSnmpValue(iface.bandwidth, '-');
                    if (bw === 'N/A' || bw === 'Null' || bw.includes('Error') || bw.includes('Calc...') || bw === 'Tx: - / Rx: - Mbps') {
                        bw = '-';
                    }
                    
                    tr.innerHTML = `
                        <td style="padding: 10px 15px; font-weight:600; color:var(--text-muted);">${escapeHTML(getSnmpValue(iface.index, 'N/A'))}</td>
                        <td style="padding: 10px 15px; font-weight:600; color:var(--text-main);">${escapeHTML(getSnmpValue(iface.name || iface.desc, 'N/A'))}</td>
                        <td style="padding: 10px 15px;">${statusBadge}</td>
                        <td style="padding: 10px 15px;">${escapeHTML(getSnmpValue(iface.speed, 'N/A'))}</td>
                        <td style="padding: 10px 15px; font-weight:600; color:var(--primary);">${escapeHTML(bw)}</td>
                        <td style="padding: 10px 15px; font-family:monospace;">${escapeHTML(formatBytes(iface.inOctets))}</td>
                        <td style="padding: 10px 15px; font-family:monospace;">${escapeHTML(formatBytes(iface.outOctets))}</td>
                        <td style="padding: 10px 15px;">${errorText}</td>
                    `;
                    ifBody.appendChild(tr);
                });
            } else {
                ifBody.innerHTML = '<tr><td colspan="8" style="padding:20px; text-align:center; color:var(--text-muted);">インターフェース情報が見つかりません。</td></tr>';
            }

            // Populate ARP Table
            const arpBody = document.getElementById('snmp-arp-table-body');
            arpBody.innerHTML = '';
            if (data.arp && data.arp.length > 0) {
                data.arp.forEach(entry => {
                    const tr = document.createElement('tr');
                    tr.style.borderBottom = '1px solid var(--glass-border)';
                    tr.innerHTML = `
                        <td style="padding: 8px 12px; color:var(--text-muted);">ポート ${escapeHTML(getSnmpValue(entry.interface, 'N/A'))}</td>
                        <td style="padding: 8px 12px; font-weight:600; color:var(--text-main);">${escapeHTML(getSnmpValue(entry.ipAddress, 'N/A'))}</td>
                        <td style="padding: 8px 12px; font-family:monospace; color:var(--text-muted);">${escapeHTML(getSnmpValue(entry.macAddress, 'N/A'))}</td>
                    `;
                    arpBody.appendChild(tr);
                });
            } else {
                arpBody.innerHTML = '<tr><td colspan="3" style="padding:15px; text-align:center; color:var(--text-muted);">ARPエントリが見つかりません。</td></tr>';
            }

            // Populate Routing Table
            const routeBody = document.getElementById('snmp-routes-table-body');
            routeBody.innerHTML = '';
            if (data.routes && data.routes.length > 0) {
                data.routes.forEach(entry => {
                    const tr = document.createElement('tr');
                    tr.style.borderBottom = '1px solid var(--glass-border)';
                    
                    const typeMap = { 'indirect': '間接', 'direct': '直接', 'invalid': '無効', 'other': 'その他', 'unknown': '不明' };
                    const protoMap = { 'local': 'ローカル', 'static': '静的', 'rip': 'RIP', 'ospf': 'OSPF', 'bgp': 'BGP', 'icmp': 'ICMP', 'other': 'その他' };
                    
                    const rawNextHop = getSnmpValue(entry.nextHop, 'N/A');
                    const nextHopJP = rawNextHop === '0.0.0.0' ? '直接接続 / ローカル' : rawNextHop;
                    const typeJP = typeMap[entry.type] || getSnmpValue(entry.type, '不明');
                    const protoJP = protoMap[entry.proto] || getSnmpValue(entry.proto, '静的');

                    tr.innerHTML = `
                        <td style="padding: 8px 12px; font-weight:600; color:var(--text-main);">${escapeHTML(getSnmpValue(entry.destination, 'N/A'))}</td>
                        <td style="padding: 8px 12px; color:var(--success);">${escapeHTML(nextHopJP)}</td>
                        <td style="padding: 8px 12px; color:var(--text-muted);">${escapeHTML(getSnmpValue(entry.mask, 'N/A'))}</td>
                        <td style="padding: 8px 12px; font-size:0.8rem;"><span style="color:var(--primary);">${escapeHTML(protoJP)}</span> <span style="color:var(--text-muted);">(${escapeHTML(typeJP)})</span></td>
                    `;
                    routeBody.appendChild(tr);
                });
            } else {
                routeBody.innerHTML = '<tr><td colspan="4" style="padding:15px; text-align:center; color:var(--text-muted);">ルーティングエントリが見つかりません。</td></tr>';
            }

            // Populate TCP Connections Table
            const tcpBody = document.getElementById('snmp-tcp-table-body');
            tcpBody.innerHTML = '';
            if (data.tcp && data.tcp.length > 0) {
                data.tcp.forEach(conn => {
                    const tr = document.createElement('tr');
                    tr.style.borderBottom = '1px solid var(--glass-border)';
                    
                    const isEst = conn.state === 'ESTABLISHED';
                    const stateMap = {
                        'ESTABLISHED': '接続確立 (ESTABLISHED)',
                        'LISTEN': '接続待ち (LISTEN)',
                        'CLOSED': 'クローズ (CLOSED)',
                        'SYN_SENT': '接続要求送信 (SYN_SENT)',
                        'SYN_RECEIVED:': '接続要求受信 (SYN_RCVD)',
                        'FIN_WAIT_1': '終了待ち1 (FIN_WAIT_1)',
                        'FIN_WAIT_2': '終了待ち2 (FIN_WAIT_2)',
                        'CLOSE_WAIT': 'クローズ待ち (CLOSE_WAIT)',
                        'LAST_ACK': '最終確認待ち (LAST_ACK)',
                        'CLOSING': 'クローズ中 (CLOSING)',
                        'TIME_WAIT': '時間待ち (TIME_WAIT)',
                        'UNKNOWN': '不明'
                    };
                    const stateJP = stateMap[conn.state] || getSnmpValue(conn.state, '不明');
                    const stateBadge = `<span style="padding:2px 6px; border-radius:6px; font-size:0.78rem; font-weight:600; background:${isEst ? 'rgba(16,185,129,0.1)' : 'rgba(100,116,139,0.1)'}; color:${isEst ? 'var(--success)' : 'var(--text-muted)'}; border:1px solid ${isEst ? 'rgba(16,185,129,0.2)' : 'var(--glass-border)'};">${escapeHTML(stateJP)}</span>`;
                    
                    tr.innerHTML = `
                        <td style="padding: 8px 15px; font-family:monospace; color:var(--text-main);">${escapeHTML(getSnmpValue(conn.localAddress, 'N/A'))}</td>
                        <td style="padding: 8px 15px; font-family:monospace; color:var(--text-muted);">${escapeHTML(getSnmpValue(conn.remoteAddress, 'N/A'))}</td>
                        <td style="padding: 8px 15px;">${stateBadge}</td>
                    `;
                    tcpBody.appendChild(tr);
                });
            } else {
                tcpBody.innerHTML = '<tr><td colspan="3" style="padding:20px; text-align:center; color:var(--text-muted);">アクティブなTCPソケットが見つかりません。</td></tr>';
            }

            // Populate Vendor Specific Tab
            const vendorTabBtn = document.getElementById('snmp-tab-btn-vendor');
            const vendorContainer = document.getElementById('snmp-vendor-details-container');
            if (data.vendor && data.vendor.type) {
                if (vendorTabBtn) vendorTabBtn.style.display = 'block';
                
                const typeMap = { 'Camera': 'カメラ', 'UPS': 'UPS (無停電電源装置)', 'Switch': 'ネットワークスイッチ', 'Wireless AP': '無線アクセスポイント' };
                const typeJP = typeMap[data.vendor.type] || data.vendor.type;
                document.getElementById('snmp-vendor-type-title').textContent = `${typeJP} - 個別仕様`;
                
                vendorContainer.innerHTML = '';
                
                const keyMap = {
                    'resolution': '解像度',
                    'fps': 'フレームレート',
                    'temperature': '内部温度',
                    'fanSpeed': 'ファン回転速度',
                    'batteryStatus': 'バッテリー残量',
                    'voltage': '入力電圧',
                    'load': '出力負荷率',
                    'fanStatus': 'ファン状態',
                    'powerRedundancy': '電源冗長性状態',
                    'chassisTemp': '筐体温度',
                    'frequency': '無線周波数帯'
                };

                Object.keys(data.vendor).forEach(key => {
                    if (key === 'type') return;
                    
                    const label = keyMap[key] || key.replace(/([A-Z])/g, ' $1').replace(/^./, str => str.toUpperCase());
                    const val = getSnmpValue(data.vendor[key], 'N/A');
                    
                    let valJP = val;
                    if (val === 'OK') valJP = '正常 (OK)';
                    else if (val === 'Active / Redundant') valJP = '稼働中 / 冗長化正常';
                    
                    const rowDiv = document.createElement('div');
                    rowDiv.style.display = 'flex';
                    rowDiv.style.justifyContent = 'space-between';
                    rowDiv.style.padding = '8px 12px';
                    rowDiv.style.background = 'var(--inset-bg)';
                    rowDiv.style.borderRadius = '8px';
                    rowDiv.style.border = '1px solid var(--glass-border)';
                    rowDiv.innerHTML = `
                        <span style="color: var(--text-muted); font-weight: 500;">${label}:</span>
                        <span style="color: var(--text-main); font-weight: 600;">${valJP}</span>
                    `;
                    vendorContainer.appendChild(rowDiv);
                });
            } else {
                if (vendorTabBtn) vendorTabBtn.style.display = 'none';
            }

            // Switch to show content
            if (!isQuiet) {
                document.getElementById('snmp-loading').classList.add('hidden');
                document.getElementById('snmp-content').classList.remove('hidden');
            }

        } catch (err) {
            console.error('Failed to load SNMP details:', err);
            if (!isQuiet) {
                document.getElementById('snmp-loading').classList.add('hidden');
                document.getElementById('snmp-error-msg').textContent = err.message;
                document.getElementById('snmp-error').classList.remove('hidden');
            }
        }
    }

    // --- Automated Stress Tester ---
    async function runStressTests() {
        console.log("Starting Stress Test Suite...");
        
        const overlay = document.createElement('div');
        overlay.id = 'test-runner-overlay';
        overlay.style.position = 'fixed';
        overlay.style.bottom = '20px';
        overlay.style.right = '20px';
        overlay.style.width = '350px';
        overlay.style.maxHeight = '400px';
        overlay.style.backgroundColor = 'rgba(15, 23, 42, 0.95)';
        overlay.style.border = '2px solid #3b82f6';
        overlay.style.borderRadius = '12px';
        overlay.style.padding = '15px';
        overlay.style.color = '#f8fafc';
        overlay.style.fontFamily = 'monospace';
        overlay.style.fontSize = '12px';
        overlay.style.zIndex = '99999';
        overlay.style.overflowY = 'auto';
        overlay.style.boxShadow = '0 10px 15px -3px rgba(0,0,0,0.5)';
        overlay.innerHTML = `
            <h4 style="margin:0 0 10px 0; color:#3b82f6; border-bottom:1px solid #1e293b; padding-bottom:5px;">Stress Test Runner (100 Taps)</h4>
            <div id="test-progress-list"></div>
            <div id="test-summary" style="margin-top:10px; font-weight:bold; color:#10b981;">Running...</div>
        `;
        document.body.appendChild(overlay);

        const progressList = document.getElementById('test-progress-list');
        const summaryDiv = document.getElementById('test-summary');

        const logMsg = (msg, color = '#cbd5e1') => {
            const div = document.createElement('div');
            div.style.color = color;
            div.style.marginBottom = '4px';
            div.textContent = msg;
            progressList.appendChild(div);
            overlay.scrollTop = overlay.scrollHeight;
        };

        const errors = [];
        const captureError = (msg) => {
            errors.push(msg);
            logMsg(`Error detected: ${msg}`, '#ef4444');
        };

        // Intercept global errors
        const oldOnError = window.onerror;
        // 自動テストの間に起きたエラーを記録する。元の処理があれば、それも呼ぶ
        window.onerror = (message, source, lineno, colno, error) => {
            captureError(`${message} at ${source}:${lineno}:${colno}`);
            if (oldOnError) oldOnError(message, source, lineno, colno, error);
            return false;
        };
        const oldOnRejection = window.onunhandledrejection;
        // await の失敗で、どこにも受け止められなかったものも同じように記録する
        window.onunhandledrejection = (event) => {
            captureError(`Unhandled Promise Rejection: ${event.reason}`);
            if (oldOnRejection) oldOnRejection(event);
        };
        const oldConsoleError = console.error;
        console.error = (...args) => {
            const msg = args.join(' ');
            if (msg.includes('deprecated') || msg.includes('vis-network')) {
                oldConsoleError.apply(console, args);
                return;
            }
            captureError(`Console error: ${msg}`);
            oldConsoleError.apply(console, args);
        };

        const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

        try {
            await sleep(1000);

            // Test 1: View switching (100 times)
            logMsg("Test 1: View Tab Switching (100 times)...", '#60a5fa');
            const tabDashboard = document.getElementById('tab-dashboard');
            const tabTopology = document.getElementById('tab-topology');
            if (tabDashboard && tabTopology) {
                for (let i = 0; i < 100; i++) {
                    tabTopology.click();
                    tabDashboard.click();
                    if (i % 25 === 0) {
                        logMsg(`  Completed ${i} iterations`);
                        await sleep(10);
                    }
                }
                logMsg("Test 1: Success (100/100)", '#10b981');
            } else {
                captureError("View switcher tab elements not found");
            }

            // Test 2: Manage View Switching (100 times)
            logMsg("Test 2: Manage View Tab Switching (100 times)...", '#60a5fa');
            const tabManageTest = document.getElementById('tab-manage');
            if (tabManageTest && tabDashboard) {
                for (let i = 0; i < 100; i++) {
                    tabManageTest.click();
                    tabDashboard.click();
                    if (i % 25 === 0) {
                        logMsg(`  Completed ${i} iterations`);
                        await sleep(10);
                    }
                }
                logMsg("Test 2: Success (100/100)", '#10b981');
            } else {
                captureError("Manage tab button not found");
            }

            // Test 3: Topo Fit Button (100 times)
            logMsg("Test 3: Topo Fit Button Click (100 times)...", '#60a5fa');
            const topoFitBtn = document.getElementById('topo-fit-btn');
            if (topoFitBtn) {
                tabTopology.click();
                await sleep(500);
                for (let i = 0; i < 100; i++) {
                    topoFitBtn.click();
                    if (i % 25 === 0) {
                        logMsg(`  Completed ${i} iterations`);
                        await sleep(10);
                    }
                }
                tabDashboard.click();
                logMsg("Test 3: Success (100/100)", '#10b981');
            } else {
                captureError("Topology fit button not found");
            }

            // Test 4: SNMP Modal tab switches (100 times)
            logMsg("Test 4: SNMP Modal opening & tab switching...", '#60a5fa');
            const cards = document.querySelectorAll('.device-card, tr[style*="cursor: pointer"]');
            if (cards.length > 0) {
                const targetCard = cards[0];
                logMsg("  Opening SNMP details modal...");
                
                const dblclickEvent = new MouseEvent('dblclick', {
                    bubbles: true,
                    cancelable: true,
                    view: window
                });
                targetCard.dispatchEvent(dblclickEvent);
                
                await sleep(600);

                const snmpTabBtns = document.querySelectorAll('.snmp-tab-btn');
                const closeSnmpBtn = document.getElementById('close-snmp-btn');
                if (snmpTabBtns.length > 0 && closeSnmpBtn) {
                    logMsg("  Tapping tabs 100 times...");
                    for (let i = 0; i < 100; i++) {
                        snmpTabBtns.forEach(btn => btn.click());
                        if (i % 25 === 0) {
                            logMsg(`  Completed ${i} iterations`);
                            await sleep(10);
                        }
                    }
                    logMsg("  Closing SNMP modal...");
                    closeSnmpBtn.click();
                    logMsg("Test 4: Success (100/100)", '#10b981');
                } else {
                    captureError("SNMP tabs or close button not found");
                }
            } else {
                logMsg("  [Skip] No device cards found to trigger SNMP modal");
            }

            // Summarize
            if (errors.length === 0) {
                summaryDiv.textContent = "Test Completed! 0 errors.";
                summaryDiv.style.color = '#10b981';
            } else {
                summaryDiv.textContent = `Test Completed with ${errors.length} errors.`;
                summaryDiv.style.color = '#ef4444';
            }

            const report = {
                success: errors.length === 0,
                errors: errors,
                timestamp: new Date().toISOString()
            };

            await fetch('/api/test-results', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(report)
            });

            logMsg("Results sent to server.", '#cbd5e1');

        } catch (testErr) {
            captureError(`Suite crash: ${testErr.message}`);
        }
    }

    if (location.search.includes('run-tests=1')) {
        runStressTests();
    }


    // =========================================================
    // Export / Import Devices (JSON)
    // =========================================================
    const exportBtn = document.getElementById('export-devices-btn');
    if (exportBtn) {
        // 機器一覧を JSON のファイルで保存する。サーバーへの通信はせず、画面が持っている devices をそのまま書き出す
        exportBtn.addEventListener('click', () => {
            const data = JSON.stringify(devices, null, 2);
            const blob = new Blob([data], { type: 'application/json' });
            const url = URL.createObjectURL(blob);
            const a = document.createElement('a');
            a.href = url;
            a.download = `devices_export_${new Date().toISOString().slice(0,10)}.json`;
            a.click();
            URL.revokeObjectURL(url);
        });
    }

    const importFile = document.getElementById('import-devices-file');
    if (importFile) {
        // 機器一覧の JSON の取り込み: 確認のあと /api/devices/import へ送る (今の機器一覧は置き換わる)
        importFile.addEventListener('change', async (e) => {
            const file = e.target.files[0];
            if (!file) return;
            try {
                const text = await file.text();
                const parsed = JSON.parse(text);
                if (!Array.isArray(parsed)) { alert('ファイル形式が無効です。JSON配列形式のファイルを指定してください。'); return; }
                // サーバー側のインポートは「現在の機器一覧をすべて置き換える」動作 (追加ではない) なので、その通りに確認する
                // (以前は「既存設定に追加されます」と表示され、登録済みの機器が消えることが分からなかった)
                const confirmed = confirm(`${parsed.length} 台のデバイスをインポートします。\n\n⚠ 現在登録されている ${devices.length} 台の機器一覧は、すべてこのファイルの内容に置き換わります（ファイルにない機器は削除されます）。\n\nよろしいですか？`);
                if (!confirmed) return;

                const res = await fetch('/api/devices/import', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(parsed)
                });
                if (res.ok) {
                    await fetchDevices();
                    renderManageList();
                    alert('インポート完了しました。');
                } else {
                    const err = await res.json().catch(() => ({ error: 'Unknown error' }));
                    alert(`インポート失敗: ${err.error}`);
                }
            } catch (err) {
                alert(`ファイルの読み込みに失敗しました: ${err.message}`);
            }
            importFile.value = '';
        });
    }

    // =========================================================
    // Export / Import Devices (CSV)
    // Excel で編集できる形式。パスワードは含めない
    // =========================================================
    const CSV_COLUMNS = [
        { key: 'ip', label: 'IPアドレス' },
        { key: 'name', label: '機器名' },
        { key: 'group', label: 'グループ' },
        { key: 'enabled', label: '監視' },
        { key: 'checkType', label: '監視方式' },
        { key: 'port', label: 'ポート' },
        { key: 'community', label: 'コミュニティ名' },
        { key: 'connectedTo', label: '接続先' },
        { key: 'vendorContact', label: '保守連絡先' },
        { key: 'webUrl', label: '管理画面URL' },
        { key: 'deviceType', label: '機器種別' },
        { key: 'snmpVersion', label: 'SNMPバージョン' },
        { key: 'snmpUser', label: 'SNMPユーザー' },
        { key: 'snmpAuthProto', label: 'SNMP認証方式' },
        { key: 'snmpPrivProto', label: 'SNMP暗号化方式' },
        { key: 'obrEnabled', label: 'OBR無線確認' }
];

    // 1 項目を CSV の形にする。=,+,-,@ で始まる文字は Excel が数式として実行するので、先頭に ' を付けて防ぐ
    function toCsvCell(value) {
        let text = (value === null || value === undefined) ? '' : String(value);
        if (/^[=+\-@\t\r]/.test(text)) text = "'" + text;
        return /[",\r\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text;
    }

    // CSV の文字列を行と項目に分ける (""で囲まれた中のカンマ・改行も正しく扱う)
    function parseCsvText(text) {
        const rows = [];
        let row = [], cell = '', inQuotes = false;
        for (let i = 0; i < text.length; i++) {
            const ch = text[i];
            if (inQuotes) {
                if (ch === '"') {
                    if (text[i + 1] === '"') { cell += '"'; i++; }
                    else inQuotes = false;
                } else {
                    cell += ch;
                }
            } else if (ch === '"' && cell === '') {
                inQuotes = true;
            } else if (ch === ',') {
                row.push(cell); cell = '';
            } else if (ch === '\n' || ch === '\r') {
                if (ch === '\r' && text[i + 1] === '\n') i++;
                row.push(cell); cell = '';
                rows.push(row); row = [];
            } else {
                cell += ch;
            }
        }
        if (cell !== '' || row.length > 0) { row.push(cell); rows.push(row); }
        return rows.filter(r => r.some(c => c.trim() !== ''));
    }

    // CSV の行を機器データにする。問題のある行は errors に理由を入れる
    function csvRowsToDevices(rows) {
        const errors = [];
        if (rows.length < 2) return { items: [], errors: ['データ行がありません'] };
        const keyOf = {};
        CSV_COLUMNS.forEach(c => { keyOf[c.label] = c.key; keyOf[c.key.toLowerCase()] = c.key; });
        const headers = rows[0].map(h => keyOf[h.replace(/^﻿/, '').trim()] || keyOf[h.replace(/^﻿/, '').trim().toLowerCase()] || null);
        if (!headers.includes('ip')) return { items: [], errors: ['1行目に「IPアドレス」の列が見つかりません'] };

        const ipRegex = /^(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)$/;
        const items = [], seen = new Set();
        rows.slice(1).forEach((cells, index) => {
            const lineNo = index + 2;
            const item = {};
            headers.forEach((key, col) => {
                if (!key || cells[col] === undefined) return;
                // エクスポート時に付けた先頭の ' を取り除く
                item[key] = cells[col].trim().replace(/^'(?=[=+\-@])/, '');
            });
            if (!ipRegex.test(item.ip || '')) { errors.push(`${lineNo}行目: IPアドレスが正しくありません (${item.ip || '空欄'})`); return; }
            if (seen.has(item.ip)) { errors.push(`${lineNo}行目: IPアドレス ${item.ip} が重複しています`); return; }

            if (item.enabled !== undefined) {
                const flag = item.enabled.toLowerCase();
                if (flag === '') delete item.enabled;   // 空欄は「変更しない」(一時停止中の機器が勝手に再開しないように)
                else if (['有効', 'on', 'true', '1'].includes(flag)) item.enabled = true;
else if (['無効', 'off', 'false', '0'].includes(flag)) item.enabled = false;
                else { errors.push(`${lineNo}行目: 「監視」は 有効 / 無効 で指定してください (${item.enabled})`); return; }
            }
            if (item.obrEnabled !== undefined) {
                const flag = item.obrEnabled.toLowerCase();
                if (flag === '') delete item.obrEnabled;
                else if (['有効', 'on', 'true', '1'].includes(flag)) item.obrEnabled = true;
                else if (['無効', 'off', 'false', '0'].includes(flag)) item.obrEnabled = false;
                else { errors.push(`${lineNo}行目: 「OBR無線確認」は 有効 / 無効 で指定してください`); return; }
            }
            if (item.checkType !== undefined) {
                item.checkType = item.checkType.toLowerCase() || 'icmp';
                if (!['icmp', 'tcp'].includes(item.checkType)) { errors.push(`${lineNo}行目: 「監視方式」は icmp / tcp で指定してください`); return; }
            }
            if (item.port !== undefined) {
                // 空欄は「変更しない」扱いにする (0 で上書きすると、登録済みの TCP 監視のポートが消えてしまう)
                if (item.port === '') {
                    delete item.port;
                } else {
                    const port = Number(item.port);
                    if (!Number.isInteger(port) || port < 0 || port > 65535) { errors.push(`${lineNo}行目: ポート番号が正しくありません (${item.port})`); return; }
                    item.port = port;
                }
            }
            if (item.checkType === 'tcp' && !item.port) {
                const current = devices.find(d => d.ip === item.ip);
                if (!current || !current.port) { errors.push(`${lineNo}行目: TCP 監視にはポート番号が必要です`); return; }
            }
            seen.add(item.ip);
            items.push(item);
        });
        return { items, errors };
    }

    // Excel で保存した CSV は Shift_JIS のことがあるので、UTF-8 として読めなければ Shift_JIS で読む
    async function readCsvFileText(file) {
        const buffer = await file.arrayBuffer();
        try {
            return new TextDecoder('utf-8', { fatal: true }).decode(buffer);
        } catch (e) {
            return new TextDecoder('shift_jis').decode(buffer);
        }
    }

    const exportCsvBtn = document.getElementById('export-devices-csv-btn');
    if (exportCsvBtn) {
        // 機器一覧を CSV のファイルで保存する。列は CSV_COLUMNS で決まる
        exportCsvBtn.addEventListener('click', () => {
            const lines = [CSV_COLUMNS.map(c => c.label).join(',')];
            devices.forEach(d => {
                lines.push(CSV_COLUMNS.map(c => {
                    if (c.key === 'enabled') return d.enabled === false ? '無効' : '有効';
                    if (c.key === 'obrEnabled') return d.obrEnabled ? '有効' : '無効';
return toCsvCell(d[c.key]);
                }).join(','));
            });
            // 先頭の BOM は、Excel が日本語を文字化けさせずに開くための印
            const blob = new Blob(['﻿' + lines.join('\r\n') + '\r\n'], { type: 'text/csv;charset=utf-8' });
            const url = URL.createObjectURL(blob);
            const a = document.createElement('a');
            a.href = url;
            a.download = `devices_export_${new Date().toISOString().slice(0, 10)}.csv`;
            a.click();
            URL.revokeObjectURL(url);
        });
    }

    const importCsvFile = document.getElementById('import-devices-csv-file');
    if (importCsvFile) {
        // 機器一覧の CSV の取り込み: 読めない行を知らせ、確認のあと /api/devices/bulk で登録・更新する
        importCsvFile.addEventListener('change', async (e) => {
            const file = e.target.files[0];
            if (!file) return;
            try {
                const { items, errors } = csvRowsToDevices(parseCsvText(await readCsvFileText(file)));
                const errorText = errors.length > 0
                    ? `\n\n⚠ 次の ${errors.length} 行は取り込みません:\n${errors.slice(0, 10).join('\n')}${errors.length > 10 ? '\n…ほか' : ''}`
                    : '';
                if (items.length === 0) {
                    alert(`取り込める機器がありません。${errorText}`);
                    return;
                }
                const updateCount = items.filter(item => devices.some(d => d.ip === item.ip)).length;
                const message = `CSV を取り込みます。\n\n・新しく追加: ${items.length - updateCount} 台\n・登録済みを更新: ${updateCount} 台\n\nCSV にない機器はそのまま残ります。パスワードなど CSV にない項目も変わりません。${errorText}\n\nよろしいですか？`;
                if (!confirm(message)) return;

                const res = await fetch('/api/devices/bulk', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(items)
                });
                if (res.ok) {
                    // 200 でも、中身に問題がある行は飛ばされている。取り込めた台数を知らせ、飛ばした行は IP を一覧で出す
                    const result = describeBulkSkipped(await res.json().catch(() => null));
                    await fetchDevices();
                    renderManageList();
                    const imported = items.length - result.skipped;
                    showToast(result.skipped > 0 ? 'warning' : 'success', 'CSV インポート', `${imported} 台を取り込みました。`);
                    if (result.message) alert(result.message);
                } else {
                    const err = await res.json().catch(() => ({ error: 'Unknown error' }));
                    alert(`インポート失敗: ${err.error}`);
                }
            } catch (err) {
                alert(`ファイルの読み込みに失敗しました: ${err.message}`);
            } finally {
                importCsvFile.value = '';
            }
        });
    }

    // =========================================================
    // SNMPv3 Form Fields Toggle
    // =========================================================
    const devSnmpVersion = document.getElementById('dev-snmp-version');
    const snmpv3Fields = document.getElementById('snmpv3-fields');
    const devSnmpPrivProto = document.getElementById('dev-snmp-priv-proto');
    const snmpv3PrivPassGroup = document.getElementById('snmpv3-priv-pass-group');

    const devObrEnabled = document.getElementById('dev-obr-enabled');
    if (devObrEnabled) {
        // OBR の確認を有効にしたときだけ、パスワードなどの欄を出す
        devObrEnabled.addEventListener('change', () => {
            const obrGroupEl = document.getElementById('dev-obr-group');
            if (obrGroupEl) obrGroupEl.classList.toggle('hidden', !devObrEnabled.checked);
        });
    }

    // 親機器を選び直したら、「親機器のポート」の選択肢をその親のポートに作り直す。
    // 前の親のポート番号は新しい親では別のポートを指すので、選択は「自動」に戻す。
    const devParentIpSel = document.getElementById('dev-parent-ip');
    if (devParentIpSel) {
        devParentIpSel.addEventListener('change', () => {
            const childIp = editOldIpInput ? editOldIpInput.value : '';
            loadUplinkPortOptions(devParentIpSel.value || '', childIp, '');
        });
    }

    if (devSnmpVersion && snmpv3Fields) {
        // SNMPv3 を選んだときだけ、ユーザー名や認証の欄を出す
        devSnmpVersion.addEventListener('change', () => {
            snmpv3Fields.classList.toggle('hidden', devSnmpVersion.value !== 'v3');
        });
    }

    if (devSnmpPrivProto && snmpv3PrivPassGroup) {
        // 暗号化の方式が「なし」のときは、暗号化のパスワードの欄を隠す
        devSnmpPrivProto.addEventListener('change', () => {
            snmpv3PrivPassGroup.style.display = devSnmpPrivProto.value === 'none' ? 'none' : 'block';
        });
    }

    // =========================================================
    // Bulk Action Bar
    // =========================================================
    let bulkSelectedIps = new Set();

    // 選択した機器の台数に合わせて、一括操作の帯を表示する。
    // 入力: bulkSelectedIps の台数  結果: 1 台以上なら帯と台数を表示し、0 台なら隠す
    // なぜ hidden の付け外しか: index.html の帯には hidden が付いている。style.css の .hidden は !important なので、
    // style.display を変えても帯は表示されない。この小窓 (グループ変更) も同じなので、同じ方法にそろえている
    function updateBulkBar() {
        const bar = document.getElementById('bulk-action-bar');
        const label = document.getElementById('bulk-count-label');
        if (!bar || !label) return;
        const count = bulkSelectedIps.size;
        bar.classList.toggle('hidden', count === 0);
        if (count > 0) {
            label.textContent = `${count} 台選択中`;
        }
    }

    // Listen for device card selections from the existing multi-select logic
    // The existing code sets .selected class; observe mutations to sync bulkSelectedIps
    const deviceListEl2 = document.getElementById('device-list');
    if (deviceListEl2) {
        const observer = new MutationObserver(() => {
            const selected = deviceListEl2.querySelectorAll('.device-card.selected');
            bulkSelectedIps.clear();
            selected.forEach(el => {
                const ip = el.dataset.ip || el.querySelector('[data-ip]')?.dataset.ip;
                if (ip) bulkSelectedIps.add(ip);
            });
            updateBulkBar();
        });
        // childList も見る理由: 札を作り直すと選択は消えるが、class の変更としては通知されない。
        // 見ていないと、操作のあとも消えた札の台数が帯に残る
        observer.observe(deviceListEl2, { subtree: true, childList: true, attributes: true, attributeFilter: ['class'] });
    }

    const bulkPauseBtn = document.getElementById('bulk-pause-btn');
    const bulkResumeBtn = document.getElementById('bulk-resume-btn');
    const bulkGroupBtn = document.getElementById('bulk-group-btn');
    const bulkGroupPopup = document.getElementById('bulk-group-popup');
    const bulkGroupApplyBtn = document.getElementById('bulk-group-apply-btn');
    const bulkDeleteBtn = document.getElementById('bulk-delete-btn');
    const bulkClearBtn = document.getElementById('bulk-clear-btn');

    // 選択した機器へ一括操作を送る。
    async function doBulkAction(action, extra = {}) {
        if (bulkSelectedIps.size === 0) return;
        const body = { ips: [...bulkSelectedIps], action, ...extra };
        try {
            const res = await fetch('/api/devices/bulk-action', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(body)
            });
            if (res.ok) {
                await fetchDevices();
                renderManageList();
            } else {
                const err = await res.json().catch(() => ({ error: 'Unknown error' }));
                alert(`操作失敗: ${err.error}`);
            }
        } catch (e) {
            console.error('Bulk action failed:', e);
        }
    }

    if (bulkPauseBtn) {
        bulkPauseBtn.addEventListener('click', () => doBulkAction('disable'));
    }
    if (bulkResumeBtn) {
        bulkResumeBtn.addEventListener('click', () => doBulkAction('enable'));
    }
    if (bulkGroupBtn && bulkGroupPopup) {
        // グループの変更の小窓を開閉する。stopPropagation は、下の「どこかを押したら閉じる」処理を動かさないため
        bulkGroupBtn.addEventListener('click', (e) => {
            e.stopPropagation();
            bulkGroupPopup.classList.toggle('hidden');
        });
        // 小窓の中を押しても閉じないようにする。これがないと、入力欄を押した時点で閉じて文字を入れられない
        bulkGroupPopup.addEventListener('click', (e) => e.stopPropagation());
        // 小窓の外を押したら閉じる
        document.addEventListener('click', () => {
            bulkGroupPopup.classList.add('hidden');
        });
    }
    if (bulkGroupApplyBtn) {
        // 選択中の機器のグループを変更する
        bulkGroupApplyBtn.addEventListener('click', async () => {
            const groupName = document.getElementById('bulk-group-input').value.trim();
            // 使えないグループ名 ("constructor" など) なら、送らずに知らせる (小窓は開いたままにして、直せるようにする)
            const bulkGroupError = getGroupNameError(groupName);
            if (bulkGroupError) {
                alert(bulkGroupError);
                return;
            }
            // 変更するときの注意: 操作の名前はサーバーの /api/devices/bulk-action と同じにする。知らない名前は 400 で断られる
            await doBulkAction('change-group', { group: groupName });
            if (bulkGroupPopup) bulkGroupPopup.classList.add('hidden');
        });
    }
    if (bulkDeleteBtn) {
        // 選択中の機器を確認のあと削除し、選択も解除する
        bulkDeleteBtn.addEventListener('click', async () => {
            if (!confirm(`選択中の ${bulkSelectedIps.size} 台を削除します。よろしいですか？`)) return;
            await doBulkAction('delete');
            bulkSelectedIps.clear();
            updateBulkBar();
        });
    }
    if (bulkClearBtn) {
        // 選択をすべて解除する。機器には何もしない
        bulkClearBtn.addEventListener('click', () => {
            // Deselect all
            const selectedEls = document.querySelectorAll('.device-card.selected');
            selectedEls.forEach(el => el.classList.remove('selected'));
            bulkSelectedIps.clear();
            updateBulkBar();
        });
    }

    // ─── MTR / History Logic ─────────────────────
    const stopMtrBtn = document.getElementById('stop-mtr-btn');

    // MTR (経路の診断) のボタンと表示を、実行前の状態に戻す。
    function mtrResetUI() {
        runMtrBtn.disabled = false;
        if (stopMtrBtn) stopMtrBtn.style.display = 'none';
        setElementShown(mtrLoading, false);
    }

    if (runMtrBtn) {
        // 経路診断の開始: /api/mtr で開始して、下のタイマーで経過を読む
        runMtrBtn.addEventListener('click', async () => {
            if (!currentSnmpIp) return;

            runMtrBtn.disabled = true;
            if (stopMtrBtn) {
                stopMtrBtn.style.display = 'inline-flex';
                stopMtrBtn.disabled = false;
                stopMtrBtn.textContent = '⏹ 診断を停止';
            }
            // 「診断中」の表示は最初 class="hidden" なので、setElementShown で出す (style.display では出てこない)
            setElementShown(mtrLoading, true);
            mtrConsole.textContent = '> MTR 診断を初期化中...\n';

            try {
                const res = await fetch(`/api/mtr?action=start&ip=${encodeURIComponent(currentSnmpIp)}`);
                const data = await res.json();

                if (data.status === 'started') {
                    if (mtrPollInterval) clearInterval(mtrPollInterval);
                    // たまった出力を繰り返し読んで表示する。running が false になったら読むのをやめる
                    mtrPollInterval = setInterval(async () => {
                        try {
                            const statusRes = await fetch(`/api/mtr?action=status`);
                            const statusData = await statusRes.json();

                            if (statusData.output) {
                                mtrConsole.textContent = statusData.output;
                                mtrConsole.scrollTop = mtrConsole.scrollHeight;
                            }

                            if (statusData.running === false) {
                                clearInterval(mtrPollInterval);
                                mtrPollInterval = null;
                                mtrResetUI();
                            }
                        } catch (pollErr) {
                            // Network error during polling — stop the interval and restore UI
                            console.warn('MTR poll error:', pollErr);
                            clearInterval(mtrPollInterval);
                            mtrPollInterval = null;
                            mtrConsole.textContent += `\n⚠️ ポーリング中に通信エラーが発生しました\n`;
                            mtrResetUI();
                        }
                    }, 1000);
                } else {
                    mtrConsole.textContent += `❌ エラー: ${data.error || '開始できませんでした'}\n`;
                    mtrResetUI();
                }
            } catch (err) {
                console.error('MTR error:', err);
                mtrConsole.textContent += `❌ 通信エラーが発生しました\n`;
                mtrResetUI();
            }
        });
    }

    if (stopMtrBtn) {
        // 経路診断の中止: 先に画面の読み取りをやめてから、サーバーに tracert を止めてもらう
        stopMtrBtn.addEventListener('click', async () => {
            stopMtrBtn.disabled = true;
            stopMtrBtn.textContent = '中断中...';
            // Stop the client-side polling loop
            if (mtrPollInterval) {
                clearInterval(mtrPollInterval);
                mtrPollInterval = null;
            }
            // Ask server to kill the tracert process
            try { await fetch('/api/mtr?action=stop'); } catch(e) {}
            mtrConsole.textContent += '\n⏹ 診断を中断しました\n';
            mtrResetUI();
        });
    }

    // 過去のグラフの画面で、機器の記録を読んでグラフを作る。
    async function initHistoryCharts(ip) {
        const latencyCtx = document.getElementById('history-latency-chart')?.getContext('2d');
        const trafficCtx = document.getElementById('history-traffic-chart')?.getContext('2d');
        if (!latencyCtx || !trafficCtx) return;

        try {
            const res = await fetch(`/api/history?ip=${encodeURIComponent(ip)}`);
            const json = await res.json();
            
            if (json.status === 'success' && json.data) {
                const labels = json.data.map(d => {
                    const timeVal = d.Timestamp || d['タイムスタンプ'] || '';
                    const dt = new Date(timeVal);
                    if (isNaN(dt.getTime())) return '';
                    return `${dt.getHours()}:${String(dt.getMinutes()).padStart(2,'0')}`;
                });
                const latencyData = json.data.map(d => parseFloat(d.Latency_ms || d['遅延_ms']) || 0);
                // 通信量を取得できなかった時刻 (「-」) は、通信が 0 だったように見えないよう線を引かない
                const toMbpsOrGap = (value) => { const n = parseFloat(value); return Number.isNaN(n) ? null : n; };
                const txData = json.data.map(d => toMbpsOrGap(d.Tx_Mbps || d['送信_Mbps']));
                const rxData = json.data.map(d => toMbpsOrGap(d.Rx_Mbps || d['受信_Mbps']));

                if (historyLatencyChart) historyLatencyChart.destroy();
                if (historyTrafficChart) historyTrafficChart.destroy();

                const { textColor, gridColor } = getChartThemeColors();

                historyLatencyChart = new Chart(latencyCtx, {
                    type: 'line',
                    data: {
                        labels: labels,
                        datasets: [{
                            label: '遅延 (ms)',
                            data: latencyData,
                            borderColor: '#3b82f6',
                            backgroundColor: 'rgba(59, 130, 246, 0.1)',
                            fill: true,
                            tension: 0.3,
                            pointRadius: 0
                        }]
                    },
                    options: {
                        responsive: true,
                        maintainAspectRatio: false,
                        plugins: { legend: { labels: { color: textColor } } },
                        scales: {
                            x: { ticks: { color: textColor, maxTicksLimit: 10 }, grid: { color: gridColor } },
                            y: { ticks: { color: textColor }, grid: { color: gridColor }, beginAtZero: true }
                        }
                    }
                });

                historyTrafficChart = new Chart(trafficCtx, {
                    type: 'line',
                    data: {
                        labels: labels,
                        datasets: [
                            {
                                label: '送信 (Tx Mbps)',
                                data: txData,
                                borderColor: '#ec4899',
                                backgroundColor: 'transparent',
                                tension: 0.3,
                                pointRadius: 0
                            },
                            {
                                label: '受信 (Rx Mbps)',
                                data: rxData,
                                borderColor: '#10b981',
                                backgroundColor: 'transparent',
                                tension: 0.3,
                                pointRadius: 0
                            }
                        ]
                    },
                    options: {
                        responsive: true,
                        maintainAspectRatio: false,
                        plugins: { legend: { labels: { color: textColor } } },
                        scales: {
                            x: { ticks: { color: textColor, maxTicksLimit: 10 }, grid: { color: gridColor } },
                            y: { ticks: { color: textColor }, grid: { color: gridColor }, beginAtZero: true }
                        }
                    }
                });
            }
        } catch (err) {
            console.error('Failed to load history:', err);
        }
    }

    // iperf3 の出力から最新の速度を取り出す。sender / receiver の行は測定全体の平均なので飛ばす。
    function parseLatestIperfSpeed(output) {
        if (!output) return null;
        const lines = output.split('\n');
        for (let i = lines.length - 1; i >= 0; i--) {
            const line = lines[i];
            if (line.includes('sender') || line.includes('receiver')) continue;
            
            const match = line.match(/(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)\s+sec.*?(\d+(?:\.\d+)?)\s+([KMGb]?bits\/sec)/i);
            if (match) {
                const start = parseFloat(match[1]);
                const end = parseFloat(match[2]);
                const val = parseFloat(match[3]);
                const unitRaw = match[4];
                
                if (end - start <= 1.5) {
                    return {
                        val: val.toFixed(2),
                        unit: unitRaw,
                        start: start,
                        end: end
                    };
                }
            }
        }
        return null;
    }

    // iperf3 の出力全体からグラフを作り直す。UDP のときはジッターの線も出す。
    function updateIperfChart(output) {
        if (!iperfChart || !output) return;
        const lines = output.split('\n');
        const dataPoints = [];
        let hasUdpJitter = false;

        lines.forEach(line => {
            if (line.includes('sender') || line.includes('receiver') || line.includes('SUM')) return;

            const timeMatch = line.match(/^\[(\d{2}:\d{2}:\d{2})\]/);
            const tsStr = timeMatch ? timeMatch[1] : null;

            // Check for UDP line: [  5]   0.00-1.00   sec  1.19 MBytes  10.0 Mbits/sec  0.035 ms  0/892 (0%)
            const udpMatch = line.match(/(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)\s+sec.*?(\d+(?:\.\d+)?)\s+([KMGb]?bits\/sec)\s+(\d+(?:\.\d+)?)\s+ms/i);
            if (udpMatch) {
                const start = parseFloat(udpMatch[1]);
                const end = parseFloat(udpMatch[2]);
                let mbits = parseFloat(udpMatch[3]);
                const unitRaw = udpMatch[4];
                const jitMs = parseFloat(udpMatch[5]);
                if (/Gbits/i.test(unitRaw)) mbits *= 1000;
                else if (/Kbits/i.test(unitRaw)) mbits /= 1000;

                if (end - start <= 1.5) {
                    hasUdpJitter = true;
                    dataPoints.push({ sec: end, val: mbits, jit: jitMs, label: tsStr || `${start}-${end}s` });
                }
            } else {
                // Parse standard TCP/generic interval lines
                const match = line.match(/(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)\s+sec.*?(\d+(?:\.\d+)?)\s+([KMGb]?bits\/sec)/i);
                if (match) {
                    const start = parseFloat(match[1]);
                    const end = parseFloat(match[2]);
                    let mbits = parseFloat(match[3]);
                    const unitRaw = match[4];
                    if (/Gbits/i.test(unitRaw)) mbits *= 1000;
                    else if (/Kbits/i.test(unitRaw)) mbits /= 1000;

                    if (end - start <= 1.5) {
                        dataPoints.push({ sec: end, val: mbits, jit: null, label: tsStr || `${start}-${end}s` });
                    }
                }
            }
        });

        // Deduplicate and sort
        const uniquePoints = [];
        const seenSec = new Set();
        dataPoints.forEach(p => {
            if (!seenSec.has(p.sec)) {
                seenSec.add(p.sec);
                uniquePoints.push(p);
            }
        });
        uniquePoints.sort((a, b) => a.sec - b.sec);

        if (uniquePoints.length > 0) {
            const trimmedPoints = uniquePoints.length > 60 ? uniquePoints.slice(-60) : uniquePoints;
            iperfChart.data.labels = trimmedPoints.map(p => p.label);
            iperfChart.data.datasets[0].data = trimmedPoints.map(p => p.val);

            // If UDP jitter is detected, add or update dataset[1]
            if (hasUdpJitter) {
                if (iperfChart.data.datasets.length < 2) {
                    iperfChart.data.datasets.push({
                        label: 'ジッター (ms)',
                        data: [],
                        borderColor: '#f59e0b',
                        borderWidth: 2,
                        pointRadius: 3,
                        pointBackgroundColor: '#fbbf24',
                        borderDash: [3, 3],
                        fill: false,
                        tension: 0.2,
                        yAxisID: 'yJitter'
                    });
                    if (!iperfChart.options.scales.yJitter) {
                        iperfChart.options.scales.yJitter = {
                            position: 'right',
                            beginAtZero: true,
                            grid: { drawOnChartArea: false },
                            ticks: { font: { size: 12 } },
                            title: { display: true, text: 'ジッター (ms)', font: { size: 12, weight: 'bold' } }
                        };
                    }
                }
                iperfChart.data.datasets[1].data = trimmedPoints.map(p => p.jit);
            }
            iperfChart.update();
        }
    }

    // Update tab switching to trigger history load
    snmpTabBtns.forEach(btn => {
        // 詳細画面のタブごとの追加の処理: 履歴のタブではグラフを作り、経路診断のタブでは出力の最後まで移動する
        btn.addEventListener('click', () => {
            const targetTab = btn.getAttribute('data-tab');
            if (targetTab === 'snmp-tab-history' && currentSnmpIp) {
                initHistoryCharts(currentSnmpIp);
            }
            if (targetTab === 'snmp-tab-mtr') {
                if (mtrConsole) mtrConsole.scrollTop = mtrConsole.scrollHeight;
            }
        });
    });


    // ---- OSS License Modal ----
    const ossLicenseModal  = document.getElementById('oss-license-modal');
    const ossLicenseBtn    = document.getElementById('oss-license-btn');
    const closeOssBtn      = document.getElementById('close-oss-license-btn');
    const closeOssFooter   = document.getElementById('close-oss-license-footer-btn');

    // 利用しているソフトのライセンスの画面を開く。
    function openOssModal() {
        if (ossLicenseModal) {
            ossLicenseModal.style.display = 'flex';
            // 表示してから少し遅らせて active を付ける。同時に付けると、ふわっと出るアニメーションが働かない
            setTimeout(function() { ossLicenseModal.classList.add('active'); }, 10);
        }
    }
    // ライセンスの画面を閉じる。
    function closeOssModal() {
        if (ossLicenseModal) {
            ossLicenseModal.classList.remove('active');
            // 消えるアニメーションが終わるのを待ってから隠す
            setTimeout(function() { ossLicenseModal.style.display = 'none'; }, 250);
        }
    }

    if (ossLicenseBtn)   ossLicenseBtn.addEventListener('click', openOssModal);
    if (closeOssBtn)     closeOssBtn.addEventListener('click', closeOssModal);
    if (closeOssFooter)  closeOssFooter.addEventListener('click', closeOssModal);
    if (ossLicenseModal) {
        ossLicenseModal.addEventListener('click', function(e) {
            if (e.target === ossLicenseModal) closeOssModal();
        });
    }

    // =========================================================================
    // 8 Major Features Implementation
    // =========================================================================

    // 1. Simple Mode (かんたん表示) Toggle
    const uiModeToggleBtn = document.getElementById('ui-mode-toggle-btn');
    const uiModeIcon = document.getElementById('ui-mode-icon');
    const uiModeText = document.getElementById('ui-mode-text');
    let currentUiMode = localStorage.getItem('netmon_ui_mode') || 'detail';

    // 見た目のモード (simple など) を切り替えて、ブラウザに記憶する。
    function applyUiMode(mode) {
        currentUiMode = mode;
        localStorage.setItem('netmon_ui_mode', mode);
        if (mode === 'simple') {
            document.body.classList.add('simple-mode');
            if (uiModeIcon) uiModeIcon.textContent = '🎨';
            if (uiModeText) uiModeText.textContent = 'かんたん表示中';
            if (uiModeToggleBtn) uiModeToggleBtn.classList.add('active');
        } else {
            document.body.classList.remove('simple-mode');
            if (uiModeIcon) uiModeIcon.textContent = '📊';
            if (uiModeText) uiModeText.textContent = '詳細表示モード';
            if (uiModeToggleBtn) uiModeToggleBtn.classList.remove('active');
        }
    }

    if (uiModeToggleBtn) {
        // かんたん表示と詳細表示を切り替える
        uiModeToggleBtn.addEventListener('click', () => {
            const newMode = (currentUiMode === 'simple') ? 'detail' : 'simple';
            applyUiMode(newMode);
            showToast('info', '表示モード', (newMode === 'simple') ? 'かんたん表示モードに切り替えました' : '詳細表示モードに切り替えました');
        });
    }
    applyUiMode(currentUiMode);

    // 2. Report Export (ワンクリック点検報告書出力)
    const btnExportReport = document.getElementById('btn-export-report');
    if (btnExportReport) {
        // 今日のレポートを別のタブで開く
        btnExportReport.addEventListener('click', () => {
            window.open('/api/reports/export?period=today', '_blank');
        });
    }

    // 3. Audit Log Modal (操作履歴・監査ログ)
    const auditModal = document.getElementById('audit-modal');
    const btnOpenAuditModal = document.getElementById('btn-open-audit-modal');
    const closeAuditModalBtn = document.getElementById('close-audit-modal-btn');
    const closeAuditModalFooterBtn = document.getElementById('close-audit-modal-footer-btn');
    const auditLogList = document.getElementById('audit-log-list');

    // 監査ログの画面を開いて、記録を読む。
    async function openAuditModal() {
        if (!auditModal) return;
        auditModal.style.display = 'flex';
        setTimeout(() => auditModal.classList.add('active'), 10);
        
        if (auditLogList) {
            auditLogList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:20px;">履歴を読み込み中...</div>';
            try {
                const res = await fetch('/api/audit-logs');
                if (res.ok) {
                    const data = await res.json();
                    if (data.logs && data.logs.length > 0) {
                        auditLogList.innerHTML = data.logs.map(line => {
                            const match = line.match(/^\[(.*?)\]\s+\[(.*?)\]\s+\[(.*?)\]\s+\[(.*?)\]\s+(.*)$/);
                            if (match) {
                                const [_, ts, ip, action, target, details] = match;
                                return `
                                    <div class="audit-entry">
                                        <span style="color:var(--text-muted); font-size:0.8rem; white-space:nowrap;">${escapeHTML(ts)}</span>
                                        <span class="audit-action-tag">${escapeHTML(action)}</span>
                                        <span style="font-weight:600; color:var(--primary); font-size:0.8rem; min-width:90px;">${escapeHTML(target)}</span>
                                        <span style="color:var(--text-main); font-size:0.8rem; flex:1;">${escapeHTML(details)}</span>
                                    </div>
                                `;
                            }
                            return `<div style="padding:4px 8px; color:var(--text-main);">${escapeHTML(line)}</div>`;
                        }).join('');
                    } else {
                        auditLogList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:20px;">記録された操作履歴はありません。</div>';
                    }
                }
            } catch (err) {
                auditLogList.innerHTML = '<div style="color:var(--error); text-align:center; padding:20px;">履歴の取得に失敗しました。</div>';
            }
        }
    }

    // 監査ログの画面を閉じる。
    function closeAuditModal() {
        if (auditModal) {
            auditModal.classList.remove('active');
            setTimeout(() => auditModal.style.display = 'none', 250);
        }
    }

    if (btnOpenAuditModal) btnOpenAuditModal.addEventListener('click', openAuditModal);
    if (closeAuditModalBtn) closeAuditModalBtn.addEventListener('click', closeAuditModal);
    if (closeAuditModalFooterBtn) closeAuditModalFooterBtn.addEventListener('click', closeAuditModal);
    if (auditModal) {
        // 画面の外側 (暗い部分) を押したら閉じる。中身を押したときは閉じない
        auditModal.addEventListener('click', (e) => {
            if (e.target === auditModal) closeAuditModal();
        });
    }

    // 期間の比較モーダル
    // 目的: 起動ごとに分かれている監視記録をまとめて、2 つの期間の差を機器ごとに見られるようにする。
    // 変更するときの注意: 集計はサーバーの /api/reports/compare が行う。機器名は escapeHTML を通すこと。
    const compareModal = document.getElementById('compare-modal');

    // 日付を入力欄の形 (yyyy-MM-dd) にする。toISOString は世界標準時になり、日本の朝には前日になるので使わない
    function toLocalDateValue(date) {
        return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
    }

    // 4 つの日付の入力欄へまとめて入れる
    function setComparePeriods(fromA, toA, fromB, toB) {
        document.getElementById('compare-from-a').value = toLocalDateValue(fromA);
        document.getElementById('compare-to-a').value = toLocalDateValue(toA);
        document.getElementById('compare-from-b').value = toLocalDateValue(fromB);
        document.getElementById('compare-to-b').value = toLocalDateValue(toB);
    }

    // 先週と今週 (月曜始まり) を入れる。getDay は日曜が 0 なので、月曜からの日数に直す
    function setCompareLastWeek() {
        const today = new Date();
        const monday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - ((today.getDay() + 6) % 7));
        const lastMonday = new Date(monday.getFullYear(), monday.getMonth(), monday.getDate() - 7);
        const lastSunday = new Date(monday.getFullYear(), monday.getMonth(), monday.getDate() - 1);
        setComparePeriods(lastMonday, lastSunday, monday, today);
    }

    // 先月と今月を入れる。Date の日に 0 を指定すると、前の月の末日になる
    function setCompareLastMonth() {
        const today = new Date();
        setComparePeriods(new Date(today.getFullYear(), today.getMonth() - 1, 1), new Date(today.getFullYear(), today.getMonth(), 0), new Date(today.getFullYear(), today.getMonth(), 1), today);
    }

    // 1 つの項目の表示を作る (期間 A の値・期間 B の値・差)。
    // higherIsBetter は到達率のように大きいほうが良い項目。差の色を、良くなったら緑、悪くなったら赤にする
    function compareCell(aValue, bValue, unit, higherIsBetter) {
        const show = (v) => (v === null || v === undefined) ? '-' : `${escapeHTML(v)}${unit}`;
        let diffHtml = '<span style="color:var(--text-muted);">-</span>';
        if (aValue !== null && aValue !== undefined && bValue !== null && bValue !== undefined) {
            const diff = Math.round((Number(bValue) - Number(aValue)) * 100) / 100;
            const isBetter = higherIsBetter ? diff > 0 : diff < 0;
            const color = diff === 0 ? 'var(--text-muted)' : (isBetter ? 'var(--text-emerald)' : 'var(--text-red)');
            diffHtml = `<span class="compare-diff" style="color:${color}; font-weight:700;">${diff > 0 ? '+' : ''}${diff}${unit}</span>`;
        }
        return `<td style="padding:6px 8px; white-space:nowrap;">${show(aValue)} → ${show(bValue)}<br>${diffHtml}</td>`;
    }

    // サーバーへ問い合わせて、結果の表を作る
    async function runPeriodComparison() {
        const summaryEl = document.getElementById('compare-summary');
        const resultEl = document.getElementById('compare-result');
        const query = new URLSearchParams({
            fromA: document.getElementById('compare-from-a').value,
            toA: document.getElementById('compare-to-a').value,
            fromB: document.getElementById('compare-from-b').value,
            toB: document.getElementById('compare-to-b').value
        });
        resultEl.innerHTML = '<div style="color:var(--text-muted); padding:12px;">集計しています...</div>';
        summaryEl.textContent = '';
        try {
            const res = await fetch(`/api/reports/compare?${query}`);
            if (res.status === 400) {
                resultEl.innerHTML = '<div style="color:var(--text-red); padding:12px;">期間の指定を確認してください（開始日は終了日より前にしてください）。</div>';
                return;
            }
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            const data = await res.json();
            const devicesInResult = Array.isArray(data.devices) ? data.devices : [];
            const skipped = (data.periodA.skipped || 0) + (data.periodB.skipped || 0);
            summaryEl.textContent = `期間 A: 監視記録 ${data.periodA.sessions} 件 / 期間 B: 監視記録 ${data.periodB.sessions} 件` + (skipped > 0 ? `（統計がなく集計できなかった記録が ${skipped} 件あります）` : '');
            if (devicesInResult.length === 0) {
                resultEl.innerHTML = '<div style="color:var(--text-muted); padding:12px;">この期間の記録はありません。</div>';
                return;
            }
            const rows = devicesInResult.map(d => {
                const a = d.a || {};
                const b = d.b || {};
                return `<tr style="border-top:1px solid var(--glass-border);">
                    <td style="padding:6px 8px;"><strong>${escapeHTML(d.name)}</strong><br><span style="font-size:0.8rem; color:var(--text-muted);">${escapeHTML(d.ip)}</span></td>
                    ${compareCell(a.reachRate, b.reachRate, ' %', true)}
                    ${compareCell(a.avgLat, b.avgLat, ' ms', false)}
                    ${compareCell(a.avgJitter, b.avgJitter, ' ms', false)}
                    ${compareCell(a.maxOutageSec, b.maxOutageSec, ' 秒', false)}
                    ${compareCell(a.outage600ms, b.outage600ms, ' 回', false)}
                </tr>`;
            }).join('');
            resultEl.innerHTML = `<table style="width:100%; border-collapse:collapse; font-size:0.82rem;">
                <thead><tr style="text-align:left; color:var(--text-muted);">
                    <th style="padding:6px 8px;">機器</th>
                    <th style="padding:6px 8px;" title="応答があった割合">到達率</th>
                    <th style="padding:6px 8px;" title="応答にかかった時間の平均">平均遅延</th>
                    <th style="padding:6px 8px;" title="応答時間のばらつき">ジッター</th>
                    <th style="padding:6px 8px;" title="いちばん長く途切れた時間">最大瞬断</th>
                    <th style="padding:6px 8px;" title="0.6 秒以上途切れた回数">瞬断回数</th>
                </tr></thead>
                <tbody>${rows}</tbody>
            </table>`;
        } catch (err) {
            console.error('Failed to compare periods:', err);
            resultEl.innerHTML = '<div style="color:var(--text-red); padding:12px;">集計に失敗しました。もう一度お試しください。</div>';
        }
    }

    // 画面を閉じる。閉じる動きが終わってから非表示にする (監査ログの画面と同じ作り)
    function closeCompareModal() {
        compareModal.classList.remove('active');
        setTimeout(() => { compareModal.style.display = 'none'; }, 250);
    }

    if (compareModal) {
        // 開いたら、よく使う「先週と今週」ですぐ比べる。入力済みの期間があれば残す
        document.getElementById('btn-open-compare-modal').addEventListener('click', () => {
            compareModal.style.display = 'flex';
            setTimeout(() => compareModal.classList.add('active'), 10);
            if (!document.getElementById('compare-from-a').value) setCompareLastWeek();
            runPeriodComparison();
        });
        // 期間のボタンは、日付を入れてそのまま比べる
        document.getElementById('compare-preset-week').addEventListener('click', () => { setCompareLastWeek(); runPeriodComparison(); });
        document.getElementById('compare-preset-month').addEventListener('click', () => { setCompareLastMonth(); runPeriodComparison(); });
        document.getElementById('compare-run-btn').addEventListener('click', runPeriodComparison);
        document.getElementById('close-compare-modal-btn').addEventListener('click', closeCompareModal);
        document.getElementById('close-compare-modal-footer-btn').addEventListener('click', closeCompareModal);
        // 画面の外側 (暗い部分) を押したら閉じる。中身を押したときは閉じない
        compareModal.addEventListener('click', (e) => {
            if (e.target === compareModal) closeCompareModal();
        });
    }

    // OBR の無線履歴モーダル (電波の強さ・通信速度のグラフと、切断などの出来事の一覧)
    const obrHistoryModal = document.getElementById('obr-history-modal');
    const obrHistoryTitle = document.getElementById('obr-history-title');
    const obrHistorySummary = document.getElementById('obr-history-summary');
    const obrHistoryMessage = document.getElementById('obr-history-message');
    const obrHistoryContent = document.getElementById('obr-history-content');
    const obrHistoryBand = document.getElementById('obr-history-band');   // 周波数帯の行 (describeObrBands)
    const obrHistoryEvents = document.getElementById('obr-history-events');
    const obrHistoryRefreshBtn = document.getElementById('obr-history-refresh-btn');
    let obrHistoryIp = null;
    let obrHistoryLoadId = 0;   // 古い読み込みの結果で、新しい表示を上書きしないための番号
    let obrHistoryCloseTimer = null;   // 閉じる動きの途中で開き直したときに、閉じる処理を取り消すために覚えておく
    let obrSignalChart = null;
    let obrRateChart = null;

    // OBR の無線履歴のグラフを片付ける。残すと同じ場所に作り直すときにエラーになるため。
    function destroyObrHistoryCharts() {
        if (obrSignalChart) { obrSignalChart.destroy(); obrSignalChart = null; }
        if (obrRateChart) { obrRateChart.destroy(); obrRateChart = null; }
    }

    // 記録の時刻の文字を、比較や計算に使える数値に変える。
    function parseObrTime(text) {
        return new Date(String(text).replace(' ', 'T')).getTime();
    }

    // 秒数を「1時間2分3秒」の形にする。
    function formatObrDuration(totalSeconds) {
        const hours = Math.floor(totalSeconds / 3600);
        const minutes = Math.floor((totalSeconds % 3600) / 60);
        const seconds = totalSeconds % 60;
        if (hours > 0) return `${hours}時間${minutes}分${seconds}秒`;
        if (minutes > 0) return `${minutes}分${seconds}秒`;
        return `${seconds}秒`;
    }

    // 出来事 1 件を、一覧に出す名前・色・説明にする
    function describeObrEvent(ev) {
        const duration = (ev.durationSec !== null && ev.durationSec !== undefined)
            ? `${ev.ongoing ? '継続中 ' : ''}${formatObrDuration(ev.durationSec)}` : '';
        const signal = (ev.signalDbm !== null && ev.signalDbm !== undefined) ? `${ev.signalDbm} dBm` : '';
        switch (ev.type) {
            case 'disconnected': return { label: '📵 切断', color: '#f87171', detail: duration };
            case 'recovered': return { label: '✅ 復旧', color: '#10b981', detail: [ev.ssid, ev.bssid, ev.band, signal, ev.txBitrate].filter(Boolean).join(' / ') };
            case 'roamed': {
                // 周波数帯は、切り替えで変わったときだけ「2.4GHz → 5GHz」のように前後を出す。
                // 前後のどちらかが読めないときは「不明」と書き、両方とも読めないときは出さない
                let band = ev.toBand || '';
                if ((ev.fromBand || '') !== (ev.toBand || '')) band = `${ev.fromBand || '不明'} → ${ev.toBand || '不明'}`;
                return { label: '🔀 AP切り替え', color: '#60a5fa', detail: [`${ev.fromBssid} → ${ev.toBssid}`, band, signal].filter(Boolean).join(' / ') };
            }
            case 'loginFailed': return { label: '🔒 ログイン失敗', color: '#f59e0b', detail: duration };
            default: return { label: '❓ 確認できず', color: '#94a3b8', detail: `管理画面に接続できません${duration ? `（${duration}）` : ''}` };
        }
    }

    // 【OBR がどの周波数帯でつながっていたかを、1 行の文にする】
    // 目的: 無線履歴の画面の上に、最後の接続の周波数帯と、記録全体での内訳を出す。
    // 入力: view = /api/obr/history の結果 (bands = 周波数帯ごとの接続中の記録の件数、lastBand / lastChannel = 最後の接続のもの)
    // 結果: 例「周波数帯: 最後の接続は 5GHz（チャンネル: 36 (5GHz) 40MHz） / 接続中の記録の内訳: 5GHz 71%・2.4GHz 29%」
    // 「今は」ではなく「最後の接続は」と書く理由: 今は切断中かもしれず、記録も最大で約 10 秒遅れるため。
    // 割合の端の扱い: 少しでも記録があれば「0%」にせず「1%未満」、ほかの周波数帯が少しでもあれば「100%」にせず「99%以上」と書く
    //   (丸めた数字だけだと、短い切り替わりが無かったように見えるため)
    // 変更するときの注意: 画面には textContent で入れるので、escapeHTML は要らない。innerHTML に変えるなら必ず通すこと
    function describeObrBands(view) {
        const bands = Array.isArray(view.bands) ? view.bands : [];
        const total = bands.reduce((sum, b) => sum + b.count, 0);
        if (total === 0) return '周波数帯: 接続中の記録がまだありません';
        const share = (count) => {
            if (count === total) return '100%';
            const percent = Math.round(count * 100 / total);
            if (percent < 1) return '1%未満';
            return percent > 99 ? '99%以上' : `${percent}%`;
        };
        const channel = view.lastChannel ? `（チャンネル: ${view.lastChannel}）` : '';
        const breakdown = bands.map((b) => `${b.band || '不明'} ${share(b.count)}`).join('・');
        return `周波数帯: 最後の接続は ${view.lastBand || '不明'}${channel} / 接続中の記録の内訳: ${breakdown}`;
    }

    // 2 つのグラフで共通の設定。横軸は実際の時刻にして、記録のない時間が詰まって見えないようにする
    function createObrHistoryChart(canvasId, datasets, firstMs, lastMs, spanMs, yOptions) {
        const { textColor, gridColor } = getChartThemeColors();
        const pad = (n) => String(n).padStart(2, '0');
        const formatTick = (ms) => {
            const dt = new Date(ms);
            const clock = `${dt.getHours()}:${pad(dt.getMinutes())}`;
            return spanMs >= 86400000 ? `${dt.getMonth() + 1}/${dt.getDate()} ${clock}` : `${clock}:${pad(dt.getSeconds())}`;
        };
        return new Chart(document.getElementById(canvasId).getContext('2d'), {
            type: 'line',
            data: { datasets },
            options: {
                responsive: true,
                maintainAspectRatio: false,
                animation: false,
                interaction: { mode: 'index', intersect: false },
                plugins: {
                    legend: { labels: { color: textColor, boxHeight: 2 } },
                    tooltip: {
                        filter: (item) => item.datasetIndex === 0,
                        callbacks: {
                            title: (items) => items.length ? formatTick(items[0].parsed.x) : '',
                            // その時刻につながっていた周波数帯。読めなかった点では行を出さない
                            afterLabel: (item) => (item.raw && item.raw.band) ? `周波数帯: ${item.raw.band}` : undefined
                        }
                    }
                },
                scales: {
                    x: {
                        type: 'linear',
                        min: spanMs > 0 ? firstMs : undefined,
                        max: spanMs > 0 ? lastMs : undefined,
                        ticks: { color: textColor, maxTicksLimit: 8, callback: (value) => formatTick(value) },
                        grid: { color: gridColor }
                    },
                    y: Object.assign({ ticks: { color: textColor }, grid: { color: gridColor } }, yOptions)
                }
            }
        });
    }

    // OBR の無線履歴の集計とグラフを描く。記録がないときは案内を出す。
    function renderObrHistory(view) {
        destroyObrHistoryCharts();
        if (!view.rowCount) {
            obrHistoryContent.style.display = 'none';
            obrHistorySummary.textContent = '';
            obrHistoryMessage.style.display = 'block';
            obrHistoryMessage.textContent = view.loggingEnabled === false
                ? 'ログ記録（CSV）が OFF のため履歴がありません。'
                : 'まだ履歴がありません。OBR の確認結果が記録されるまで 20 秒ほどお待ちください（パスワードが未設定の間は記録されません）。';
            return;
        }
        obrHistoryMessage.style.display = 'none';
        obrHistoryContent.style.display = 'block';

        if (obrHistoryBand) obrHistoryBand.textContent = describeObrBands(view);

        const points = view.points.map((p) => ({ x: parseObrTime(p.t), signal: p.signal, rate: p.rate, band: p.band }));
        const firstMs = points[0].x;
        const lastMs = points[points.length - 1].x;
        const spanMs = lastMs - firstMs;
        // 監視の一時停止などで記録がない時間は、線をつながず途切れさせる
        const gapLimitMs = Math.max(60000, 3 * spanMs / points.length);
        const toSeries = (key) => {
            const series = [];
            points.forEach((p, i) => {
                if (i > 0 && p.x - points[i - 1].x > gapLimitMs) series.push({ x: p.x - 1, y: null });
                series.push({ x: p.x, y: p[key], band: p.band });   // band はマウスを乗せたときの説明に使う
            });
            return series;
        };
        const signalSeries = toSeries('signal');
        const lineStyle = { tension: 0, borderWidth: 1.5, pointRadius: points.length <= 60 ? 2 : 0 };
        const guideLine = (label, value, color) => ({
            label, data: signalSeries.map((p) => ({ x: p.x, y: value })),
            borderColor: color, borderWidth: 1, borderDash: [5, 4], pointRadius: 0
        });
        obrSignalChart = createObrHistoryChart('obr-signal-chart', [
            Object.assign({ label: '電波の強さ (dBm)', data: signalSeries, borderColor: '#3b82f6' }, lineStyle),
            guideLine('-67 dBm（やや弱い）', -67, '#f59e0b'),
            guideLine('-75 dBm（弱い）', -75, '#f87171')
        ], firstMs, lastMs, spanMs, { suggestedMin: -90, suggestedMax: -40 });
        obrRateChart = createObrHistoryChart('obr-rate-chart', [
            Object.assign({ label: '通信速度 (Mbit/s・接続の上限の速さ)', data: toSeries('rate'), borderColor: '#10b981' }, lineStyle)
        ], firstMs, lastMs, spanMs, { beginAtZero: true });

        const summary = [`${view.firstAt} 〜 ${view.lastAt}（${view.rowCount.toLocaleString()} 件の記録）`];
        if (view.thinned) summary.push('グラフは区間内の最小値に間引いて表示しています');
        if (view.olderDiscarded) summary.push('古い記録は容量の上限を超えたため削除されています');
        obrHistorySummary.textContent = summary.join(' / ');

        const events = view.events.slice().reverse();
        if (events.length === 0) {
            obrHistoryEvents.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:12px;">切断などの出来事はありません。</div>';
        } else {
            const omitted = view.eventsTotal - events.length;
            obrHistoryEvents.innerHTML = events.map((ev) => {
                const info = describeObrEvent(ev);
                return `
                    <div class="audit-entry">
                        <span style="color:var(--text-muted); font-size:0.8rem; white-space:nowrap;">${escapeHTML(ev.time)}</span>
                        <span style="font-weight:700; color:${themeTextColor(info.color)}; font-size:0.8rem; white-space:nowrap;">${escapeHTML(info.label)}</span>
                        <span style="color:var(--text-main); font-size:0.8rem; flex:1; min-width:0; overflow-wrap:anywhere;">${escapeHTML(info.detail)}</span>
                    </div>
                `;
            }).join('') + (omitted > 0 ? `<div style="color:var(--text-muted); text-align:center; padding:8px; font-size:0.8rem;">古い出来事 ${omitted.toLocaleString()} 件は省略しています</div>` : '');
        }
    }

    // OBR の無線履歴を読む。古い要求の結果で上書きしないよう、番号 (obrHistoryLoadId) で新しい要求だけを反映する。
    async function loadObrHistory() {
        const loadId = ++obrHistoryLoadId;
        if (obrHistoryRefreshBtn) obrHistoryRefreshBtn.disabled = true;
        try {
            const res = await fetch(`/api/obr/history?ip=${encodeURIComponent(obrHistoryIp)}`);
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            const view = await res.json();
            if (loadId === obrHistoryLoadId) renderObrHistory(view);
        } catch (err) {
            if (loadId === obrHistoryLoadId) {
                destroyObrHistoryCharts();
                obrHistoryContent.style.display = 'none';
                obrHistorySummary.textContent = '';
                obrHistoryMessage.style.display = 'block';
                obrHistoryMessage.textContent = '履歴の取得に失敗しました。もう一度「更新」を押してください。';
            }
        } finally {
            if (loadId === obrHistoryLoadId && obrHistoryRefreshBtn) obrHistoryRefreshBtn.disabled = false;
        }
    }

    // OBR の無線履歴の画面を開く。
    function openObrHistoryModal(ip, name) {
        if (!obrHistoryModal) return;
        clearTimeout(obrHistoryCloseTimer);
        obrHistoryIp = ip;
        obrHistoryTitle.textContent = `無線履歴: ${name} (${ip})`;
        destroyObrHistoryCharts();
        obrHistorySummary.textContent = '';
        obrHistoryContent.style.display = 'none';
        obrHistoryMessage.style.display = 'block';
        obrHistoryMessage.textContent = '履歴を読み込み中...';
        obrHistoryModal.style.display = 'flex';
        setTimeout(() => obrHistoryModal.classList.add('active'), 10);
        loadObrHistory();
    }

    // OBR の無線履歴の画面を閉じる。番号を進めて、読み込み中の結果が後から描かれないようにする。
    function closeObrHistoryModal() {
        if (!obrHistoryModal) return;
        obrHistoryLoadId++;
        obrHistoryModal.classList.remove('active');
        clearTimeout(obrHistoryCloseTimer);
        // 消えるアニメーションが終わるのを待ってから隠し、グラフも片付ける
        obrHistoryCloseTimer = setTimeout(() => {
            obrHistoryModal.style.display = 'none';
            destroyObrHistoryCharts();
        }, 250);
    }

    if (obrHistoryRefreshBtn) obrHistoryRefreshBtn.addEventListener('click', loadObrHistory);
    document.getElementById('close-obr-history-btn')?.addEventListener('click', closeObrHistoryModal);
    document.getElementById('close-obr-history-footer-btn')?.addEventListener('click', closeObrHistoryModal);
    if (obrHistoryModal) {
        // 画面の外側 (暗い部分) を押したら閉じる。中身を押したときは閉じない
        obrHistoryModal.addEventListener('click', (e) => {
            if (e.target === obrHistoryModal) closeObrHistoryModal();
        });
    }

    // 4. Syslog / Trap Stream Management
    const syslogContainer = document.getElementById('syslog-stream-container');
    const syslogSeverityFilter = document.getElementById('syslog-severity-filter');
    const syslogSearchInput = document.getElementById('syslog-search-input');
    const syslogClearBtn = document.getElementById('syslog-clear-btn');
    let cachedSyslogs = [];

    // 受信した Syslog と Trap を、重要度と検索語で絞り込んで描く。
    function renderSyslogStream() {
        if (!syslogContainer) return;
        const sevFilter = syslogSeverityFilter ? syslogSeverityFilter.value : 'ALL';
        const q = syslogSearchInput ? syslogSearchInput.value.trim().toLowerCase() : '';

        const filtered = cachedSyslogs.filter(log => {
            if (sevFilter !== 'ALL' && log.Severity !== sevFilter) return false;
            if (q) {
                const combined = `${log.Timestamp} ${log.SourceIP} ${log.Severity} ${log.Kind || ''} ${log.Message}`.toLowerCase();
                if (!combined.includes(q)) return false;
            }
            return true;
        });

        if (filtered.length === 0) {
            syslogContainer.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:40px;">一致する Syslog メッセージはありません。</div>';
            return;
        }

        syslogContainer.innerHTML = filtered.map(log => {
            const sevClass = (log.Severity || 'info').toLowerCase();
            return `
                <div class="syslog-line">
                    <span style="color:var(--text-muted); font-size:0.8rem; white-space:nowrap;">${escapeHTML(log.Timestamp)}</span>
                    <span class="syslog-tag ${sevClass}">${escapeHTML(log.Severity || 'INFO')}</span>
                    ${log.Kind === 'Trap' ? '<span class="syslog-tag" style="background:rgba(139,92,246,0.2); color:var(--text-violet);">Trap</span>' : ''}
                    <span style="color:var(--primary); font-weight:600; font-size:0.8rem; min-width:95px;">${escapeHTML(log.SourceIP)}</span>
                    <span style="color:var(--text-main); font-size:0.82rem; flex:1;">${escapeHTML(log.Message)}</span>
                </div>
            `;
        }).join('');
    }

    // 受信した Syslog と Trap をサーバーから読む。
    async function fetchSyslogLogs() {
        try {
            const res = await fetch('/api/syslog');
            if (res.ok) {
                const data = await res.json();
                cachedSyslogs = data.logs || [];
                renderSyslogStream();
                // 実際に受信しているポートを表示する (指定ポートが使えず 1514 に切り替わった場合も分かるように)
                const listenStatusEl = document.getElementById('syslog-listen-status');
                if (listenStatusEl) {
                    if (data.enabled === false) {
                        listenStatusEl.textContent = '受信状態: 停止中 (設定で Syslog 受信が無効です)';
                        listenStatusEl.style.color = 'var(--text-muted)';
                    } else if (data.listenError) {
                        listenStatusEl.textContent = '⚠ 受信状態: ' + data.listenError;
                        listenStatusEl.style.color = 'var(--text-amber-strong)';
                    } else if (data.trapListenError) {
                        listenStatusEl.textContent = '⚠ 受信状態: ' + data.trapListenError;
                        listenStatusEl.style.color = 'var(--text-amber-strong)';
                    } else if (data.listenPort) {
                        listenStatusEl.textContent = `受信状態: Syslog は UDP ${data.listenPort} 番、SNMP Trap は UDP ${data.trapListenPort || '-'} 番で受信中`;
                        listenStatusEl.style.color = 'var(--text-emerald)';
                    }
                    // 登録済みの機器からのものだけを受け付けるので、届かないときの原因が分かるよう無視した数を出す
                    if (data.enabled !== false && data.rejectedCount > 0) {
                        listenStatusEl.textContent += ` / 未登録の機器から ${data.rejectedCount} 件を無視（最後: ${data.rejectedLastIp}）`;
                    }
                }
            }
        } catch (err) {}
    }

    if (syslogSeverityFilter) syslogSeverityFilter.addEventListener('change', renderSyslogStream);
    if (syslogSearchInput) syslogSearchInput.addEventListener('input', renderSyslogStream);
    if (syslogClearBtn) {
        // Syslog の表示の消去: 確認のあとサーバーの記録も消して、画面を空にする
        syslogClearBtn.addEventListener('click', async () => {
            if (confirm('受信した Syslog バッファを消去しますか？')) {
                await fetch('/api/syslog/clear', { method: 'POST' });
                cachedSyslogs = [];
                renderSyslogStream();
                showToast('info', 'Syslog', 'Syslog ログを消去しました');
            }
        });
    }
    // Poll syslog every 3s when syslog tab is active (ID stored for future clearInterval)
    const syslogPollInterval = setInterval(() => {
        if (viewSyslog && viewSyslog.classList.contains('active')) {
            fetchSyslogLogs();
        }
    }, 3000);

    // 6. Configuration Backup & Diff
    const btnRunConfigBackup = document.getElementById('btn-run-config-backup');
    const configBackupFileList = document.getElementById('config-backup-file-list');
    const configPreviewBox = document.getElementById('config-preview-box');
    const btnDiffConfigs = document.getElementById('btn-diff-configs');
    let selectedBackupFiles = [];

    // 機器のコンフィグの控えの一覧を読む。
    async function loadConfigBackupList(ip) {
        if (!configBackupFileList) return;
        configBackupFileList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:10px;">バックアップ一覧を読み込み中...</div>';
        selectedBackupFiles = [];
        try {
            const res = await fetch('/api/config-backup/list');
            if (res.ok) {
                const data = await res.json();
                const devBackups = (data.backups || []).filter(b => !ip || b.ip === ip);
                if (devBackups.length > 0) {
                    configBackupFileList.innerHTML = devBackups.map(b => `
                        <label style="display:flex; align-items:center; gap:8px; padding:6px 8px; border-radius:6px; background:var(--lift-03); cursor:pointer;">
                            <input type="checkbox" class="backup-checkbox" value="${escapeHTML(b.filename)}">
                            <div style="flex:1; overflow:hidden;" class="backup-item-click" data-file="${escapeHTML(b.filename)}">
                                <div style="font-weight:600; font-size:0.8rem; text-overflow:ellipsis; overflow:hidden; white-space:nowrap;">${escapeHTML(b.filename)}</div>
                                <div style="font-size:0.78rem; color:var(--text-muted);">${escapeHTML(b.timestamp)} (${escapeHTML(b.size)})</div>
                            </div>
                        </label>
                    `).join('');

                    // Click to preview
                    configBackupFileList.querySelectorAll('.backup-item-click').forEach(item => {
                        // 控えの中身の表示: 専用の読み出しの API が無いので、比較の API の file1 の列から中身を組み立てる
                        item.addEventListener('click', async () => {
                            const fn = item.getAttribute('data-file');
                            if (configPreviewBox) {
                                configPreviewBox.textContent = `読み込み中: ${fn}...`;
                                try {
                                    const diffRes = await fetch(`/api/config-backup/diff?f1=${encodeURIComponent(fn)}&f2=${encodeURIComponent(fn)}`);
                                    if (diffRes.ok) {
                                        const diffData = await diffRes.json();
                                        configPreviewBox.textContent = (diffData.diff || []).map(d => d.file1).join('\n');
                                    }
                                } catch (e) {
                                    configPreviewBox.textContent = '読み込みに失敗しました。';
                                }
                            }
                        });
                    });
                } else {
                    configBackupFileList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:10px;">バックアップ履歴がありません。</div>';
                }
            }
        } catch (err) {
            configBackupFileList.innerHTML = '<div style="color:var(--error); text-align:center; padding:10px;">取得エラー</div>';
        }
    }

    if (btnRunConfigBackup) {
        // この機器の情報の控えを作り、一覧を読み直す
        btnRunConfigBackup.addEventListener('click', async () => {
            if (!currentSnmpIp) return;
            btnRunConfigBackup.disabled = true;
            btnRunConfigBackup.textContent = '取得中...';
            try {
                const res = await fetch('/api/config-backup/run', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ ip: currentSnmpIp })
                });
                const data = await res.json();
                if (res.ok && data.status === 'success') {
                    showToast('success', 'コンフィグバックアップ', `スナップショットを作成しました (${data.filename})`);
                    await loadConfigBackupList(currentSnmpIp);
                } else {
                    showToast('error', 'コンフィグバックアップ', 'バックアップ取得に失敗しました。');
                }
            } catch (err) {
                showToast('error', 'コンフィグバックアップ', '通信エラーが発生しました。');
            } finally {
                btnRunConfigBackup.disabled = false;
                btnRunConfigBackup.textContent = '➕ バックアップ即時取得';
            }
        });
    }

    if (btnDiffConfigs) {
        // チェックした 2 つの控えを /api/config-backup/diff で比べて、違う行を色分けして表示する
        btnDiffConfigs.addEventListener('click', async () => {
            const checked = Array.from(configBackupFileList.querySelectorAll('.backup-checkbox:checked')).map(cb => cb.value);
            if (checked.length !== 2) {
                alert('差分比較を行うには、バックアップ一覧からチェックボックスで「2世代」選択してください。');
                return;
            }
            if (configPreviewBox) {
                configPreviewBox.innerHTML = '<div style="color:var(--text-muted); padding:10px;">差分を計算中...</div>';
                try {
                    const res = await fetch(`/api/config-backup/diff?f1=${encodeURIComponent(checked[0])}&f2=${encodeURIComponent(checked[1])}`);
                    if (res.ok) {
                        const data = await res.json();
                        if (data.diff) {
                            configPreviewBox.innerHTML = `
                                <div style="display:grid; grid-template-columns:35px 1fr 1fr; gap:8px; font-weight:700; border-bottom:2px solid var(--glass-border); padding-bottom:4px; margin-bottom:4px; font-size:0.82rem;">
                                    <span>行</span>
                                    <span>${escapeHTML(checked[0])}</span>
                                    <span>${escapeHTML(checked[1])}</span>
                                </div>
                                ${data.diff.map(d => `
                                    <div class="diff-row ${d.changed ? 'changed' : ''}">
                                        <span class="line-num">${d.line}</span>
                                        <span style="word-break:break-all; ${d.changed ? 'color:var(--text-orange-soft);' : ''}">${escapeHTML(d.file1 || '')}</span>
                                        <span style="word-break:break-all; ${d.changed ? 'color:var(--text-lime);' : ''}">${escapeHTML(d.file2 || '')}</span>
                                    </div>
                                `).join('')}
                            `;
                        }
                    }
                } catch (e) {
                    configPreviewBox.textContent = '差分の取得に失敗しました。';
                }
            }
        });
    }

    // 6. Update SNMP Modal Opening with Web URL, Backup, and Remote Control (Milestone 2)
    const originalOpenSnmpDetailsModal = openSnmpDetailsModal;
    openSnmpDetailsModal = async function(device) {
        if (typeof device === 'string') {
            const found = devices.find(d => d.ip === device);
            device = found || { ip: device, name: device };
        }
        if (originalOpenSnmpDetailsModal) await originalOpenSnmpDetailsModal(device);

        // SNMP の取得には時間がかかるので、待っている間に別の機器へ切り替えたり閉じたりしたら、ここで止める
        // (止めないと、開いている機器の画面に前の機器の URL や操作先が表示されてしまう)
        if (currentSnmpIp !== device.ip) return;
        
        const webEl = document.getElementById('snmp-webUrl');
        if (webEl) webEl.innerHTML = safeLinkUrl(device.webUrl) ? `<a href="${escapeHTML(safeLinkUrl(device.webUrl))}" target="_blank" rel="noopener noreferrer" style="color:var(--primary); text-decoration:underline;">${escapeHTML(device.webUrl)}</a>` : '—';

        // Load backup list
        loadConfigBackupList(device.ip);

        // Milestone 2: Setup Remote Tab for Device
        setupRemoteTabForDevice(device);

        // Milestone 2: Setup Device Logs Tab for Device
        setupDeviceLogTabForDevice(device);
    };
    window.openSnmpDetailsModal = openSnmpDetailsModal;

    // =========================================================================
    // 8. Milestone 2: Remote Device Management & Execution Logic
    // =========================================================================
    const btnRemoteReboot = document.getElementById('btn-remote-reboot');
    const remoteCmdSelect = document.getElementById('remote-cmd-select');
    const btnRemoteExecCmd = document.getElementById('btn-remote-exec-cmd');
    const remoteCustomCmdInput = document.getElementById('remote-custom-cmd-input');
    const btnRemoteRunCustom = document.getElementById('btn-remote-run-custom');
    const remoteConsoleOutput = document.getElementById('remote-console-output');
    const btnRemoteClearConsole = document.getElementById('btn-remote-clear-console');
    const btnRemoteCopyConsole = document.getElementById('btn-remote-copy-console');
    const remoteExecStatusDot = document.getElementById('remote-exec-status-dot');
    const btnGotoDeviceEdit = document.getElementById('btn-goto-device-edit');

    // Double-Confirmation Modal Elements
    const remoteConfirmModal = document.getElementById('remote-confirm-modal');
    const remoteConfirmDeviceName = document.getElementById('remote-confirm-device-name');
    const remoteConfirmDeviceIp = document.getElementById('remote-confirm-device-ip');
    const remoteConfirmActionText = document.getElementById('remote-confirm-action-text');
    const btnRemoteConfirmCancel = document.getElementById('btn-remote-confirm-cancel');
    const btnRemoteConfirmExecute = document.getElementById('btn-remote-confirm-execute');
    const closeRemoteConfirmBtn = document.getElementById('close-remote-confirm-btn');
    const confirmSafetyCheckbox = document.getElementById('confirm-safety-checkbox');

    let pendingRemoteExecution = null;

    // 機器を操作する前の二重確認の画面を開く。確定すると executionFn を実行する。
    // 画面の要素がないときは confirm で確認する (確認なしで実行しないため)。
    function openRemoteConfirmModal(device, actionText, executionFn) {
        if (!remoteConfirmModal) {
            if (confirm(`【二重確認】対象: ${device.name || device.ip} (${device.ip})\n実行内容: ${actionText}\n実行しますか？`)) {
                executionFn();
            }
            return;
        }
        if (remoteConfirmDeviceName) remoteConfirmDeviceName.textContent = device.name || device.ip;
        if (remoteConfirmDeviceIp) remoteConfirmDeviceIp.textContent = device.ip;
        if (remoteConfirmActionText) remoteConfirmActionText.textContent = actionText;
        // 毎回ユーザー自身にチェックしてもらう (誤クリックでの再起動を防ぐ)
        if (confirmSafetyCheckbox) {
            confirmSafetyCheckbox.checked = false;
        }
        if (btnRemoteConfirmExecute) {
            btnRemoteConfirmExecute.disabled = !!confirmSafetyCheckbox;
            btnRemoteConfirmExecute.style.opacity = confirmSafetyCheckbox ? '0.5' : '1';
            btnRemoteConfirmExecute.style.cursor = confirmSafetyCheckbox ? 'not-allowed' : 'pointer';
        }

        pendingRemoteExecution = executionFn;
        remoteConfirmModal.style.display = 'flex';
        remoteConfirmModal.classList.add('active');
    }

    // 二重確認の画面を閉じて、待っている操作を取り消す。
    function closeRemoteConfirmModal() {
        if (remoteConfirmModal) {
            remoteConfirmModal.style.display = 'none';
            remoteConfirmModal.classList.remove('active');
        }
        pendingRemoteExecution = null;
    }

    if (btnRemoteConfirmCancel) {
        // リモート実行の確認画面の「キャンセル」。何も実行せず閉じる
        btnRemoteConfirmCancel.addEventListener('click', (e) => {
            e.preventDefault();
            closeRemoteConfirmModal();
        });
    }
    if (closeRemoteConfirmBtn) {
        // リモート実行の確認画面の「×」。何も実行せず閉じる
        closeRemoteConfirmBtn.addEventListener('click', (e) => {
            e.preventDefault();
            closeRemoteConfirmModal();
        });
    }
    if (remoteConfirmModal) {
        // 画面の外側 (暗い部分) を押したら閉じる。何も実行しない
        remoteConfirmModal.addEventListener('click', (e) => {
            if (e.target === remoteConfirmModal) {
                closeRemoteConfirmModal();
            }
        });
    }
    if (confirmSafetyCheckbox) {
        // 確認のチェックを付けたときだけ、実行ボタンを押せるようにする
        confirmSafetyCheckbox.addEventListener('change', () => {
            const isChecked = confirmSafetyCheckbox.checked;
            if (btnRemoteConfirmExecute) {
                btnRemoteConfirmExecute.disabled = !isChecked;
                btnRemoteConfirmExecute.style.opacity = isChecked ? '1' : '0.5';
                btnRemoteConfirmExecute.style.cursor = isChecked ? 'pointer' : 'not-allowed';
            }
        });
    }
    if (btnRemoteConfirmExecute) {
        // リモート実行の確認画面の「実行」: 預かっていた実行の処理を、画面を閉じてから動かす
        // チェックの確認をここでもしているのは、ボタンの無効の状態だけに頼らないため
        btnRemoteConfirmExecute.addEventListener('click', (e) => {
            e.preventDefault();
            if (confirmSafetyCheckbox && !confirmSafetyCheckbox.checked) {
                return;
            }
            if (pendingRemoteExecution) {
                const fn = pendingRemoteExecution;
                closeRemoteConfirmModal();
                fn();
            }
        });
    }

    // Clear and Copy Console buttons
    if (btnRemoteClearConsole) {
        // 実行結果の表示を消す
        btnRemoteClearConsole.addEventListener('click', () => {
            if (remoteConsoleOutput) {
                remoteConsoleOutput.textContent = 'ログをクリアしました。待機中...';
            }
        });
    }
    if (btnRemoteCopyConsole) {
        // 実行結果をクリップボードへコピーする
        btnRemoteCopyConsole.addEventListener('click', () => {
            if (remoteConsoleOutput && navigator.clipboard) {
                navigator.clipboard.writeText(remoteConsoleOutput.textContent);
                showToast('info', 'コピー完了', 'コンソールログをクリップボードにコピーしました');
            }
        });
    }

    // Go to device edit from disabled banner
    if (btnGotoDeviceEdit) {
        // 機器の編集への移動: 詳細画面を閉じて管理の画面へ移り、この機器の編集フォームを開く
        btnGotoDeviceEdit.addEventListener('click', () => {
            const targetIp = currentSnmpIp;
            closeSnmpModal();
            const manageNavBtn = document.querySelector('[data-view="view-manage"]');
            if (manageNavBtn) manageNavBtn.click();
            // 管理の画面への切り替えを少し待ってからフォームを開く
            setTimeout(() => {
                if (targetIp) {
                    const dev = devices.find(d => d.ip === targetIp);
                    if (dev && typeof openDeviceModal === 'function') {
                        openDeviceModal(dev);
                    } else {
                        const editBtn = document.querySelector(`.edit-dev-btn[data-ip="${targetIp}"]`);
                        if (editBtn) editBtn.click();
                    }
                }
            }, 100);
        });
    }

    // Execute Remote Command API Caller
    async function executeRemoteActionApi(device, params) {
        const nowStr = new Date().toLocaleTimeString();
        const actionDesc = params.action === 'reboot'
            ? '機器の再起動 (Reboot)'
            : (params.customCommand ? `任意コマンド実行: ${params.customCommand}` : `プリセットコマンド実行 (ID: ${params.commandId})`);

        if (remoteExecStatusDot) {
            remoteExecStatusDot.className = 'status-dot';
            remoteExecStatusDot.style.background = '#f59e0b';
        }
        if (btnRemoteReboot) btnRemoteReboot.disabled = true;
        if (btnRemoteExecCmd) btnRemoteExecCmd.disabled = true;
        if (btnRemoteRunCustom) btnRemoteRunCustom.disabled = true;

        if (remoteConsoleOutput) {
            remoteConsoleOutput.textContent += `\n[${nowStr}] 実行中: ${actionDesc} (タイムアウト: 15秒)...\n`;
            remoteConsoleOutput.scrollTop = remoteConsoleOutput.scrollHeight;
        }

        try {
            const payload = {
                ip: device.ip,
                action: params.action,
                commandId: params.commandId || undefined,
                customCommand: params.customCommand || undefined,
                timeoutSec: 15
            };

            const res = await fetch('/api/device/remote-exec', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });
            const data = await res.json();
            const finishTime = data.timestamp || new Date().toLocaleTimeString();

            if (res.ok && data.success) {
                if (remoteExecStatusDot) {
                    remoteExecStatusDot.className = 'status-dot success';
                    remoteExecStatusDot.style.background = '#10b981';
                }
                if (remoteConsoleOutput) {
                    remoteConsoleOutput.textContent += `[${finishTime}] ✅ 実行成功 (${data.executionTimeMs || 0}ms) - 状態: ${data.status} (終了コード: ${data.exitCode})\n`;
                    if (data.stdout && data.stdout.trim()) {
                        remoteConsoleOutput.textContent += `--- [標準出力 (STDOUT)] ---\n${data.stdout.trim()}\n`;
                    }
                    if (data.stderr && data.stderr.trim()) {
                        remoteConsoleOutput.textContent += `--- [標準エラー (STDERR)] ---\n${data.stderr.trim()}\n`;
                    }
                    remoteConsoleOutput.textContent += `------------------------------------------------------\n`;
                    remoteConsoleOutput.scrollTop = remoteConsoleOutput.scrollHeight;
                }
                showToast('success', 'リモート操作完了', `${device.name || device.ip} の操作が完了しました`);
            } else {
                if (remoteExecStatusDot) {
                    remoteExecStatusDot.className = 'status-dot error';
                    remoteExecStatusDot.style.background = '#ef4444';
                }
                if (remoteConsoleOutput) {
                    remoteConsoleOutput.textContent += `[${finishTime}] ❌ 実行失敗 (${data.executionTimeMs || 0}ms) - 状態: ${data.status || 'FAILED'} (終了コード: ${data.exitCode !== undefined ? data.exitCode : -1})\n`;
                    if (data.error || data.message) {
                        remoteConsoleOutput.textContent += `エラー詳細: ${data.error || data.message}\n`;
                    }
                    if (data.stdout && data.stdout.trim()) {
                        remoteConsoleOutput.textContent += `--- [標準出力 (STDOUT)] ---\n${data.stdout.trim()}\n`;
                    }
                    if (data.stderr && data.stderr.trim()) {
                        remoteConsoleOutput.textContent += `--- [標準エラー (STDERR)] ---\n${data.stderr.trim()}\n`;
                    }
                    remoteConsoleOutput.textContent += `------------------------------------------------------\n`;
                    remoteConsoleOutput.scrollTop = remoteConsoleOutput.scrollHeight;
                }
                showToast('error', 'リモート操作失敗', data.error || data.message || 'コマンド実行がエラーを返しました');
            }
        } catch (err) {
            console.error('Remote execution error:', err);
            if (remoteExecStatusDot) {
                remoteExecStatusDot.className = 'status-dot error';
                remoteExecStatusDot.style.background = '#ef4444';
            }
            if (remoteConsoleOutput) {
                remoteConsoleOutput.textContent += `[${new Date().toLocaleTimeString()}] ❌ 通信エラー: サーバーとの通信に失敗しました (${err.message})\n------------------------------------------------------\n`;
                remoteConsoleOutput.scrollTop = remoteConsoleOutput.scrollHeight;
            }
            showToast('error', '通信エラー', `サーバーとの通信に失敗しました: ${err.message}`);
        } finally {
            if (btnRemoteReboot) btnRemoteReboot.disabled = false;
            if (btnRemoteExecCmd) btnRemoteExecCmd.disabled = false;
            if (btnRemoteRunCustom) btnRemoteRunCustom.disabled = false;
        }
    }

    // Quick Reboot click handler
    if (btnRemoteReboot) {
        // 機器の再起動: 確認画面を出す。実際の実行は、確認画面で「実行」を押したとき
        btnRemoteReboot.addEventListener('click', (e) => {
            e.preventDefault();
            if (!currentSnmpIp) return;
            const currentDev = devices.find(d => d.ip === currentSnmpIp);
            if (!currentDev || !currentDev.remote || !currentDev.remote.enabled) {
                showToast('warning', '警告', 'この機器はリモート管理が有効になっていません');
                return;
            }
            const rebootCmdText = currentDev.remote.rebootCommand ? `コマンド: ${currentDev.remote.rebootCommand}` : 'プロトコル標準再起動';
            openRemoteConfirmModal(currentDev, `機器の再起動 (Reboot) - ${rebootCmdText}`, () => {
                executeRemoteActionApi(currentDev, { action: 'reboot' });
            });
        });
    }

    // Preset Command Execute click handler
    if (btnRemoteExecCmd) {
        // 登録コマンドの実行: 確認画面を出す。実際の実行は、確認画面で「実行」を押したとき
        btnRemoteExecCmd.addEventListener('click', (e) => {
            e.preventDefault();
            if (!currentSnmpIp) return;
            const currentDev = devices.find(d => d.ip === currentSnmpIp);
            if (!currentDev || !currentDev.remote || !currentDev.remote.enabled) {
                showToast('warning', '警告', 'この機器はリモート管理が有効になっていません');
                return;
            }
            const cmdId = remoteCmdSelect ? remoteCmdSelect.value : '';
            if (!cmdId) {
                showToast('warning', 'コマンド未選択', '実行するプリセットコマンドを選択してください');
                return;
            }
            const cmdObj = (currentDev.remote.commands || []).find(c => c.id === cmdId);
            const cmdName = cmdObj ? `${cmdObj.name} (${cmdObj.command})` : cmdId;
            openRemoteConfirmModal(currentDev, `登録コマンド実行: ${cmdName}`, () => {
                executeRemoteActionApi(currentDev, { action: 'command', commandId: cmdId });
            });
        });
    }

    // Custom One-off Command Run click handler
    if (btnRemoteRunCustom) {
        // 手入力のコマンドの実行: 確認画面を出す。実際の実行は、確認画面で「実行」を押したとき
        btnRemoteRunCustom.addEventListener('click', (e) => {
            e.preventDefault();
            if (!currentSnmpIp) return;
            const currentDev = devices.find(d => d.ip === currentSnmpIp);
            if (!currentDev || !currentDev.remote || !currentDev.remote.enabled) {
                showToast('warning', '警告', 'この機器はリモート管理が有効になっていません');
                return;
            }
            const customCmd = remoteCustomCmdInput ? remoteCustomCmdInput.value.trim() : '';
            if (!customCmd) {
                showToast('warning', 'コマンド未入力', '実行するコマンド文字列を入力してください');
                return;
            }
            openRemoteConfirmModal(currentDev, `任意コマンド実行: ${customCmd}`, () => {
                executeRemoteActionApi(currentDev, { action: 'command', customCommand: customCmd });
            });
        });
    }

    // Populate Remote Tab in SNMP Modal
    function setupRemoteTabForDevice(device) {
        const disabledBanner = document.getElementById('remote-disabled-banner');
        const activePanel = document.getElementById('remote-active-panel');
        const summaryName = document.getElementById('remote-summary-name');
        const summaryIp = document.getElementById('remote-summary-ip');
        const summaryProtocol = document.getElementById('remote-summary-protocol');
        const summaryStatus = document.getElementById('remote-summary-status');
        const summaryPort = document.getElementById('remote-summary-port');
        const summaryUser = document.getElementById('remote-summary-user');

        const isRemoteEnabled = !!(device.remote && device.remote.enabled);

        if (!isRemoteEnabled) {
            if (disabledBanner) disabledBanner.style.display = 'block';
            if (activePanel) activePanel.style.display = 'none';
            return;
        }

        if (disabledBanner) disabledBanner.style.display = 'none';
        if (activePanel) activePanel.style.display = 'flex';

        if (summaryName) summaryName.textContent = device.name || device.ip;
        if (summaryIp) summaryIp.textContent = device.ip;
        if (summaryProtocol) summaryProtocol.textContent = (device.remote.protocol || 'ssh').toUpperCase();
        if (summaryStatus) summaryStatus.textContent = '有効 (Active)';
        if (summaryPort) summaryPort.textContent = device.remote.port || (device.remote.protocol === 'winrm' ? 5985 : 22);
        if (summaryUser) summaryUser.textContent = device.remote.user || '(未指定)';

        // Populate preset commands dropdown
        if (remoteCmdSelect) {
            remoteCmdSelect.innerHTML = '';
            const defaultOpt = document.createElement('option');
            defaultOpt.value = '';
            defaultOpt.textContent = '-- 実行するコマンドを選択してください --';
            remoteCmdSelect.appendChild(defaultOpt);

            const commands = device.remote.commands || [];
            if (commands.length > 0) {
                commands.forEach(c => {
                    const opt = document.createElement('option');
                    opt.value = c.id;
                    opt.textContent = `${c.name || 'コマンド'} (${c.command})`;
                    remoteCmdSelect.appendChild(opt);
                });
            } else {
                const emptyOpt = document.createElement('option');
                emptyOpt.value = '';
                emptyOpt.disabled = true;
                emptyOpt.textContent = '(登録されたカスタムコマンドはありません)';
                remoteCmdSelect.appendChild(emptyOpt);
            }
        }

        // Initialize console message
        if (remoteConsoleOutput) {
            remoteConsoleOutput.textContent = `[待機中] 対象機器: ${device.name || device.ip} (${device.ip}) - コマンドを選択または再起動ボタンを押してください。`;
        }
        if (remoteExecStatusDot) {
            remoteExecStatusDot.className = 'status-dot';
            remoteExecStatusDot.style.background = '#94a3b8';
        }
    }

    // =========================================================================
    // 9. Milestone 2: Device Log Retrieval & Console Viewer Logic
    // =========================================================================
    const DEVICE_LOG_PRESETS = [
        { id: "cisco_show_logging", name: "Cisco / ネットワーク機器: show logging", command: "show logging" },
        { id: "yamaha_show_log", name: "Yamaha ルーター: show log", command: "show log" },
        { id: "linux_journalctl", name: "Linux: journalctl (直近200行)", command: "journalctl -n 200 --no-pager" },
        { id: "linux_dmesg", name: "Linux: カーネルメッセージ (dmesg)", command: "dmesg -T | tail -n 200" },
        { id: "linux_syslog", name: "Linux: システムログ (/var/log/syslog)", command: "tail -n 200 /var/log/syslog" },
        { id: "windows_winevent_sys", name: "Windows: システムイベントログ (直近100件)", command: "Get-WinEvent -LogName System -MaxEvents 100 | Format-Table TimeCreated, Id, LevelDisplayName, Message -AutoSize | Out-String -Width 4096" },
        { id: "windows_winevent_app", name: "Windows: アプリケーションイベントログ (直近100件)", command: "Get-WinEvent -LogName Application -MaxEvents 100 | Format-Table TimeCreated, Id, LevelDisplayName, Message -AutoSize | Out-String -Width 4096" },
        { id: "custom", name: "カスタムコマンド入力", command: "" }
    ];

    const deviceLogDisabledBanner = document.getElementById('device-log-disabled-banner');
    const deviceLogActivePanel = document.getElementById('device-log-active-panel');
    const btnGotoDeviceEditFromLogs = document.getElementById('btn-goto-device-edit-from-logs');
    const deviceLogProtocolIcon = document.getElementById('device-log-protocol-icon');
    const deviceLogSummaryName = document.getElementById('device-log-summary-name');
    const deviceLogSummaryIp = document.getElementById('device-log-summary-ip');
    const deviceLogSummaryProtocol = document.getElementById('device-log-summary-protocol');
    const deviceLogSummaryStatus = document.getElementById('device-log-summary-status');
    const deviceLogSummaryPort = document.getElementById('device-log-summary-port');
    const deviceLogSummaryUser = document.getElementById('device-log-summary-user');

    const deviceLogPresetSelect = document.getElementById('device-log-preset-select');
    const deviceLogCustomCmd = document.getElementById('device-log-custom-cmd');
    const deviceLogTimeout = document.getElementById('device-log-timeout');
    const deviceLogFetchBtn = document.getElementById('device-log-fetch-btn');
    const deviceLogFetchSpinner = document.getElementById('device-log-fetch-spinner');
    const deviceLogFetchBtnText = document.getElementById('device-log-fetch-btn-text');
    const deviceLogFetchBtnIcon = document.getElementById('device-log-fetch-btn-icon');

    const deviceLogStatusDot = document.getElementById('device-log-status-dot');
    const deviceLogMetaInfo = document.getElementById('device-log-meta-info');
    const deviceLogConsole = document.getElementById('device-log-console');
    const deviceLogSearchInput = document.getElementById('device-log-search-input');
    const deviceLogSearchCount = document.getElementById('device-log-search-count');
    const deviceLogFilterMatchOnly = document.getElementById('device-log-filter-match-only');
    const deviceLogClearBtn = document.getElementById('device-log-clear-btn');
    const deviceLogCopyBtn = document.getElementById('device-log-copy-btn');
    const deviceLogDownloadBtn = document.getElementById('device-log-download-btn');

    const deviceLogHistoryRefreshBtn = document.getElementById('device-log-history-refresh-btn');
    const deviceLogHistoryList = document.getElementById('device-log-history-list');

    let currentDeviceLogRawText = '';
    let currentDeviceLogTimestamp = '';
    let currentDeviceLogIp = '';
    let isFetchingDeviceLog = false;

    // Helper: format bytes for log size
    function formatLogBytes(bytes) {
        if (!bytes || bytes <= 0) return '0 B';
        if (bytes >= 1048576) return (bytes / 1048576).toFixed(2) + ' MB';
        if (bytes >= 1024) return (bytes / 1024).toFixed(1) + ' KB';
        return bytes + ' B';
    }

    // Populate Device Logs Tab in SNMP Modal
    function setupDeviceLogTabForDevice(device) {
        if (!device) return;
        currentDeviceLogIp = device.ip;

        const isRemoteEnabled = !!(device.remote && device.remote.enabled);

        if (!isRemoteEnabled) {
            if (deviceLogDisabledBanner) deviceLogDisabledBanner.style.display = 'block';
            if (deviceLogActivePanel) deviceLogActivePanel.style.display = 'none';
            return;
        }

        if (deviceLogDisabledBanner) deviceLogDisabledBanner.style.display = 'none';
        if (deviceLogActivePanel) deviceLogActivePanel.style.display = 'flex';

        const proto = ((device.remote && device.remote.protocol) || 'ssh').toLowerCase();

        if (deviceLogSummaryName) deviceLogSummaryName.textContent = device.name || device.ip;
        if (deviceLogSummaryIp) deviceLogSummaryIp.textContent = device.ip;
        if (deviceLogSummaryProtocol) deviceLogSummaryProtocol.textContent = proto.toUpperCase();
        if (deviceLogSummaryStatus) deviceLogSummaryStatus.textContent = '有効 (Active)';
        if (deviceLogSummaryPort) deviceLogSummaryPort.textContent = (device.remote && device.remote.port) || (proto === 'winrm' ? 5985 : 22);
        if (deviceLogSummaryUser) deviceLogSummaryUser.textContent = (device.remote && device.remote.user) || '(未指定)';

        if (deviceLogProtocolIcon) {
            deviceLogProtocolIcon.textContent = proto === 'winrm' ? '🖥️' : (proto === 'custom' ? '🛠️' : '⚡');
        }

        // Set default preset based on protocol / device characteristics
        if (deviceLogPresetSelect) {
            let defaultPresetId = 'cisco_show_logging';
            if (proto === 'winrm') {
                defaultPresetId = 'windows_winevent_sys';
            } else {
                const nameLower = (device.name || '').toLowerCase();
                if (nameLower.includes('yamaha') || nameLower.includes('rtx')) {
                    defaultPresetId = 'yamaha_show_log';
                } else if (nameLower.includes('linux') || nameLower.includes('ubuntu') || nameLower.includes('debian') || nameLower.includes('centos')) {
                    defaultPresetId = 'linux_journalctl';
                }
            }
            deviceLogPresetSelect.value = defaultPresetId;
            const matched = DEVICE_LOG_PRESETS.find(p => p.id === defaultPresetId);
            if (deviceLogCustomCmd) {
                deviceLogCustomCmd.value = matched ? matched.command : 'show logging';
            }
        }

        // Initialize status and console if empty or changed target
        if (deviceLogStatusDot) {
            deviceLogStatusDot.className = 'status-dot';
            deviceLogStatusDot.style.background = '#94a3b8';
        }

        // Reset console for this device if not currently loaded
        if (!currentDeviceLogRawText || currentDeviceLogIp !== device.ip) {
            currentDeviceLogRawText = '';
            currentDeviceLogTimestamp = '';
            if (deviceLogConsole) {
                deviceLogConsole.textContent = `待機中... 対象機器: ${device.name || device.ip} (${device.ip})\n「今すぐログを取得」ボタンを押すと、機器から取得したログがここに表示されます。`;
            }
            if (deviceLogMetaInfo) deviceLogMetaInfo.textContent = '';
            if (deviceLogSearchCount) deviceLogSearchCount.textContent = '';
        }

        // Load historical logs
        loadDeviceLogHistory(device.ip);
    }

    // Go to device edit from logs banner
    if (btnGotoDeviceEditFromLogs) {
        // ログのタブからの機器の編集への移動: 詳細画面を閉じて管理の画面へ移り、この機器の編集フォームを開く
        btnGotoDeviceEditFromLogs.addEventListener('click', () => {
            const targetIp = currentDeviceLogIp || currentSnmpIp;
            closeSnmpModal();
            const manageNavBtn = document.querySelector('[data-view="view-manage"]');
            if (manageNavBtn) manageNavBtn.click();
            // 管理の画面への切り替えを少し待ってからフォームを開く
            setTimeout(() => {
                if (targetIp) {
                    const dev = devices.find(d => d.ip === targetIp);
                    if (dev && typeof openDeviceModal === 'function') {
                        openDeviceModal(dev);
                    } else {
                        const editBtn = document.querySelector(`.edit-dev-btn[data-ip="${targetIp}"]`);
                        if (editBtn) editBtn.click();
                    }
                }
            }, 100);
        });
    }

    // Preset selection change listener
    if (deviceLogPresetSelect) {
        // 定型コマンドを選んだら、そのコマンドを入力欄に入れる
        deviceLogPresetSelect.addEventListener('change', () => {
            const presetId = deviceLogPresetSelect.value;
            const preset = DEVICE_LOG_PRESETS.find(p => p.id === presetId);
            if (preset && preset.id !== 'custom') {
                if (deviceLogCustomCmd) {
                    deviceLogCustomCmd.value = preset.command;
                }
            }
        });
    }

    // Custom command input change listener
    if (deviceLogCustomCmd) {
        // 入力欄の内容が定型コマンドと同じならそれを選び、違えば「カスタム」にする (選択欄と入力欄を食い違わせないため)
        deviceLogCustomCmd.addEventListener('input', () => {
            const val = deviceLogCustomCmd.value.trim();
            const matched = DEVICE_LOG_PRESETS.find(p => p.id !== 'custom' && p.command.trim() === val);
            if (matched) {
                if (deviceLogPresetSelect) deviceLogPresetSelect.value = matched.id;
            } else {
                if (deviceLogPresetSelect) deviceLogPresetSelect.value = 'custom';
            }
        });
    }

    // Render Monospace Console with safe keyword search & match highlight
    function renderDeviceLogConsole() {
        if (!deviceLogConsole) return;
        if (!currentDeviceLogRawText) {
            deviceLogConsole.textContent = '待機中... 「今すぐログを取得」ボタンを押すと、対象機器から取得したログがここに表示されます。';
            if (deviceLogSearchCount) deviceLogSearchCount.textContent = '';
            return;
        }

        const searchQuery = deviceLogSearchInput ? deviceLogSearchInput.value.trim() : '';
        const filterMatchOnly = deviceLogFilterMatchOnly ? deviceLogFilterMatchOnly.checked : false;

        const rawLines = currentDeviceLogRawText.split(/\r?\n/);
        let matchedLinesCount = 0;
        let totalMatches = 0;

        if (!searchQuery) {
            // No search query: render all lines safely escaped
            deviceLogConsole.innerHTML = rawLines.map(line => escapeHTML(line)).join('\n');
            if (deviceLogSearchCount) {
                deviceLogSearchCount.textContent = `${rawLines.length} 行`;
            }
            return;
        }

        // Search query active: prepare safe regex for match detection
        const safeQuery = searchQuery.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        const reg = new RegExp(`(${safeQuery})`, 'gi');

        const filteredLines = [];
        for (let i = 0; i < rawLines.length; i++) {
            const line = rawLines[i];
            const lineMatches = line.match(reg);
            if (lineMatches && lineMatches.length > 0) {
                matchedLinesCount++;
                totalMatches += lineMatches.length;
                // Split the RAW line (capturing group keeps matches at odd indexes), then escape each part.
                // Matching on escaped HTML would hit inside entities like &amp; and break the markup.
                filteredLines.push(line.split(reg).map((part, idx) =>
                    idx % 2 === 1 ? `<mark class="log-search-match">${escapeHTML(part)}</mark>` : escapeHTML(part)
                ).join(''));
            } else if (!filterMatchOnly) {
                filteredLines.push(escapeHTML(line));
            }
        }

        if (filteredLines.length === 0) {
            deviceLogConsole.innerHTML = '<span style="color:var(--text-muted);">(一致する行がありません)</span>';
        } else {
            deviceLogConsole.innerHTML = filteredLines.join('\n');
        }

        if (deviceLogSearchCount) {
            deviceLogSearchCount.textContent = `${totalMatches} 件一致 (${matchedLinesCount} 行)`;
        }
    }

    // Keyword Search and Match-only filter input listeners
    if (deviceLogSearchInput) {
        // 検索の文字が変わるたびに、ログの表示を作り直す
        deviceLogSearchInput.addEventListener('input', () => {
            renderDeviceLogConsole();
        });
    }
    if (deviceLogFilterMatchOnly) {
        // 「一致した行だけ」の切り替えでも、ログの表示を作り直す
        deviceLogFilterMatchOnly.addEventListener('change', () => {
            renderDeviceLogConsole();
        });
    }

    // Clear Console Button
    if (deviceLogClearBtn) {
        // ログの表示と、画面が持っている本文を消す。保存したファイルは消えない
        deviceLogClearBtn.addEventListener('click', () => {
            currentDeviceLogRawText = '';
            currentDeviceLogTimestamp = '';
            if (deviceLogConsole) {
                deviceLogConsole.textContent = 'ログをクリアしました。待機中...';
            }
            if (deviceLogMetaInfo) deviceLogMetaInfo.textContent = '';
            if (deviceLogSearchCount) deviceLogSearchCount.textContent = '';
            if (deviceLogStatusDot) {
                deviceLogStatusDot.className = 'status-dot';
                deviceLogStatusDot.style.background = '#94a3b8';
            }
        });
    }

    // Copy Console Button
    if (deviceLogCopyBtn) {
        // ログをクリップボードへコピーする。検索で絞り込む前の本文を優先する
        deviceLogCopyBtn.addEventListener('click', () => {
            const textToCopy = currentDeviceLogRawText || (deviceLogConsole ? deviceLogConsole.textContent : '');
            if (!textToCopy || !textToCopy.trim()) {
                showToast('warning', 'ログなし', 'コピーするログデータがありません');
                return;
            }
            if (navigator.clipboard) {
                navigator.clipboard.writeText(textToCopy).then(() => {
                    showToast('info', 'コピー完了', 'ログテキストをクリップボードにコピーしました');
                }).catch(err => {
                    console.error('Copy failed:', err);
                    showToast('warning', 'コピー失敗', 'クリップボードへのアクセスが拒否されました');
                });
            } else {
                showToast('warning', '未対応', 'お使いのブラウザはクリップボード操作に対応していません');
            }
        });
    }

    // Download Console Log as Client-Side Blob (.log / .txt)
    if (deviceLogDownloadBtn) {
        // 表示中のログをファイルで保存する。サーバーへの通信はせず、画面が持っている本文から作る
        deviceLogDownloadBtn.addEventListener('click', () => {
            const blobContent = currentDeviceLogRawText || (deviceLogConsole ? deviceLogConsole.textContent : '');
            if (!blobContent || !blobContent.trim()) {
                showToast('warning', 'ログなし', '保存するログデータがありません');
                return;
            }

            try {
                const blob = new Blob([blobContent], { type: 'text/plain;charset=utf-8' });
                const url = URL.createObjectURL(blob);
                const a = document.createElement('a');
                const safeIp = (currentDeviceLogIp || 'device').replace(/[:.]/g, '_');
                const tsStr = (currentDeviceLogTimestamp || new Date().toISOString()).replace(/[^0-9]/g, '_').slice(0, 15);
                a.href = url;
                a.download = `${safeIp}_${tsStr}.log`;
                document.body.appendChild(a);
                a.click();
                document.body.removeChild(a);
                URL.revokeObjectURL(url);
                showToast('success', 'ダウンロード開始', 'ログファイルを保存しました');
            } catch (err) {
                console.error('Blob download error:', err);
                showToast('error', '保存エラー', `ログのダウンロードに失敗しました: ${err.message}`);
            }
        });
    }

    // Fetch Log Execution Button Click Listener
    if (deviceLogFetchBtn) {
        // ログの取得: 入力を確かめて /api/device/fetch-log を呼び、結果を表示して履歴を更新する
        // isFetchingDeviceLog は、取得中にもう一度押されて二重に実行しないための印
        deviceLogFetchBtn.addEventListener('click', async (e) => {
            e.preventDefault();
            if (isFetchingDeviceLog) return;

            const targetIp = currentDeviceLogIp || currentSnmpIp;
            if (!targetIp) {
                showToast('warning', '対象未選択', '機器が選択されていません');
                return;
            }

            const currentDev = devices.find(d => d.ip === targetIp);
            if (!currentDev || !currentDev.remote || !currentDev.remote.enabled) {
                showToast('warning', '警告', 'この機器はリモート管理が有効になっていません');
                return;
            }

            const presetId = deviceLogPresetSelect ? deviceLogPresetSelect.value : 'custom';
            const customCmd = deviceLogCustomCmd ? deviceLogCustomCmd.value.trim() : '';
            if (!customCmd && presetId === 'custom') {
                showToast('warning', 'コマンド未入力', '実行するログ取得コマンドを入力してください');
                return;
            }

            const timeoutSec = deviceLogTimeout ? (parseInt(deviceLogTimeout.value, 10) || 30) : 30;

            // UI state: fetching
            isFetchingDeviceLog = true;
            if (deviceLogFetchBtn) deviceLogFetchBtn.disabled = true;
            if (deviceLogFetchSpinner) deviceLogFetchSpinner.classList.remove('hidden');
            if (deviceLogFetchBtnText) deviceLogFetchBtnText.textContent = 'ログ取得中...';
            if (deviceLogStatusDot) {
                deviceLogStatusDot.className = 'status-dot';
                deviceLogStatusDot.style.background = '#f59e0b';
            }

            const startTime = Date.now();
            const nowStr = new Date().toLocaleTimeString();

            if (deviceLogConsole) {
                deviceLogConsole.textContent = `[${nowStr}] 🚀 ログ取得を開始しました (コマンド: "${customCmd || presetId}", タイムアウト: ${timeoutSec}秒)...\n通信中...`;
            }

            try {
                const res = await fetch('/api/device/fetch-log', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                        ip: targetIp,
                        presetId: presetId,
                        customCommand: customCmd,
                        timeoutSec: timeoutSec
                    })
                });

                const data = await res.json();
                const duration = data.durationMs || (Date.now() - startTime);

                if (res.ok && data.success) {
                    if (deviceLogStatusDot) {
                        deviceLogStatusDot.className = 'status-dot success';
                        deviceLogStatusDot.style.background = '#10b981';
                    }
                    currentDeviceLogRawText = data.stdout || '';
                    currentDeviceLogTimestamp = data.timestamp || new Date().toISOString();

                    if (deviceLogMetaInfo) {
                        const sizeStr = formatLogBytes(data.sizeBytes);
                        deviceLogMetaInfo.textContent = `所要時間: ${duration}ms | 行数: ${data.lineCount}行 | サイズ: ${sizeStr}${data.truncated ? ' (1MB超過のため表示切詰)' : ''}`;
                    }

                    renderDeviceLogConsole();
                    if (deviceLogConsole) {
                        deviceLogConsole.scrollTop = deviceLogConsole.scrollHeight;
                    }

                    showToast('success', 'ログ取得成功', `${currentDev.name || targetIp} から ${data.lineCount} 行のログを取得しました`);

                    // Refresh history list
                    loadDeviceLogHistory(targetIp);
                } else {
                    if (deviceLogStatusDot) {
                        deviceLogStatusDot.className = 'status-dot error';
                        deviceLogStatusDot.style.background = '#ef4444';
                    }
                    const errMsg = data.error || (data.status === 'TIMEOUT' ? `タイムアウト (${timeoutSec}秒) を超過しました` : 'ログ取得に失敗しました');

                    if (data.stdout && data.stdout.trim()) {
                        currentDeviceLogRawText = data.stdout;
                        currentDeviceLogTimestamp = data.timestamp || new Date().toISOString();
                        renderDeviceLogConsole();
                    } else if (deviceLogConsole) {
                        deviceLogConsole.textContent = `[${nowStr}] ❌ ログ取得失敗 (${duration}ms)\nステータス: ${data.status || 'ERROR'}\nエラー詳細: ${errMsg}\n${data.stderr ? `\n--- [標準エラー] ---\n${data.stderr}` : ''}`;
                    }

                    if (deviceLogMetaInfo) {
                        deviceLogMetaInfo.textContent = `エラー: ${data.status || 'FAILED'} (${duration}ms)`;
                    }

                    showToast('error', 'ログ取得失敗', errMsg);
                }
            } catch (err) {
                console.error('Fetch log request failed:', err);
                if (deviceLogStatusDot) {
                    deviceLogStatusDot.className = 'status-dot error';
                    deviceLogStatusDot.style.background = '#ef4444';
                }
                if (deviceLogConsole) {
                    deviceLogConsole.textContent = `[${nowStr}] ❌ 通信エラー: サーバーとの通信に失敗しました (${err.message})`;
                }
                showToast('error', '通信エラー', `サーバーとの通信に失敗しました: ${err.message}`);
            } finally {
                isFetchingDeviceLog = false;
                if (deviceLogFetchBtn) deviceLogFetchBtn.disabled = false;
                if (deviceLogFetchSpinner) deviceLogFetchSpinner.classList.add('hidden');
                if (deviceLogFetchBtnText) deviceLogFetchBtnText.textContent = '今すぐログを取得';
            }
        });
    }

    // Historical Logs Loader
    async function loadDeviceLogHistory(ip) {
        if (!deviceLogHistoryList) return;
        if (!ip) {
            deviceLogHistoryList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:12px;">機器が選択されていません</div>';
            return;
        }

        try {
            const res = await fetch(`/api/device/logs?ip=${encodeURIComponent(ip)}`);
            if (!res.ok) {
                deviceLogHistoryList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:12px;">履歴の取得に失敗しました</div>';
                return;
            }
            const data = await res.json();
            const logs = data.logs || [];

            if (logs.length === 0) {
                deviceLogHistoryList.innerHTML = '<div style="color:var(--text-muted); text-align:center; padding:12px;">保存された過去ログはありません</div>';
                return;
            }

            let html = '';
            logs.forEach(log => {
                const safeFileName = escapeHTML(log.fileName);
                const safeTimestamp = escapeHTML(log.timestamp || '-');
                const safeSize = escapeHTML(log.sizeFormatted || formatLogBytes(log.sizeBytes));
                const lineCount = log.lineCount !== undefined ? log.lineCount : '-';

                html += `
                    <div class="device-log-history-item">
                        <div class="device-log-history-meta">
                            <div class="device-log-history-title">
                                <span>📄</span>
                                <span style="font-family:'Cascadia Code', Consolas, monospace; font-size:0.8rem;">${safeFileName}</span>
                            </div>
                            <div class="device-log-history-sub">
                                <span>取得日時: ${safeTimestamp}</span> | 
                                <span>サイズ: ${safeSize}</span> | 
                                <span>行数: ${lineCount}行</span>
                            </div>
                        </div>
                        <div class="device-log-history-actions">
                            <button class="btn secondary-btn small btn-preview-log" data-filename="${safeFileName}" type="button" title="このログをビューワーに読み込み">👁️ プレビュー</button>
                            <a class="btn secondary-btn small" href="/api/device/log-download?file=${encodeURIComponent(log.fileName)}" download="${safeFileName}" title="ファイルをダウンロード">💾 ダウンロード</a>
                        </div>
                    </div>
                `;
            });
            deviceLogHistoryList.innerHTML = html;

            // Wire up Preview buttons
            const previewBtns = deviceLogHistoryList.querySelectorAll('.btn-preview-log');
            previewBtns.forEach(btn => {
                // 履歴のプレビュー: 保存したログを /api/device/log-download で読み、画面に表示する
                btn.addEventListener('click', async () => {
                    const fileName = btn.getAttribute('data-filename');
                    if (!fileName) return;

                    btn.disabled = true;
                    const origText = btn.textContent;
                    btn.textContent = '読込中...';

                    try {
                        const dlRes = await fetch(`/api/device/log-download?file=${encodeURIComponent(fileName)}`);
                        if (dlRes.ok) {
                            const text = await dlRes.text();
                            currentDeviceLogRawText = text;
                            currentDeviceLogTimestamp = fileName;
                            if (deviceLogMetaInfo) {
                                deviceLogMetaInfo.textContent = `プレビュー読込: ${fileName} (${formatLogBytes(text.length)})`;
                            }
                            if (deviceLogStatusDot) {
                                deviceLogStatusDot.className = 'status-dot success';
                                deviceLogStatusDot.style.background = '#10b981';
                            }
                            renderDeviceLogConsole();
                            if (deviceLogConsole) {
                                deviceLogConsole.scrollTop = 0;
                                deviceLogConsole.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
                            }
                            showToast('info', 'プレビュー表示', `${fileName} を読み込みました`);
                        } else {
                            showToast('error', '読込失敗', `ログファイル ${fileName} を取得できませんでした`);
                        }
                    } catch (err) {
                        console.error('Log preview fetch error:', err);
                        showToast('error', '読込エラー', err.message);
                    } finally {
                        btn.disabled = false;
                        btn.textContent = origText;
                    }
                });
            });

        } catch (err) {
            console.error('Load device log history error:', err);
            deviceLogHistoryList.innerHTML = `<div style="color:var(--text-muted); text-align:center; padding:12px;">履歴読み込みエラー: ${escapeHTML(err.message)}</div>`;
        }
    }

    // Historical Logs Refresh Button
    if (deviceLogHistoryRefreshBtn) {
        // ログの履歴を読み直す
        deviceLogHistoryRefreshBtn.addEventListener('click', () => {
            const targetIp = currentDeviceLogIp || currentSnmpIp;
            if (targetIp) {
                loadDeviceLogHistory(targetIp);
                showToast('info', '更新', 'ログ履歴を再読み込みしました');
            }
        });
    }
});
