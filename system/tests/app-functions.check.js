// ==============================================================================
// app-functions.check.js - app.js の関数を画面なしで確かめるテスト (AppJs.Tests.ps1 から実行する)
// ==============================================================================
// 【初心者向けの簡単な解説】
// app.js はブラウザの画面がないと動きません。そこで、画面に触らない関数だけを文字として取り出し、
// Node.js の中で動かして結果を確かめます。npm のパッケージは使いません。
//
// 【使い方】
//   node app-functions.check.js <public フォルダ> <結果を書き出すファイル>
// 結果は [{ name: テスト名, ok: 合否, message: 失敗の理由 }] の JSON です。
// 結果をファイルに書くのは、Windows PowerShell 5.1 が画面出力の日本語を文字化けさせるためです。
//
// 【変更するときの注意】
// - 取り出す関数が別の関数を呼ぶときは、TARGET_FUNCTIONS に呼ばれる側も入れてください。
// - 取り出し方は「{ と } の対応」を数えるだけです。文字列の中に対応しない { や } がある関数には使えません。
// - document を使う関数のために、最小限の偽物を用意しています (fakeTheme を変えるとテーマを切り替えられます)。
// ==============================================================================
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');
const childProcess = require('child_process');

const publicDir = process.argv[2];
const resultFile = process.argv[3];
const appPath = path.join(publicDir, 'app.js');
const appSource = fs.readFileSync(appPath, 'utf8');
const indexHtml = fs.readFileSync(path.join(publicDir, 'index.html'), 'utf8');
const styleCss = fs.readFileSync(path.join(publicDir, 'style.css'), 'utf8');

const TARGET_FUNCTIONS = ['escapeHTML', 'safeLinkUrl', 'getChartThemeColors', 'parseObrTime', 'formatObrDuration', 'describeObrEvent', 'describeObrBands',
    'describeBulkSkipped', 'groupFramesFromServer', 'groupFramesToList', 'getGroupNameError',
    // IP のない機器 (ハブ) の判定と、止まった場所の推定
    'isHubId', 'getHubKindLabel', 'resolveParentDeviceIps', 'computeSuspectedHubs', 'createHubNodeSvg', 'escapeXml', 'truncateByWidth',
    'countHubPortsUsed', 'getHubLinkPortError', 'planTopologyLink',
    // 画面の部品の出し入れと、親の選択肢 (構成図の「機器設定」のパネルで使う)
    'setElementShown', 'keepParentOption',
    // 監視終了の画面の案内、画面を閉じたときの設定とお知らせ
    'describeShutdownResult', 'describeScreenCloseSetting', 'describeContinuedSession',
    // 「設定」の画面の、入力の確かめと、送る内容
    'describeNumberProblem', 'buildSystemConfigChanges', 'describeRetentionWarning'];
// 関数ではない、関数が使う定数。「const 名前 = [ ... ];」の形で取り出して、関数と一緒に読み込む
const TARGET_CONSTANTS = ['RESERVED_GROUP_NAMES', 'TOPO_UPPER_IMAGES', 'SYSTEM_CONFIG_FIELDS'];
// 「const 名前 = { ... };」の形の定数 (中に { } を入れ子にしていないものだけに使う)
const TARGET_OBJECT_CONSTANTS = ['HUB_KIND_LABELS'];

// 「function 名前(」から、対応する } までを取り出す
function extractFunction(name) {
    const start = appSource.indexOf(`function ${name}(`);
    assert(start >= 0, `function ${name} was not found in app.js`);
    let index = appSource.indexOf('{', appSource.indexOf(')', start));
    let depth = 0;
    for (; index < appSource.length; index++) {
        if (appSource[index] === '{') depth++;
        if (appSource[index] === '}' && --depth === 0) return appSource.slice(start, index + 1);
    }
    throw new Error(`function ${name} is not closed`);
}

let fakeTheme = 'night';
const context = {
    document: { documentElement: { getAttribute: () => fakeTheme } }
};
const results = [];
function check(name, body) {
    try {
        body();
        results.push({ name, ok: true, message: '' });
    } catch (err) {
        results.push({ name, ok: false, message: String(err.message) });
    }
}

check('app.js に構文エラーがないこと', () => {
    childProcess.execFileSync(process.execPath, ['--check', appPath], { stdio: 'pipe' });
});

// 「const 名前 = [」から、最初の「];」までを取り出す (配列の定数だけに使う)
function extractConstant(name) {
    const match = appSource.match(new RegExp(`const ${name} = \\[[\\s\\S]*?\\];`));
    assert(match, `const ${name} was not found in app.js`);
    return match[0];
}

// 「const 名前 = {」から、最初の「};」までを取り出す (入れ子の { } が無いオブジェクトの定数だけに使う)
function extractObjectConstant(name) {
    const match = appSource.match(new RegExp(`const ${name} = \\{[^{}]*\\};`));
    assert(match, `const ${name} was not found in app.js`);
    return match[0];
}

vm.createContext(context);
vm.runInContext(TARGET_CONSTANTS.map(extractConstant)
    .concat(TARGET_OBJECT_CONSTANTS.map(extractObjectConstant))
    .concat(TARGET_FUNCTIONS.map(extractFunction)).join('\n'), context);

check('escapeHTML が HTML の特殊文字をすべて置き換えること', () => {
    assert.strictEqual(context.escapeHTML(`<a href="x" y='z'>&`), '&lt;a href=&quot;x&quot; y=&#039;z&#039;&gt;&amp;');
});

check('escapeHTML が null と空文字を空文字にすること', () => {
    assert.strictEqual(context.escapeHTML(null), '');
    assert.strictEqual(context.escapeHTML(''), '');
});

check('escapeHTML が数値の 0 を消さず、値がないものだけ空文字にすること', () => {
    assert.strictEqual(context.escapeHTML(0), '0');
    assert.strictEqual(context.escapeHTML(undefined), '');
    assert.strictEqual(context.escapeHTML(false), '');
});

check('safeLinkUrl がスクリプトを動かす URL を無効にすること', () => {
    for (const url of ['javascript:alert(1)', ' JAVASCRIPT:alert(1)', 'data:text/html,x', 'vbscript:x']) {
        assert.strictEqual(context.safeLinkUrl(url), '', url);
    }
});

check('safeLinkUrl がパスや機器名を開ける URL に直すこと', () => {
    assert.strictEqual(context.safeLinkUrl('https://a.example/'), 'https://a.example/');
    assert.strictEqual(context.safeLinkUrl('\\\\srv\\share'), 'file://srv/share');
    assert.strictEqual(context.safeLinkUrl('C:\\docs\\a'), 'file:///C:/docs/a');
    assert.strictEqual(context.safeLinkUrl('printer.local:8080'), 'http://printer.local:8080');
    assert.strictEqual(context.safeLinkUrl('example.test'), 'http://example.test');
    assert.strictEqual(context.safeLinkUrl(''), '');
});

check('getChartThemeColors がテーマに合った色を返すこと', () => {
    fakeTheme = 'day';
    assert.strictEqual(context.getChartThemeColors().textColor, '#0f172a');
    fakeTheme = 'night';
    assert.strictEqual(context.getChartThemeColors().textColor, '#f8fafc');
});

check('parseObrTime がパソコンの時刻として読むこと', () => {
    assert.strictEqual(context.parseObrTime('2026-10-30 10:00:05'), new Date(2026, 9, 30, 10, 0, 5).getTime());
});

check('formatObrDuration が時間・分・秒で表すこと', () => {
    assert.strictEqual(context.formatObrDuration(0), '0秒');
    assert.strictEqual(context.formatObrDuration(5), '5秒');
    assert.strictEqual(context.formatObrDuration(65), '1分5秒');
    assert.strictEqual(context.formatObrDuration(3725), '1時間2分5秒');
});

check('describeObrEvent が切断の長さと継続中を表すこと', () => {
    const ended = context.describeObrEvent({ type: 'disconnected', durationSec: 20 });
    assert(ended.label.includes('切断'));
    assert.strictEqual(ended.detail, '20秒');
    assert.strictEqual(context.describeObrEvent({ type: 'disconnected', durationSec: 20, ongoing: true }).detail, '継続中 20秒');
});

check('describeObrEvent が復旧の接続先を表すこと', () => {
    const event = context.describeObrEvent({ type: 'recovered', ssid: 'A', bssid: 'B', signalDbm: -50, txBitrate: '72 Mbit/s' });
    assert(event.label.includes('復旧'));
    assert.strictEqual(event.detail, 'A / B / -50 dBm / 72 Mbit/s');
});

check('describeObrEvent が AP の切り替えを表し、電波の 0 dBm も隠さないこと', () => {
    const event = context.describeObrEvent({ type: 'roamed', fromBssid: 'A', toBssid: 'B', signalDbm: 0 });
    assert(event.label.includes('AP'));
    assert.strictEqual(event.detail, 'A → B / 0 dBm');
});

