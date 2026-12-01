# ==============================================================================
# ConsoleGuard.psm1 - 黒い画面 (PowerShell の画面) が × で閉じられたときに、記録を保存してから終わるための部品
# ==============================================================================
# 【初心者向けの簡単な解説】
# 黒い画面を × で閉じると、Windows は中で動いているプログラムに「閉じます」と知らせ、返事を約 5 秒だけ待ってから止めます。
# この部品は、その知らせを受け取り、残りの記録・統計・点検報告書を保存し終わるまで、返事を待たせます。
#
# 【なぜ必要か】
# 監視画面 (ブラウザー) を閉じても監視は続くので、残った黒い画面を × で閉じて終える人が出ます。
# 何もしないと一瞬で止められ、まだ書いていない最後の約 10 秒の記録と、統計・点検報告書が失われます (2026-12-01 に測って確認)。
#
# 【使い方】 (どちらも Server.ps1)
# 1. キー入力を見張るスレッドが、最初に Install-ConsoleCloseGuard を呼ぶ
# 2. そのスレッドが Test-ConsoleClosing を繰り返し調べ、$true になったら監視を止める
# 3. サーバーの終わりの処理が、保存を済ませてから Complete-ConsoleClose を呼ぶ (ここで Windows に返事が返り、画面が閉じる)
#
# 【変更するときの注意】
# - 約 5 秒という時間は、このプログラムからは延ばせません。終わりの処理に時間のかかることを足すときは、記録の保存より後に置き、
#   × で閉じられたとき ($syncHash.ConsoleClosing) は飛ばしてください。
# - Ctrl+C などは扱いません (これまでどおり PowerShell に任せます)。
# ==============================================================================

# 【知らせを受け取る小さなクラス】
# なぜ C# か: 知らせは Windows が作った別のスレッドで届く。PowerShell の処理はそのスレッドでは動けないため。
# なぜ関数の中で作るか: モジュールを読み込むだけの場面 (テストなど) で、使わないクラスを作らないようにするため。
# 同じプロセスでは 1 回だけ作る (2 回目からは、すでにあるものを使う)
function Initialize-ConsoleGuardType {
    if ("NdmConsoleGuard" -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @"
using System.Runtime.InteropServices;
using System.Threading;
public static class NdmConsoleGuard {
    private delegate bool HandlerRoutine(int ctrlType);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetConsoleCtrlHandler(HandlerRoutine handler, bool add);
    private static HandlerRoutine handlerRef;   // 使い終わったとみなされて片付けられないように、持っておく
    private static readonly ManualResetEvent finished = new ManualResetEvent(false);
    private static volatile bool closing;
    public static bool Closing { get { return closing; } }
    public static void Finish() { finished.Set(); }
    public static bool Install() {
        if (handlerRef != null) { return true; }
        handlerRef = OnConsoleEvent;
        return SetConsoleCtrlHandler(handlerRef, true);
    }
    // 2 = 黒い画面が閉じられた、5 = サインアウト、6 = PC の終了。それ以外は扱わない
    // 30 秒は、終わりの処理が止まってしまったときの保険 (ふつうは Windows が約 5 秒で止める)
    private static bool OnConsoleEvent(int ctrlType) {
        if (ctrlType != 2 && ctrlType != 5 && ctrlType != 6) { return false; }
        closing = true;
        finished.WaitOne(30000);
        return true;
    }
}
"@
}

# 黒い画面が閉じられる知らせを受け取り始める
# 入力: なし  結果: 用意できたら $true (黒い画面が無いときなどは $false)。クラスを作れないときは例外
function Install-ConsoleCloseGuard {
    Initialize-ConsoleGuardType
    return [NdmConsoleGuard]::Install()
}

# 黒い画面が閉じられようとしているか
# 入力: なし  結果: $true / $false。用意していないときは $false
function Test-ConsoleClosing {
    if (-not ("NdmConsoleGuard" -as [type])) { return $false }
    return [NdmConsoleGuard]::Closing
}

# 保存が済んだことを知らせる (待たせていた Windows に返事が返り、プログラムが終わる)
# 入力: なし  結果: なし。閉じられようとしていないとき・用意していないときに呼んでも害はない
function Complete-ConsoleClose {
    if ("NdmConsoleGuard" -as [type]) { [NdmConsoleGuard]::Finish() }
}

Export-ModuleMember -Function Install-ConsoleCloseGuard, Test-ConsoleClosing, Complete-ConsoleClose
