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
    'countHubPortsUsed', 'getHubLinkPortError',
    // 画面の部品の出し入れと、親の選択肢 (構成図の「機器設定」のパネルで使う)
    'setElementShown', 'keepParentOption'];
// 関数ではない、関数が使う定数。「const 名前 = [ ... ];」の形で取り出して、関数と一緒に読み込む
const TARGET_CONSTANTS = ['RESERVED_GROUP_NAMES'];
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