check('describeObrEvent が、復旧と AP の切り替えに周波数帯を出すこと', () => {
    const recovered = context.describeObrEvent({ type: 'recovered', ssid: 'A', bssid: 'B', band: '5GHz', signalDbm: -50, txBitrate: '72 Mbit/s' });
    assert.strictEqual(recovered.detail, 'A / B / 5GHz / -50 dBm / 72 Mbit/s');
    const roamed = (fromBand, toBand) => context.describeObrEvent({ type: 'roamed', fromBssid: 'A', toBssid: 'B', fromBand, toBand, signalDbm: -60 }).detail;
    // 変わったときは前後を、同じときは 1 つだけ出す
    assert.strictEqual(roamed('2.4GHz', '5GHz'), 'A → B / 2.4GHz → 5GHz / -60 dBm');
    assert.strictEqual(roamed('5GHz', '5GHz'), 'A → B / 5GHz / -60 dBm');
    // 片方が読めないときは「不明」、両方とも読めないときは出さない
    assert.strictEqual(roamed('', '5GHz'), 'A → B / 不明 → 5GHz / -60 dBm');
    assert.strictEqual(roamed('5GHz', ''), 'A → B / 5GHz → 不明 / -60 dBm');
    assert.strictEqual(roamed('', ''), 'A → B / -60 dBm');
});

check('describeObrBands が、最後の接続の周波数帯と内訳を表すこと', () => {
    const view = (bands, lastBand, lastChannel) => ({ bands: bands.map(([band, count]) => ({ band, count })), lastBand, lastChannel });
    assert.strictEqual(context.describeObrBands(view([['5GHz', 71], ['2.4GHz', 29]], '5GHz', '36 (5GHz) 40MHz')),
        '周波数帯: 最後の接続は 5GHz（チャンネル: 36 (5GHz) 40MHz） / 接続中の記録の内訳: 5GHz 71%・2.4GHz 29%');
    // 短い切り替わりを 0% と 100% に丸めて隠さない
    const rare = context.describeObrBands(view([['5GHz', 9999], ['2.4GHz', 1]], '5GHz', ''));
    assert(rare.includes('5GHz 99%以上・2.4GHz 1%未満'), rare);
    assert(context.describeObrBands(view([['5GHz', 3]], '5GHz', '')).endsWith('5GHz 100%'));
    // 周波数帯が読めなかった記録は「不明」と出す
    assert.strictEqual(context.describeObrBands(view([['', 2]], '', '6')), '周波数帯: 最後の接続は 不明（チャンネル: 6） / 接続中の記録の内訳: 不明 100%');
    // 接続中の記録が 1 件も無いときと、周波数帯の情報が無い応答でも、エラーにならない
    assert(context.describeObrBands(view([], '', '')).includes('まだありません'));
    assert(context.describeObrBands({}).includes('まだありません'));
});

check('describeObrEvent がログイン失敗と確認できない状態を表すこと', () => {
    assert(context.describeObrEvent({ type: 'loginFailed', durationSec: 10 }).label.includes('ログイン失敗'));
    const unreachable = context.describeObrEvent({ type: 'unreachable', durationSec: 10 });
    assert(unreachable.detail.includes('接続できません'));
    assert(unreachable.detail.includes('10秒'));
});

// 一括登録 (/api/devices/bulk) は、中身に問題がある行を飛ばしても 200 で返す。
// 以前は 200 かどうかだけを見ていて、1 台だけの登録で飛ばされると、成功したように見えていた
check('describeBulkSkipped が、飛ばした行が無いときは何も知らせないこと', () => {
    const none = context.describeBulkSkipped({ status: 'success', skipped: 0, skippedIps: [] });
    assert.strictEqual(none.skipped, 0);
    assert.strictEqual(none.message, '');
    // 応答の本文が読めなかったとき (null) も、止まらずに「飛ばした行なし」として扱う
    assert.strictEqual(context.describeBulkSkipped(null).skipped, 0);
});

check('describeBulkSkipped が、飛ばした行の数と IP を知らせること', () => {
    const one = context.describeBulkSkipped({ status: 'success', skipped: 1, skippedIps: ['192.0.2.4'] });
    assert.strictEqual(one.skipped, 1);
    assert.strictEqual(JSON.stringify(one.ips), JSON.stringify(['192.0.2.4']));
    assert(one.message.includes('1 台'));
    assert(one.message.includes('192.0.2.4'));
    // 多いときは 10 台まで出して、残りは「…ほか」にする
    const ips = Array.from({ length: 12 }, (_, i) => `192.0.2.${i + 1}`);
    const many = context.describeBulkSkipped({ skipped: 12, skippedIps: ips });
    assert(many.message.includes('192.0.2.10'));
    assert(!many.message.includes('192.0.2.11'));
    assert(many.message.includes('…ほか'));
});

// サーバーが飛ばした行の理由 (skippedDetails) を返したときは、IP の横に理由を出す (使えないグループ名など)
check('describeBulkSkipped が、理由 (skippedDetails) があれば IP の横に出すこと', () => {
    const body = {
        skipped: 2, skippedIps: ['192.0.2.4', '192.0.2.5'],
        skippedDetails: [{ ip: '192.0.2.4', reason: 'グループ名「constructor」は使えません' }]
    };
    const result = context.describeBulkSkipped(body);
    assert(result.message.includes('192.0.2.4: グループ名「constructor」は使えません'));
    // 理由の無い行は、IP だけを出す
    assert(result.message.includes('\n192.0.2.5\n') || result.message.includes('\n192.0.2.5'));
    assert(!result.message.includes('192.0.2.5:'));
});

// "constructor" などのグループ名は、画面の内部の表 (オブジェクト) がもともと持っている名前とぶつかり、構成図が描けなくなる
check('getGroupNameError が、使えないグループ名にだけ理由を返すこと', () => {
    for (const name of ['constructor', 'toString', '__proto__', ' valueOf ', 'hasOwnProperty']) {
        assert(context.getGroupNameError(name).includes('使えません'), name);
    }
    // 大文字と小文字は区別する (JavaScript の名前は区別されるので、"Constructor" はぶつからない)
    for (const name of ['Constructor', 'Office', '', null, undefined, 'グループなし']) {
        assert.strictEqual(context.getGroupNameError(name), '', String(name));
    }
});

// 構成図のグループの枠は、サーバーとは配列 [{ name, x, y, w, h }] でやり取りする。
// 大文字と小文字だけが違うグループ名を、別々に保存するため (グループ名をキーにした JSON はサーバーで読めない)
check('groupFramesFromServer が、配列を「グループ名 → 枠」の形に直し、大文字と小文字を区別すること', () => {
    const frames = context.groupFramesFromServer([
        { name: 'Office', x: 0, y: 0, w: 100, h: 50 },
        { name: 'office', x: 5, y: 5, w: 200, h: 80 },
        { x: 1, y: 1, w: 1, h: 1 }
    ]);
    assert.strictEqual(Object.keys(frames).sort().join(','), 'Office,office');
    assert.strictEqual(frames.office.w, 200);
});

check('groupFramesFromServer が、前の形 (グループ名をキーにしたもの) と空の値も読めること', () => {
    assert.strictEqual(context.groupFramesFromServer({ G: { x: 1, y: 2, w: 3, h: 4 } }).G.h, 4);
    assert.strictEqual(JSON.stringify(context.groupFramesFromServer(null)), '{}');
});

check('groupFramesToList が、サーバーへ送る配列に直し、元に戻せること', () => {
    const list = context.groupFramesToList({ Office: { x: 0, y: 0, w: 100, h: 50 }, office: { x: 5, y: 5, w: 200, h: 80 } });
    assert.strictEqual(list.length, 2);
    assert.strictEqual(JSON.stringify(list[1]), JSON.stringify({ name: 'office', x: 5, y: 5, w: 200, h: 80 }));
    assert.strictEqual(context.groupFramesFromServer(list).Office.w, 100);
    assert.strictEqual(context.groupFramesToList({}).length, 0);
});

// ── IP のない機器 (スイッチングハブ・PoE ハブ) ─────────────────────────────
// ハブの id は "hub_" + 16 けたの英数字。サーバーの Test-HubId と同じ形 (tests/Hubs.Tests.ps1 が両方を比べる)
check('isHubId が、ハブの id の形だけを受け付けること', () => {
    assert.strictEqual(context.isHubId('hub_0123456789abcdef'), true);
    for (const v of ['hub_0123456789ABCDEF', 'hub_0123', 'hub-0123456789abcdef', '192.0.2.1', '', null, undefined, 5]) {
        assert.strictEqual(context.isHubId(v), false, String(v));
    }
});

const HUB_A = 'hub_aaaaaaaaaaaaaaaa';
const HUB_B = 'hub_bbbbbbbbbbbbbbbb';

check('resolveParentDeviceIps が、ハブを上の IP の機器に置き換え、輪になっていても止まること', () => {
    const hubs = [{ id: HUB_A, connectedTo: '192.0.2.1' }, { id: HUB_B, connectedTo: HUB_A }];
    assert.strictEqual(context.resolveParentDeviceIps([HUB_B], hubs).join(','), '192.0.2.1');
    assert.strictEqual(context.resolveParentDeviceIps([' 192.0.2.1 ', '', HUB_A, '192.0.2.9'], hubs).join(','), '192.0.2.1,192.0.2.9');
    const loop = [{ id: HUB_A, connectedTo: HUB_B }, { id: HUB_B, connectedTo: HUB_A }];
    assert.strictEqual(context.resolveParentDeviceIps([HUB_A], loop).length, 0);
    assert.strictEqual(context.resolveParentDeviceIps(null, null).length, 0);
});

// 止まった場所の推定: スイッチ (動いている) → ハブ → カメラ 2 台 (どちらも止まっている) なら、ハブが原因の可能性
function hubScenario(statuses, extraDevices = []) {
    const devices = [
        { ip: '192.0.2.1', connectedTo: '' },
        { ip: '192.0.2.11', connectedTo: HUB_A },
        { ip: '192.0.2.12', connectedTo: HUB_A }
    ].concat(extraDevices);
    const hubs = [{ id: HUB_A, connectedTo: '192.0.2.1' }];
    const statusData = {};
    Object.keys(statuses).forEach(ip => { statusData[ip] = { status: statuses[ip] }; });
    return context.computeSuspectedHubs(devices, hubs, statusData);
}

check('computeSuspectedHubs が、下の 2 台がすべて止まり上が動いているハブだけを出すこと', () => {
    assert.strictEqual(hubScenario({ '192.0.2.1': 'Success', '192.0.2.11': 'Failed', '192.0.2.12': 'Offline' }).join(','), HUB_A);
    // 上が注意 (Warning) でも「動いている」とみなす
    assert.strictEqual(hubScenario({ '192.0.2.1': 'Warning', '192.0.2.11': 'Failed', '192.0.2.12': 'Error' }).join(','), HUB_A);
    // 下の 1 台でも動いていれば、ハブは動いている
    assert.strictEqual(hubScenario({ '192.0.2.1': 'Success', '192.0.2.11': 'Failed', '192.0.2.12': 'Success' }).length, 0);
    // 上も止まっていれば、上が原因かもしれないので、ハブとは言えない
    assert.strictEqual(hubScenario({ '192.0.2.1': 'Failed', '192.0.2.11': 'Failed', '192.0.2.12': 'Failed' }).length, 0);
    // 状態がまだ届いていなければ、何も出さない
    assert.strictEqual(context.computeSuspectedHubs([], [{ id: HUB_A, connectedTo: '192.0.2.1' }], null).length, 0);
});

check('computeSuspectedHubs が、数えられる機器が 1 台だけのときと、一時停止中・状態の無い機器を数えないこと', () => {
    // 1 台目が一時停止中なら、数えられるのは 1 台だけになり、推定しない
    const paused = context.computeSuspectedHubs(
        [{ ip: '192.0.2.1' }, { ip: '192.0.2.11', connectedTo: HUB_A, enabled: false }, { ip: '192.0.2.12', connectedTo: HUB_A }],
        [{ id: HUB_A, connectedTo: '192.0.2.1' }],
        { '192.0.2.1': { status: 'Success' }, '192.0.2.11': { status: 'Paused' }, '192.0.2.12': { status: 'Failed' } });
    assert.strictEqual(paused.length, 0);
    // 状態の無い機器は数えない (3 台目は状態が無いので、2 台がすべて止まっていれば推定する)
    assert.strictEqual(hubScenario({ '192.0.2.1': 'Success', '192.0.2.11': 'Failed', '192.0.2.12': 'Failed' },
        [{ ip: '192.0.2.13', connectedTo: HUB_A }]).join(','), HUB_A);
});

check('computeSuspectedHubs が、上に機器が登録されていないハブは推定せず、下のハブを通り抜けて数えること', () => {
    const statuses = { '192.0.2.1': { status: 'Success' }, '192.0.2.11': { status: 'Failed' }, '192.0.2.12': { status: 'Failed' } };
    // 親の無いハブは推定しない
    assert.strictEqual(context.computeSuspectedHubs(
        [{ ip: '192.0.2.11', connectedTo: HUB_A }, { ip: '192.0.2.12', connectedTo: HUB_A }],
        [{ id: HUB_A, connectedTo: '' }], statuses).length, 0);
    // スイッチ → ハブ A → ハブ B → カメラ 2 台。A も B も条件に合うので両方を出す
    const both = context.computeSuspectedHubs(
        [{ ip: '192.0.2.1' }, { ip: '192.0.2.11', connectedTo: HUB_B }, { ip: '192.0.2.12', connectedTo: HUB_B }],
        [{ id: HUB_A, connectedTo: '192.0.2.1' }, { id: HUB_B, connectedTo: HUB_A }], statuses);
    assert.strictEqual(both.slice().sort().join(','), [HUB_A, HUB_B].sort().join(','));
    // 輪になったハブのつながりでも止まらない
    const loop = context.computeSuspectedHubs([], [{ id: HUB_A, connectedTo: HUB_B }, { id: HUB_B, connectedTo: HUB_A }], statuses);
    assert.strictEqual(loop.length, 0);
});

check('createHubNodeSvg が、名前の特殊な文字を置き換え、原因の可能性のときだけ「原因の可能性」と書くこと', () => {
    fakeTheme = 'night';
    const normal = context.createHubNodeSvg('<b>&"', 'poe', false);
    assert(normal.includes('&lt;b&gt;&amp;&quot;'), normal);
    assert(!normal.includes('<b>'));
    assert(normal.includes('PoE ハブ'));
    assert(normal.includes('見張りなし'));
    assert(!normal.includes('原因の可能性'));
    const suspected = context.createHubNodeSvg('A', 'switch', true);
    assert(suspected.includes('原因の可能性'));
    assert(suspected.includes('スイッチングハブ'));
    // 知らない種類は「スイッチングハブ」として出す
    assert.strictEqual(context.getHubKindLabel('router'), 'スイッチングハブ');
});

check('createHubNodeSvg が、PoE+ ハブを見分けられる絵にし、ポート数を決めたハブには使用数を出すこと', () => {
    assert.strictEqual(context.getHubKindLabel('poeplus'), 'PoE+ ハブ');
    const poePlus = context.createHubNodeSvg('A', 'poeplus', false, 5, 8);
    assert(poePlus.includes('PoE+ ハブ ・ 5/8'), poePlus);
    // 「+」のしるし (縦と横の線) が PoE ハブには無く、PoE+ ハブにだけある
    assert(poePlus.includes('M27 3 V11 M23 7 H31'));
    assert(!context.createHubNodeSvg('A', 'poe', false).includes('M27 3 V11'));
    // ポート数を決めていなければ、数は出さない
    assert(!context.createHubNodeSvg('A', 'poe', false, 3, null).includes('3/'));
    // ポート数を超えているときは赤で出す (夜のテーマの赤 #f87171)
    const over = context.createHubNodeSvg('A', 'switch', false, 9, 8);
    assert(/fill="#f87171"[^>]*>スイッチングハブ ・ 9\/8/.test(over), over);
});

// ポートの数え方: 上の機器への線 (ハブの親の数) + 下の機器やハブからの線 (このハブを親にしているものの数)
check('countHubPortsUsed が、上の線と下の線を合わせて数え、つなぎ直す機器は数えないこと', () => {
    const devices = [
        { ip: '192.0.2.1' },
        { ip: '192.0.2.11', connectedTo: HUB_A },
        { ip: '192.0.2.12', connectedTo: `${HUB_A},192.0.2.1`, enabled: false }   // 一時停止中でもケーブルはつながっているので数える
    ];
    const hubs = [{ id: HUB_A, connectedTo: '192.0.2.1' }, { id: HUB_B, connectedTo: HUB_A }];
    assert.strictEqual(context.countHubPortsUsed(HUB_A, devices, hubs), 4);              // 上 1 + 下 3 (機器 2・ハブ 1)
    assert.strictEqual(context.countHubPortsUsed(HUB_A, devices, hubs, '192.0.2.11'), 3);
    assert.strictEqual(context.countHubPortsUsed(HUB_A, devices, hubs, '', 0), 3);        // 親の数を 0 として数える
    assert.strictEqual(context.countHubPortsUsed(HUB_B, devices, hubs), 1);
});

check('getHubLinkPortError が、ポート数を決めたハブに空きが無いときだけ理由を返すこと', () => {
    const devices = [{ ip: '192.0.2.1' }, { ip: '192.0.2.11', connectedTo: HUB_A }, { ip: '192.0.2.12' }];
    const full = [{ id: HUB_A, name: 'PoE-A', ports: 2, connectedTo: '192.0.2.1' }];   // 上 1 + 下 1 = 2 で満杯
    // 満杯のハブへ、新しくつなぐことはできない
    assert(context.getHubLinkPortError('192.0.2.12', [HUB_A], devices, full).includes('「PoE-A」のポートに空きがありません'));
    // 前からつながっている機器を編集するだけなら断らない
    assert.strictEqual(context.getHubLinkPortError('192.0.2.11', [HUB_A], devices, full), '');
    // ポート数を決めていないハブには上限が無い
    const open = [{ id: HUB_A, name: 'PoE-A', ports: null, connectedTo: '192.0.2.1' }];
    assert.strictEqual(context.getHubLinkPortError('192.0.2.12', [HUB_A], devices, open), '');
    // つなぐ側がハブなら、そのハブ自身のポートも確かめる (下に 2 本つながった 2 ポートのハブに、上の線は足せない)
    const selfFull = [{ id: HUB_B, name: 'SW-B', ports: 2, connectedTo: '' }];
    const below = [{ ip: '192.0.2.21', connectedTo: HUB_B }, { ip: '192.0.2.22', connectedTo: HUB_B }, { ip: '192.0.2.1' }];
    assert(context.getHubLinkPortError(HUB_B, ['192.0.2.1'], below, selfFull).includes('「SW-B」'));
    assert.strictEqual(context.getHubLinkPortError(HUB_B, [], below, selfFull), '');
});

// ── リンク追加で、上下を決める処理 (planTopologyLink) ──
// 5 ポートのハブ・スイッチ・カメラ 6 台の見本。線を引いたつもりで一覧を書き換えながら確かめる
function makeLinkWorld(ports) {
    const world = {
        devices: [{ ip: '192.0.2.1', name: 'SW', image: 'router', connectedTo: '' }]
            .concat([1, 2, 3, 4, 5, 6].map(n => ({ ip: `192.0.2.1${n}`, name: `CAM${n}`, image: 'camera', connectedTo: '' }))),
        hubs: [{ id: HUB_A, name: 'HUB', kind: 'poe', ports, connectedTo: '' }]
    };
    world.all = () => world.devices.concat(world.hubs);
    world.find = id => world.all().find(x => (x.ip || x.id) === id);
    world.plan = (from, to) => context.planTopologyLink(from, to, world.devices, world.hubs);
    // 線を引く。引けたら一覧に反映して '' を、引けなければ理由を返す
    world.draw = (from, to) => {
        const plan = world.plan(from, to);
        if (!plan.error) world.find(plan.childId).connectedTo = plan.parents.join(',');
        return plan.error;
    };
    world.links = () => world.all().flatMap(x => (x.connectedTo || '').split(',').filter(Boolean).map(p => `${x.name}<${world.find(p).name}`)).sort().join(' ');
    return world;
}

// 以前は、ハブから線を引くと機器がハブの「上」になり、3 本ほどで頭打ちになって、次の線を引くたびに前の線が消えていた (2026-11-30 修正)
check('planTopologyLink で、ハブのポート数まで線を引けて、どの線も消えないこと (引く向きは関係ない)', () => {
    const expected = 'CAM1<HUB CAM2<HUB CAM3<HUB CAM4<HUB HUB<SW';
    const cams = ['192.0.2.11', '192.0.2.12', '192.0.2.13', '192.0.2.14'];
    const outward = makeLinkWorld(5);   // 上から下へ引く (報告のあった引き方)
    assert.strictEqual(outward.draw('192.0.2.1', HUB_A), '');
    cams.forEach(ip => assert.strictEqual(outward.draw(HUB_A, ip), ''));
    assert.strictEqual(outward.links(), expected);
    const inward = makeLinkWorld(5);    // 下から上へ引く
    assert.strictEqual(inward.draw(HUB_A, '192.0.2.1'), '');
    cams.forEach(ip => assert.strictEqual(inward.draw(ip, HUB_A), ''));
    assert.strictEqual(inward.links(), expected);
    // 6 本目は、空きが無いことを知らせて断り、今ある線は 1 本も変わらない
    for (const w of [outward, inward]) {
        assert(w.draw(HUB_A, '192.0.2.15').includes('「HUB」のポートに空きがありません (5 ポート'));
        assert(w.draw('192.0.2.15', HUB_A).includes('ポートに空きがありません'));
        assert.strictEqual(w.links(), expected);
    }
    // スイッチをつながないときは、カメラだけで 5 台。ポート数を決めていないハブには上限が無い
    const camsOnly = makeLinkWorld(5);
    cams.concat(['192.0.2.15']).forEach(ip => assert.strictEqual(camsOnly.draw(HUB_A, ip), ''));
    assert.strictEqual(camsOnly.links(), 'CAM1<HUB CAM2<HUB CAM3<HUB CAM4<HUB CAM5<HUB');
    const unlimited = makeLinkWorld(null);
    cams.concat(['192.0.2.15', '192.0.2.16', '192.0.2.1']).forEach(ip => assert.strictEqual(unlimited.draw(HUB_A, ip), ''));
    assert.strictEqual(unlimited.links().split(' ').length, 7);
});

check('planTopologyLink が、ハブの上になる機器を正しく選ぶこと', () => {
    const upperOf = (w, from, to) => { const p = w.plan(from, to); return p.error || p.parentId; };
    // ルーター / スイッチとクラウドは、ハブにまだ上の機器が無いときだけ上になる
    for (const image of ['router', 'Router', 'switch', 'cloud']) {
        const w = makeLinkWorld(5);
        w.devices[0].image = image;
        assert.strictEqual(upperOf(w, '192.0.2.1', HUB_A), '192.0.2.1', image);
        assert.strictEqual(upperOf(w, HUB_A, '192.0.2.1'), '192.0.2.1', image);
    }
    // 種類のわからない機器・AP・画像を読み込んだ機器は、通知を止めすぎないよう下にする
    for (const image of ['', undefined, 'ap', 'bridge', 'pc', 'server', 'data:image/png;base64,AAAA']) {
        const w = makeLinkWorld(5);
        w.devices[0].image = image;
        assert.strictEqual(upperOf(w, '192.0.2.1', HUB_A), HUB_A, String(image));
        assert.strictEqual(upperOf(w, HUB_A, '192.0.2.1'), HUB_A, String(image));
    }
    // ハブに上の機器があれば、2 台目のルーター / スイッチは下になる
    const second = makeLinkWorld(5);
    second.devices.push({ ip: '192.0.2.2', name: 'SW2', image: 'router', connectedTo: '' });
    second.draw('192.0.2.1', HUB_A);
    assert.strictEqual(upperOf(second, HUB_A, '192.0.2.2'), HUB_A);
    // すでにハブの上のほうにいる機器は、下にすると輪になるので上にする (種類が何でも)。下のほうにいる機器は下のまま
    const ring = makeLinkWorld(5);
    ring.hubs.push({ id: HUB_B, name: 'HUB-B', kind: 'switch', ports: null, connectedTo: HUB_A });
    ring.find(HUB_A).connectedTo = '192.0.2.11';
    ring.find('192.0.2.1').connectedTo = HUB_B;
    assert.strictEqual(upperOf(ring, HUB_B, '192.0.2.11'), '192.0.2.11');
    assert.strictEqual(upperOf(ring, '192.0.2.1', HUB_A), HUB_A);
});

check('planTopologyLink が、ハブどうしの上下を決めること', () => {
    const make = (a, b) => {
        const w = makeLinkWorld(8);
        w.find(HUB_A).connectedTo = a;
        w.hubs.push({ id: HUB_B, name: 'HUB-B', kind: 'switch', ports: 8, connectedTo: b });
        return w;
    };
    // 上の機器があるほうが上 (引く向きは関係ない)
    assert.strictEqual(make('192.0.2.1', '').plan(HUB_A, HUB_B).parentId, HUB_A);
    assert.strictEqual(make('192.0.2.1', '').plan(HUB_B, HUB_A).parentId, HUB_A);
    assert.strictEqual(make('', '192.0.2.1').plan(HUB_B, HUB_A).parentId, HUB_B);
    // 決まらないときは、引き始めた側が下
    assert.strictEqual(make('', '').plan(HUB_A, HUB_B).parentId, HUB_B);
    assert.strictEqual(make('192.0.2.1', '192.0.2.1').plan(HUB_A, HUB_B).parentId, HUB_B);
    // 間に機器をはさんで上のほうにいるハブは上のまま (逆にすると輪になる)
    const chain = make('', '192.0.2.11');
    chain.find('192.0.2.11').connectedTo = HUB_A;
    assert.strictEqual(chain.plan(HUB_A, HUB_B).parentId, HUB_A);
    assert.strictEqual(chain.plan(HUB_B, HUB_A).parentId, HUB_A);
});

check('planTopologyLink が、上の機器が 2 つあるときは古い線を消さずに断ること', () => {
    const w = makeLinkWorld(5);
    const [a, b, c, d] = ['192.0.2.11', '192.0.2.12', '192.0.2.13', '192.0.2.14'];
    // 機器どうしは、これまでどおり引き始めた側が下
    assert.strictEqual(w.draw(a, b), '');
    assert.strictEqual(w.draw(a, c), '');
    assert.strictEqual(w.links(), 'CAM1<CAM2 CAM1<CAM3');
    const error = w.draw(a, d);
    assert(error.includes('「CAM1」の上の機器は 2 つまでです (今は 「CAM2」と「CAM3」)'), error);
    assert(error.includes('下の機器から上の機器へドラッグ'), error);
    assert.strictEqual(w.links(), 'CAM1<CAM2 CAM1<CAM3');
    // 2 つ埋まっている機器は、ハブの下にも足せない (向きの説明は、向きで決めたときだけ出す)
    const hubError = w.draw(HUB_A, a);
    assert(hubError.includes('「CAM1」の上の機器は 2 つまで') && !hubError.includes('ドラッグ'), hubError);
    // 一時停止中の親は、線が描かれなくても登録があるので数える
    w.find(b).enabled = false;
    assert(w.draw(a, d).includes('2 つまで'));
    // 登録の無い親は、線が描かれず利用者が外せないので数えず、保存するときにも残さない
    w.find(d).connectedTo = '198.51.100.1,192.0.2.13';
    const plan = w.plan(d, b);
    assert.strictEqual(plan.error, '');
    assert.strictEqual(plan.parents.join(','), '192.0.2.13,192.0.2.12');
    // 間違った登録 (ハブの上が 2 つとも埋まっている) でも、機器はハブの下に足せる
    const wrong = makeLinkWorld(5);
    wrong.find(HUB_A).connectedTo = `${a},${b}`;
    assert.strictEqual(wrong.draw(HUB_A, c), '');
    assert.strictEqual(wrong.links(), 'CAM3<HUB HUB<CAM1 HUB<CAM2');
});

check('planTopologyLink が、同じ線・同じ機器・登録の無い機器を断り、輪になった登録でも止まらないこと', () => {
    const w = makeLinkWorld(5);
    w.draw(HUB_A, '192.0.2.11');
    // 逆向きに引いても、同じ線とみなす (2 重に登録すると、ポートを 2 つ使ったことになる)
    for (const [from, to] of [[HUB_A, '192.0.2.11'], ['192.0.2.11', HUB_A]]) {
        const again = w.plan(from, to);
        assert(again.already && again.error.includes('すでにつながっています'), again.error);
    }
    assert(w.plan(HUB_A, HUB_A).error.includes('同じ機器'));
    assert(w.plan(HUB_A, '198.51.100.9').error.includes('見つかりません'));
    assert(w.plan(HUB_B, HUB_A).error.includes('見つかりません'));
    const loop = makeLinkWorld(null);
    loop.find('192.0.2.11').connectedTo = '192.0.2.12';
    loop.find('192.0.2.12').connectedTo = '192.0.2.11';
    assert.strictEqual(loop.draw(HUB_A, '192.0.2.11'), '');
});

// 機器をクリックすると、vis-network はその機器につながる線もすべて選んだものとして渡す。
// 以前は線を先に見ていたので、「リンク削除」中にハブをクリックすると、ハブの下の機器の線が消えていた (2026-11-30 修正)
check('unlinkTopologySelection が、機器が選ばれていれば線より先に見て、その機器から上への線だけを外すこと', () => {
    const items = {
        [HUB_A]: { ip: HUB_A, name: 'HUB', connectedTo: '192.0.2.1' },
        '192.0.2.1': { ip: '192.0.2.1', name: 'SW', connectedTo: '' },
        '192.0.2.11': { ip: '192.0.2.11', name: 'CAM1', connectedTo: `${HUB_A},192.0.2.1` }
    };
    const calls = [];
    const toasts = [];
    const box = vm.createContext({
        findTopologyItem: id => items[id] || null,
        unlinkDevice: (item, parentIp) => calls.push(`${item.name}:${parentIp || '(すべて)'}`),
        showToast: (type, title, message) => toasts.push(`${type} ${title} ${message}`)
    });
    vm.runInContext(extractFunction('unlinkTopologySelection'), box);
    const edges = [`edge-192.0.2.11-${HUB_A}`, `edge-${HUB_A}-192.0.2.1`];
    const run = (nodes, edgeIds) => { calls.length = 0; toasts.length = 0; box.unlinkTopologySelection(nodes, edgeIds); return calls.join(' '); };
    // ハブをクリック: 下の CAM1 の線 (edges の 1 本目) ではなく、ハブから上への線を外す
    assert.strictEqual(run([HUB_A], edges), 'HUB:(すべて)');
    assert.strictEqual(run(['192.0.2.11'], [edges[0]]), 'CAM1:(すべて)');
    // 線だけをクリック: その線だけを外す
    assert.strictEqual(run([], [edges[0]]), `CAM1:${HUB_A}`);
    assert.strictEqual(run([], [edges[1]]), 'HUB:192.0.2.1');
    // いちばん上の機器をクリック: 下の機器の線は消さず、外せる線が無いことを知らせる
    assert.strictEqual(run(['192.0.2.1'], edges), '');
    assert(toasts.length === 1 && toasts[0].includes('「SW」'), toasts.join());
    // 何も選ばれていない・登録の無い機器・形の違う線の名前では、何もしない
    for (const args of [[[], []], [undefined, undefined], [['198.51.100.9'], edges], [[], ['edge-x']], [[], ['edge-198.51.100.9-192.0.2.1']]]) {
        assert.strictEqual(run(args[0], args[1]), '');
        assert.strictEqual(toasts.length, 0);
    }
    // 3 か所とも同じ処理を使い、ボタンを押しただけのときは、選ばれている機器の線を外さないこと
    assert(appSource.includes('unlinkTopologySelection(params.nodes, params.edges)'));
    assert(appSource.includes('unlinkTopologySelection(nodeId ? [nodeId] : [], edgeId ? [edgeId] : [])'));
    assert(/getSelectedNodes\(\)\.length === 0\) \{\s*unlinkTopologySelection\(\[\], networkInstance\.getSelectedEdges\(\)\);/.test(appSource));
});

// リンク追加の処理 (addEdge) が、上下の決め方を planTopologyLink に任せ、今ある線を消していないこと。
// 文字で探すだけなので、addEdge の書き方を変えたときは、この検査も直すこと
check('リンク追加の処理が、今ある線を消さず、終わったあとも続けて引けるようにしていること', () => {
    const start = appSource.indexOf('addEdge: function(edgeData, callback) {');
    const body = appSource.slice(start, appSource.indexOf('networkInstance = new vis.Network(', start));
    assert(start >= 0 && body.includes('planTopologyLink(edgeData.from, edgeData.to, devices, hubs)'), 'addEdge does not use planTopologyLink');
    assert(!/edgesDataSet\.remove|\.shift\(\)/.test(body), 'addEdge still removes an existing line');
    assert(body.includes('.finally(resumeLinkMode)'), 'addEdge does not resume the link mode after saving');
    assert(/showToast\('error'[^\n]*plan\.error\);\s*resumeLinkMode\(\);/.test(body), 'addEdge does not resume the link mode after a refusal');
    assert(!appSource.includes('送信元から送信先へ') && !indexHtml.includes('送信元から送信先へ'), 'the old guide text is still shown');
});

check('IP のない機器の登録欄の部品が index.html と style.css にあること', () => {
    const ids = ['hub-section', 'manage-hub-list', 'manage-new-hub-btn', 'hub-form', 'hub-id', 'hub-name', 'hub-kind', 'hub-ports',
        'hub-group', 'hub-group-options', 'hub-parent-1', 'hub-parent-2', 'hub-memo', 'hub-submit-btn', 'hub-cancel-btn'];
    for (const id of ids) assert(indexHtml.includes(`id="${id}"`), id);
    // 種類の選択肢が、画面の HUB_KIND_LABELS とそろっていること
    // (const の値は context の項目にならないので、入れ物の中で名前を評価して取り出す)
    const kinds = Object.keys(vm.runInContext('HUB_KIND_LABELS', context));
    assert.strictEqual(kinds.join(','), 'switch,poe,poeplus');
    for (const kind of kinds) assert(indexHtml.includes(`<option value="${kind}">`), kind);
    assert(indexHtml.includes('<option value="poeplus">'));
    assert(styleCss.includes('.hub-section'));
});

check('無線履歴の画面で使う部品が index.html と style.css にあること', () => {
    const ids = ['obr-history-modal', 'obr-history-title', 'obr-history-summary', 'obr-history-message', 'obr-history-content',
        'obr-history-band', 'obr-history-events', 'obr-history-refresh-btn', 'close-obr-history-btn', 'close-obr-history-footer-btn', 'obr-signal-chart', 'obr-rate-chart'];
    for (const id of ids) assert(indexHtml.includes(`id="${id}"`), id);
    assert(styleCss.includes('.obr-history-btn'));
    assert(styleCss.includes('.obr-history-chart'));
});

// 「監視終了＆報告書」: 以前は報告書を開くのと終了を頼むのを同時に行い、タブの準備が遅れると報告書が開けなかった。
// 終了後の「点検報告書を再確認」も、止まったサーバーを開こうとして必ず失敗していた (2026-11-30 修正)
check('describeShutdownResult が、報告書を開けたか・終了できたかに合わせた案内を作ること', () => {
    const run = (reportReady, reportOpened, stopAccepted, sessionName = '20261130_181330') => {
        const r = context.describeShutdownResult({ reportReady, reportOpened, stopAccepted, sessionName });
        return { title: r.title, icon: r.icon, text: r.lines.join('\n') };
    };
    const ok = run(true, true, true);
    assert(ok.title.includes('安全に終了しました') && ok.icon === '✔');
    assert(ok.text.includes('別のタブで開きました') && ok.text.includes('Reports\\20261130_181330'), ok.text);
    // タブを開けなかったときは、ボタンから開けることを案内する
    assert(run(true, false, true).text.includes('「点検報告書を再確認」を押してください'));
    // 報告書を受け取れなかったときは、保存先のファイルを案内し、ボタンは案内しない
    const noReport = run(false, false, true);
    assert(noReport.text.includes('保存されるファイルを開いてください') && !noReport.text.includes('再確認'), noReport.text);
    // 終了の返事が無いときは「安全に終了しました」と書かない
    const noStop = run(true, true, false);
    assert(noStop.icon === '⚠' && !noStop.title.includes('安全に終了') && noStop.text.includes('[Enter]'), noStop.text);
    // フォルダ名がわからないときも、保存先を案内する
    assert(run(true, true, true, '').text.includes('Reports フォルダー'));
});

// 文字で探すだけなので、終了の処理の書き方を変えたときは、この検査も直すこと
check('監視終了の処理が、報告書を受け取ってから終了を頼み、止まったサーバーを開くリンクを残さないこと', () => {
    const start = appSource.indexOf("confirmShutdownBtn.addEventListener('click'");
    const body = appSource.slice(start, appSource.indexOf('async function waitForIperfAndSaveRemoteLog', start));
    const tab = body.indexOf("window.open('', '_blank')");
    const report = body.indexOf("fetch('/api/reports/export'");
    const stop = body.indexOf("fetch('/api/shutdown'");
    assert(start >= 0 && tab > 0 && report > tab && stop > report, 'the order must be: open a tab, get the report, then stop the server');
    // 待つ前にタブを開くこと (待ったあとだと、ブラウザーに止められる)
    assert(body.indexOf('await ') > tab, 'window.open must be called before the first await');
    assert(!/id="overlay-report-link"[^>]*href="\/api\//.test(indexHtml), 'the overlay link still points to the stopped server');
    for (const id of ['shutdown-complete-icon', 'shutdown-complete-title', 'shutdown-complete-message', 'overlay-report-link']) assert(indexHtml.includes(`id="${id}"`), id);
});

// 「画面を閉じても監視を続ける」: 以前は、画面を閉じると監視が終わり、画面からは切り替えられなかった (2026-12-01 修正)
check('describeScreenCloseSetting が、設定に合わせた状態と案内を返すこと', () => {
    const keep = context.describeScreenCloseSetting({ autoShutdownOnDisconnect: false });
    assert(keep.keep === true && keep.locked === false, JSON.stringify(keep));
    assert(keep.note.includes('記録と通知は続きます') && keep.note.includes('Start-Monitor.bat') && keep.note.includes('Enter'), keep.note);
    const end = context.describeScreenCloseSetting({ autoShutdownOnDisconnect: true });
    assert(end.keep === false && end.note.includes('監視も終わります'), JSON.stringify(end));
    // 設定をまだ読めていないときは、標準 (続ける) として出す
    assert(context.describeScreenCloseSetting({}).keep === true);
    // 環境変数で決められているときは、名前を出し、変えられないことを示す
    const locked = context.describeScreenCloseSetting({ autoShutdownOnDisconnect: true, autoShutdownEnvName: 'NETWORK_MONITOR_AUTOSHUTDOWN' });
    assert(locked.locked === true && locked.keep === false && locked.note.includes('NETWORK_MONITOR_AUTOSHUTDOWN') && locked.note.includes('変えられません'), JSON.stringify(locked));
});

check('describeContinuedSession が、続きの監視のときだけ、始めた時刻と経過を案内すること', () => {
    const at = (uptimeSec, sessionTimestamp = '20261130_090503') => context.describeContinuedSession({ uptimeSec, sessionTimestamp });
    // 始めたばかりのときは出さない (Start-Monitor.bat で普通に起動したとき)
    assert.strictEqual(at(0), '');
    assert.strictEqual(at(59), '');
    assert(at(60).includes('11/30 09:05 に始めた監視の続き') && at(60).includes('1 分経過'), at(60));
    assert(at(3 * 3600 + 5 * 60).includes('3 時間 5 分経過'), at(3 * 3600 + 5 * 60));
    assert(at(2 * 86400 + 4 * 3600).includes('2 日 4 時間経過'), at(2 * 86400 + 4 * 3600));
    // 応答の形が違うときは、何も出さない
    for (const bad of [null, undefined, {}, { uptimeSec: 'x', sessionTimestamp: '20261130_090503' }, { uptimeSec: 100 }, { uptimeSec: 100, sessionTimestamp: '<b>' }]) {
        assert.strictEqual(context.describeContinuedSession(bad), '');
    }
});

check('画面を閉じたときの切り替えが、サイドバーにあり、サーバーの返した値に合わせて表示すること', () => {
    const sidebar = indexHtml.slice(indexHtml.indexOf('class="sidebar-actions"'), indexHtml.indexOf('</aside>'));
    for (const id of ['keep-monitoring-row', 'keep-monitoring-toggle-btn']) assert(sidebar.includes(`id="${id}"`), id);
    const start = appSource.indexOf("keepMonitoringToggleBtn.addEventListener('click'");
    const body = appSource.slice(start, appSource.indexOf('// Logging Toggle Button in Sidebar', start));
    assert(start >= 0 && body.includes('(await res.json()).autoShutdownOnDisconnect === true'), 'the shown state must come from the server response');
    // 設定を読み込んだときにも、ボタンの状態を合わせること
    const load = appSource.slice(appSource.indexOf('async function fetchConfig()'));
    assert(load.slice(0, 600).includes('updateKeepMonitoringUI(systemConfig)'));
});
// ── 「設定」の画面 (サイドバーの「⚙️ 設定」) ──
// 2026-12-01 まで、開くボタンが無く、開けても保存するとメールの設定が消える・無期限が 30 日になる、などの不具合があった

// 設定の画面の HTML (次のポップアップの手前まで)
function getSystemConfigHtml() {
    const start = indexHtml.indexOf('id="system-config-modal"');
    const end = indexHtml.indexOf('id="oss-license-modal"');
    assert(start >= 0 && end > start, 'the settings screen was not found in index.html');
    return indexHtml.slice(start, end);
}

check('「設定」のボタンがサイドバーにあり、押すと画面が表示される形になっていること', () => {
    const sidebar = indexHtml.slice(indexHtml.indexOf('class="sidebar-actions"'), indexHtml.indexOf('</aside>'));
    assert(sidebar.includes('id="open-system-config-btn"'), 'the open button is not in the sidebar');
    // style.css の .modal-overlay は標準で display: none。active を付けたときだけ出る (hidden を外すだけでは出ない)
    assert(/\.modal-overlay\s*\{[^}]*display:\s*none/.test(styleCss) && /\.modal-overlay\.active\s*\{[^}]*display:\s*flex/.test(styleCss));
    assert(indexHtml.includes('<div id="system-config-modal" class="modal-overlay">'), 'the modal must not start with class="hidden"');
    const open = extractFunction('openSystemConfigModal');
    assert(open.includes("systemConfigModal.classList.add('active')"));
    assert(extractFunction('closeSystemConfigModal').includes("systemConfigModal.classList.remove('active')"));
    // 開く前に、サーバーの今の設定を読み直すこと。読めないときは開かないこと
    assert(open.indexOf('await fetchConfig()') >= 0 && open.indexOf('await fetchConfig()') < open.indexOf('fillSystemConfigForm()'));
});

check('ポップアップに class="modal-overlay hidden" と書いたものが無いこと (hidden を外しても表示されないため)', () => {
    const bad = (indexHtml.match(/<[^>]*class="[^"]*"[^>]*>/g) || []).filter(tag => /class="[^"]*\bmodal-overlay\b[^"]*\bhidden\b/.test(tag));
    assert.deepStrictEqual(bad, []);
});

check('「設定」の画面の入力欄と、読み込み・保存する項目の一覧がそろっていること', () => {
    const fields = vm.runInContext('SYSTEM_CONFIG_FIELDS', context);
    const ids = (getSystemConfigHtml().match(/<(?:input|select)[^>]*\bid="[^"]+"/g) || []).map(tag => tag.match(/\bid="([^"]+)"/)[1])
        // 対象②は「超高頻度の対象機器」に含めて送る。ファイルの選択は設定の項目ではない
        .filter(id => !['modal-highfreq-target-select-2', 'backup-file-input'].includes(id));
    assert(ids.length > 20, `only ${ids.length} inputs were found`);
    assert.deepStrictEqual(Array.from(fields, f => f.id).sort(), ids.slice().sort());
    for (const f of fields) assert(['int', 'float', 'bool', 'text', 'secret'].includes(f.type) && f.label && f.key, JSON.stringify(f));
    assert.strictEqual(new Set(Array.from(fields, f => f.key)).size, fields.length, 'a key is listed twice');
});

check('数の入力の確かめ: 0 を「値なし」とみなさず、空欄・範囲外・小数を断ること', () => {
    const ok = (text, min, max, integer) => assert.strictEqual(context.describeNumberProblem('項目', text, min, max, integer), '', `${text} must be accepted`);
    const ng = (word, text, min, max, integer) => {
        const message = context.describeNumberProblem('項目', text, min, max, integer);
        assert(message.includes('「項目」') && message.includes(word), `${JSON.stringify(text)} -> ${message}`);
    };
    ok('0', 0, 365, true);      // 保持日数の「無期限」
    ok('0', 0, 1, false);       // 音量 0
    ok('1', 1, 20, true); ok('20', 1, 20, true); ok(' 5 ', 1, 20, true); ok('12.5', 0.1, 100, false); ok('2000', null, null, true);
    for (const text of ['', '   ', 'abc', '１０', 'Infinity', null, undefined]) ng('数を入力', text, 0, 100, true);
    ng('1〜20', '21', 1, 20, true); ng('1〜20', '0', 1, 20, true); ng('0〜365', '-5', 0, 365, true);
    ng('0.1 以上', '0', 0.1, null, false); ng('100 以下', '101', null, 100, false);
    ng('小数を使わず', '10.5', 1, 9999, true);
});

// 設定の画面の値 (すべて正しい状態) を作る。changes で一部だけ変える
function makeConfigForm(changes) {
    return Object.assign({
        pollInterval: '1000', highFreqTargetIps: '', pingDataSize: '1', latencyThreshMs: '100', outageThresh1Ms: '600', outageThresh2Ms: '5000',
        bwThreshMbps: '10', latencyWarningMs: '80', consecutiveFailThresh: '2', lossWarningThreshPercent: '5', jitterWarningThreshMs: '20',
        enableParentSuppression: true, soundEnabled: true, soundVolume: '0.5', webhookEnabled: true, webhookUrl: 'https://hooks.example.test/x',
        webhookOfflineOnly: true, emailEnabled: true, smtpHost: 'mail.example.test', smtpPort: '587', smtpSsl: true, smtpUser: 'u',
        smtpPass: '********', smtpFrom: 'f@example.test', smtpTo: 't@example.test', logRetentionDays: '30'
    }, changes);
}
function buildChanges(changes, baseChanges) {
    const fields = vm.runInContext('SYSTEM_CONFIG_FIELDS', context);
    const limits = { logRetentionDays: { min: 0, max: 365 }, soundVolume: { min: 0, max: 1 }, consecutiveFailThresh: { min: 1, max: 20 }, smtpPort: { min: 1, max: 65535 } };
    // 別の実行環境 (vm) で作られた値なので、JSON にしてから比べる
    return JSON.parse(JSON.stringify(context.buildSystemConfigChanges(fields, makeConfigForm(baseChanges), makeConfigForm(Object.assign({}, baseChanges, changes)), limits)));
}

check('「設定」の保存: 変えた項目だけを、正しい型で送ること', () => {
    assert.deepStrictEqual(buildChanges({}), { payload: {}, problems: [] });
    // 触っていないメールの設定・パスワードの伏せ字・監視頻度は送らない
    assert.deepStrictEqual(buildChanges({ latencyWarningMs: '95' }), { payload: { latencyWarningMs: 95 }, problems: [] });
    assert.deepStrictEqual(buildChanges({ logRetentionDays: '0', soundVolume: '0' }).payload, { soundVolume: 0, logRetentionDays: 0 });
    assert.deepStrictEqual(buildChanges({ lossWarningThreshPercent: '12.5', soundEnabled: false }).payload, { lossWarningThreshPercent: 12.5, soundEnabled: false });
    assert.deepStrictEqual(buildChanges({ smtpTo: '  a@example.test, b@example.test  ' }).payload, { smtpTo: 'a@example.test, b@example.test' });
    // パスワードは、前後の空白も含めてそのまま送る
    assert.deepStrictEqual(buildChanges({ smtpPass: ' p w ' }).payload, { smtpPass: ' p w ' });
    assert.deepStrictEqual(buildChanges({ smtpPass: '' }).payload, { smtpPass: '' });
});

check('「設定」の保存: 開いたときから範囲外の値でも、触っていなければ、ほかの項目を保存できること', () => {
    const result = buildChanges({ latencyWarningMs: '95' }, { logRetentionDays: '730', consecutiveFailThresh: '99' });
    assert.deepStrictEqual(result, { payload: { latencyWarningMs: 95 }, problems: [] });
});

check('「設定」の保存: 範囲外の値と、送り先の無い通知を断ること', () => {
    const keys = (changes, baseChanges) => buildChanges(changes, baseChanges).problems.map(p => p.key);
    assert.deepStrictEqual(keys({ consecutiveFailThresh: '50', logRetentionDays: '' }), ['consecutiveFailThresh', 'logRetentionDays']);
    assert.deepStrictEqual(keys({ smtpPort: '70000' }), ['smtpPort']);
    const off = { webhookEnabled: false, webhookUrl: '', emailEnabled: false, smtpHost: '', smtpTo: '' };
    assert.deepStrictEqual(keys({ webhookEnabled: true }, off), ['webhookUrl']);
    assert.deepStrictEqual(keys({ webhookUrl: '   ' }), ['webhookUrl']);
    assert.deepStrictEqual(keys({ webhookUrl: 'hooks.example.test/x' }), ['webhookUrl']);
    assert.deepStrictEqual(keys({ emailEnabled: true }, off), ['smtpHost', 'smtpTo']);
    assert.deepStrictEqual(keys({ smtpTo: '' }), ['smtpTo']);
    // 無効にするなら、送り先は空でよい
    assert.deepStrictEqual(keys({ webhookEnabled: false, webhookUrl: '', emailEnabled: false, smtpHost: '', smtpTo: '' }), []);
    // もともと送り先が無いまま有効になっていても、通知を触っていなければ、ほかの項目の保存は止めない
    assert.deepStrictEqual(keys({ latencyWarningMs: '95' }, { webhookUrl: '', smtpHost: '' }), []);
});

check('保持日数を短くするときだけ、記録を削除する前に確認すること', () => {
    for (const [before, after] of [[30, 7], [0, 7], [0, 365], [90, 89]]) {
        const message = context.describeRetentionWarning(before, after);
        assert(message.includes(`${after} 日より前`) && message.includes('元に戻せません'), `${before} -> ${after}: ${message}`);
    }
    for (const [before, after] of [[30, 30], [30, 90], [30, 0], [0, 0]]) assert.strictEqual(context.describeRetentionWarning(before, after), '', `${before} -> ${after}`);
});

check('「設定」の保存・復元・試聴・手動の削除が、画面の値を食い違わせないこと', () => {
    const start = appSource.indexOf("saveSystemConfigBtn.addEventListener('click'");
    const save = appSource.slice(start, appSource.indexOf('// Modal Email Test Button', start));
    assert(start >= 0 && save.includes('buildSystemConfigChanges('));
    // 保存のあとに読み直さないと、サイドバーの古い値が次の保存で送られ、今の保存が取り消される
    assert(save.indexOf('await fetchConfig()') > save.indexOf("fetch('/api/config'"), 'the config must be read again after saving');
    assert(save.indexOf('describeRetentionWarning(') < save.indexOf("fetch('/api/config'"), 'ask before deleting old records');
    // 控えに戻したあと、開いたままの入力欄も直す
    const rollback = appSource.slice(appSource.indexOf("'🔄 ロールバック完了'"));
    assert(rollback.slice(0, 900).includes('fillSystemConfigForm()'));
    // 試聴で設定を変えない
    const testSound = appSource.slice(appSource.indexOf("btnTestSound.addEventListener('click'"));
    assert(!/systemConfig\.\w+\s*=/.test(testSound.slice(0, testSound.indexOf('});'))));
    // 0 (無期限) を 30 日に変えてしまう書き方が残っていないこと
    const cleanup = appSource.slice(appSource.indexOf("btnManualCleanup.addEventListener('click'"));
    assert(!/parseInt\([^)]*logRetention[^;]*\|\|/.test(cleanup.slice(0, 2500)));
    // サーバーが許可していないモジュールを入れるボタンを置かないこと (押すと必ず失敗する)
    assert(!indexHtml.includes('btn-install-pester') && !appSource.includes('btn-install-pester'));
});

check('iperf のサーバー側ログの保存ボタンが index.html にあること', () => {
    assert(indexHtml.includes('id="iperf-remote-log-btn"'));
    assert(indexHtml.includes('href="/api/iperf/remote-log"'));
});

// 切断のバナーの文言の切り替え (updateOfflineBannerText)。
// この関数は app.js の中の変数 (offlineSinceMs と OFFLINE_ で始まる決まった値) を使うので、
// それらも app.js から取り出し、別の入れ物 (context) で動かす。バナーの文字の欄は偽物を用意する。
check('切断が 1 分続くとバナーが再起動の案内に変わり、再接続で元の文言に戻ること', () => {
    const constLines = appSource.match(/const OFFLINE_\w+ = [^\n]*;/g);
    assert(constLines && constLines.length >= 3, 'OFFLINE_ constants were not found in app.js');
    const textEl = { textContent: '' };
    let now = 1000000;
    const bannerContext = {
        document: { querySelector: (sel) => (sel === '#network-offline-banner .offline-banner-text' ? textEl : null) },
        Date: { now: () => now }
    };
    vm.createContext(bannerContext);
    vm.runInContext([
        'var offlineSinceMs = null;',
        ...constLines,
        extractFunction('updateOfflineBannerText'),
        'function setOfflineSince(v) { offlineSinceMs = v; }',
        'function guidanceMs() { return OFFLINE_GUIDANCE_MS; }'
    ].join('\n'), bannerContext);

    // 切断した直後は「再接続を試行しています」
    bannerContext.setOfflineSince(now);
    bannerContext.updateOfflineBannerText();
    assert(textEl.textContent.includes('再接続を試行'), textEl.textContent);

    // 決まった時間がたつ少し前までは、まだ案内に変えない
    now += bannerContext.guidanceMs() - 1;
    bannerContext.updateOfflineBannerText();
    assert(textEl.textContent.includes('再接続を試行'), textEl.textContent);

    // 決まった時間がたったら、Start-Monitor.bat での起動し直しを案内する
    now += 1;
    bannerContext.updateOfflineBannerText();
    assert(textEl.textContent.includes('Start-Monitor.bat'), textEl.textContent);

    // 再接続したら (offlineSinceMs = null) 元の文言に戻る
    bannerContext.setOfflineSince(null);
    bannerContext.updateOfflineBannerText();
    assert(textEl.textContent.includes('再接続を試行'), textEl.textContent);
});

check('切断のバナーの最初の文言が app.js と index.html で同じであること', () => {
    // 再接続したときに app.js が元の文言へ戻すので、index.html の最初の文言とずれると、戻したときだけ文言が変わってしまう
    const m = appSource.match(/const OFFLINE_TEXT_RETRYING = '([^']*)';/);
    assert(m, 'OFFLINE_TEXT_RETRYING was not found');
    assert(indexHtml.includes(`<span class="offline-banner-text">${m[1]}</span>`), 'index.html banner text differs');
});

// ── 構成図の「機器設定」のパネル ──
// 以前は、パネルに最初から付いている class="hidden" (style.css で display: none !important) を外さず、
// style.display = 'flex' だけで出そうとしていたため、機器をクリックしてもパネルが開かなかった。

// class の付け外しを確かめるための、最小限の偽物の部品
function makeFakeElement(classes) {
    const set = new Set(classes);
    return {
        style: { display: 'none' },
        classList: {
            contains: (c) => set.has(c),
            toggle: (c, force) => { if (force) set.add(c); else set.delete(c); }
        }
    };
}

check('setElementShown が hidden の class を付け外しし、style.display を空に戻すこと', () => {
    const el = makeFakeElement(['upload-container', 'hidden']);
    context.setElementShown(el, true);
    assert.strictEqual(el.classList.contains('hidden'), false);
    assert.strictEqual(el.style.display, '');            // 前に書いた display: none が残ると、class を外しても出てこない
    assert.strictEqual(el.classList.contains('upload-container'), true);
    context.setElementShown(el, false);
    assert.strictEqual(el.classList.contains('hidden'), true);
    context.setElementShown(null, true);                 // 部品が無いときは何もしない (例外にしない)
});

check('keepParentOption が、選択肢に無い一時停止中の親だけを足すこと', () => {
    // new Option(文字, 値) の偽物 (ブラウザの外には Option が無いため)
    context.Option = function (text, value) { this.text = text; this.value = value; };
    const makeSelect = () => ({ options: [{ text: 'なし', value: '' }, { text: 'コアSW (192.0.2.1)', value: '192.0.2.1' }], appendChild(o) { this.options.push(o); } });
    const devices = [{ ip: '192.0.2.1', name: 'コアSW' }, { ip: '192.0.2.50', name: '予備SW', enabled: false }];

    // もう選択肢にある親は足さない
    const sel1 = makeSelect();
    context.keepParentOption(sel1, '192.0.2.1', devices);
    assert.strictEqual(sel1.options.length, 2);
    // 監視中なのに選択肢に無い機器 (編集中の機器自身として外したもの) も足さない
    const sel0 = { options: [{ text: 'なし', value: '' }], appendChild(o) { this.options.push(o); } };
    context.keepParentOption(sel0, '192.0.2.1', devices);
    assert.strictEqual(sel0.options.length, 1);
    // 一時停止中の親は、そのことがわかる文字で足す (足さないと保存したときに親とのつながりが消える)
    const sel2 = makeSelect();
    context.keepParentOption(sel2, '192.0.2.50', devices);
    assert.strictEqual(sel2.options.length, 3);
    assert.strictEqual(sel2.options[2].value, '192.0.2.50');
    assert(sel2.options[2].text.includes('予備SW') && sel2.options[2].text.includes('一時停止中'), sel2.options[2].text);
    // 一覧に無い親 (消したハブや機器) は足さない。足すと、保存したときにもう無い親を書き戻してしまう
    const sel3 = makeSelect();
    context.keepParentOption(sel3, '192.0.2.99', devices);
    context.keepParentOption(sel3, 'hub_0123456789abcdef', devices);
    assert.strictEqual(sel3.options.length, 2);
    // 親が無いときは何もしない
    const sel4 = makeSelect();
    context.keepParentOption(sel4, '', devices);
    assert.strictEqual(sel4.options.length, 2);
});

check('構成図の「機器設定」のパネルに、2 本目の親の欄と見出しの並べ方があること', () => {
    // 2 本目の親の欄が無いと、リンク追加で 2 本目の線を引いた機器を保存したときに、その線が消える
    assert(/id="topology-edit-panel"[\s\S]*?id="topo-connected-to-2"[\s\S]*?id="topo-node-form"|id="topology-edit-panel"[\s\S]*?id="topo-node-form"[\s\S]*?id="topo-connected-to-2"/.test(indexHtml),
        'topo-connected-to-2 is not in the topology edit panel');
    assert(styleCss.includes('.topo-edit-panel .panel-header'));
    // パネルを開く・閉じる処理が、style.display ではなく setElementShown を使っていること
    const openFn = extractFunction('openTopologyEditPanel');
    assert(openFn.includes('setElementShown(panel, true)'), 'openTopologyEditPanel does not use setElementShown');
    assert(openFn.includes('keepParentOption('), 'openTopologyEditPanel does not keep the current parent');
    assert(!/topology-edit-panel'\)\??\.style\.display/.test(appSource), 'topology-edit-panel is still shown or hidden with style.display');
});

// 管理画面の機器の編集欄 (device-form) で、今の親が保存で消えないことを確かめる。
// 以前は親の欄が 1 つだけで 2 本目の親が消え、一時停止中の親も「なし」になって消えていた (2026-11-28 修正)。
// 文字で探すだけなので、関数の名前や変数の名前を変えたときは、この検査も直すこと
check('管理画面の機器の編集欄に 2 本目の親の欄があり、今の親を消さずに入れること', () => {
    // 2 本目の親の欄が、機器の編集欄 (device-form) の中の、1 本目の親の欄と親機器のポートの欄の間にあること
    const formStart = indexHtml.indexOf('<form id="device-form"');
    assert(formStart >= 0, 'device-form is not in index.html');
    const formHtml = indexHtml.slice(formStart, indexHtml.indexOf('</form>', formStart));
    const p1 = formHtml.indexOf('id="dev-parent-ip"');
    const p2 = formHtml.indexOf('id="dev-connected-to-2"');
    const port = formHtml.indexOf('id="dev-uplink-port"');
    assert(p1 >= 0 && p2 > p1 && port > p2, 'dev-connected-to-2 is not between dev-parent-ip and dev-uplink-port in device-form');
    // 編集欄に中身を入れる openDeviceModal が、2 つの欄の両方で一時停止中の親を残すこと
    const openFn = extractFunction('openDeviceModal');
    assert(openFn.includes('keepParentOption(devConn1,'), 'openDeviceModal does not keep the first parent');
    assert(openFn.includes('keepParentOption(devConn2,'), 'openDeviceModal does not keep the second parent');
    // 構成図の右クリックの「機器の編集」も openDeviceModal で中身を入れること
    // (別の入れ方だと、前に編集した機器の SNMP・リモート管理・親の値が残り、保存でその値に上書きしてしまう)
    const ctxStart = appSource.indexOf("ctxEditBtn.addEventListener('click'");
    assert(ctxStart >= 0, 'the right-click edit handler is not found');
    const ctxHandler = appSource.slice(ctxStart, appSource.indexOf('\n    }', ctxStart));
    assert(ctxHandler.includes('openDeviceModal(dev)'), 'the right-click edit does not use openDeviceModal');
    // 「dev-connected-to」という部品は index.html に無いので、そこへ値を入れても親は入らない
    assert(!indexHtml.includes('id="dev-connected-to"'), 'dev-connected-to now exists; check the code that uses devConnectedTo');
    assert(!/\bdevConnectedTo\.value\s*=/.test(appSource), 'a parent is still set through devConnectedTo, which does not exist');
});

// index.html で最初から class="hidden" の部品を、app.js が style.display だけで出そうとしていないかを探す。
// 探し方:
//   1. style.display に none 以外を入れている行を探す (「名前.style.display = 'flex'」の形)。
//   2. その名前を、いちばん近い前の行で「const / let / var 名前 = …」と決めている所を探す
//      (同じ名前 (panel など) が関数ごとに別の部品を指すため、いちばん近いものを使う。前に無ければ後ろを見る)。
//   3. そこで最初から隠してある部品 (getElementById('id')) を入れていて、すぐ前の 3 行に
//      「名前.classList.remove('hidden')」が無ければ、出てこない所として知らせる。
//   getElementById('id').style.display = … と直接書いた行も、同じく知らせる。
// 文字で探すだけなので、別の書き方 (classList.toggle など) で class を外しているときは、この検査を直すこと
check('最初から隠してある部品を、style.display だけで出そうとしている所が無いこと', () => {
    const hiddenIds = new Set();
    for (const tag of indexHtml.match(/<[a-zA-Z][^>]*>/g) || []) {
        const id = (tag.match(/\bid="([^"]+)"/) || [])[1];
        const cls = (tag.match(/\bclass="([^"]*)"/) || [])[1] || '';
        if (id && /(^|\s)hidden(\s|$)/.test(cls)) hiddenIds.add(id);
    }
    assert(hiddenIds.has('topology-edit-panel'), 'the hidden-id scan found nothing (index.html changed?)');
    const lines = appSource.split(/\r?\n/);
    // 名前 → それを決めている行の番号の一覧
    const declarations = new Map();
    lines.forEach((line, i) => {
        for (const m of line.matchAll(/(?:const|let|var)\s+(\w+)\s*=/g)) {
            if (!declarations.has(m[1])) declarations.set(m[1], []);
            declarations.get(m[1]).push(i);
        }
    });
    const hiddenIdIn = (line) => {
        const m = line.match(/getElementById\('([^']+)'\)/g) || [];
        return m.map(s => s.slice(16, -2)).find(id => hiddenIds.has(id)) || '';
    };
    const problems = [];
    lines.forEach((line, i) => {
        // 直接の書き方: document.getElementById('id').style.display = 'flex'
        for (const m of line.matchAll(/getElementById\('([^']+)'\)\??\.style\.display\s*=\s*['"](?!none['"])/g)) {
            if (hiddenIds.has(m[1])) problems.push(`app.js:${i + 1} (${m[1]})`);
        }
        for (const m of line.matchAll(/\b(\w+)\??\.style\.display\s*=\s*['"](?!none['"])/g)) {
            const name = m[1];
            const declLines = declarations.get(name) || [];
            const before = declLines.filter(n => n <= i);
            const declAt = before.length > 0 ? before[before.length - 1] : declLines[0];
            if (declAt === undefined) continue;
            const id = hiddenIdIn(lines[declAt]);
            if (!id) continue;
            const recent = lines.slice(Math.max(0, i - 3), i).join('\n');
            if (!recent.includes(`${name}.classList.remove('hidden')`)) problems.push(`app.js:${i + 1} (${id})`);
        }
    });
    assert.strictEqual(problems.length, 0, problems.join(', '));
});

fs.writeFileSync(resultFile, JSON.stringify(results), 'utf8');
