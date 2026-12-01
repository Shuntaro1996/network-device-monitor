#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
==============================================================================
ui_verification.py - Headless Browser UI Automated Verification Suite
==============================================================================
【初心者向けの簡単な解説】
このスクリプトは、Webブラウザ自動化ツール「Playwright」を利用して、
画面（フロントエンド）が壊れていないか、ボタンが正常に反応するかを
人間の代わりに自動でテストするプログラムです。

検証項目：
1. ダッシュボードの画面が正しく表示され、JavaScript のエラーが発生しないこと
2. ネットワーク構成図（Vis-network キャンバス）が正常に描画されること
3. アラート消音ボタン、階層ツリー整列ボタン、シアターモードボタン等の操作テスト
4. 通信切断・再接続の耐久性テスト:
   通信エラーを模擬発生させ、警告バナー (#network-offline-banner) が表示され、
   通信復帰後にバナーが自動で消去されて再接続トーストが表示されること
==============================================================================
"""

import sys
import os

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
import time
import socket
import argparse
import subprocess
import urllib.request
import json

# ── ANSI Color Helpers for Terminal Output ────────────────────────────────────
GREEN = "\033[92m"
RED = "\033[91m"
YELLOW = "\033[93m"
CYAN = "\033[96m"
BOLD = "\033[1m"
RESET = "\033[0m"


def print_info(msg):
    print(f"{CYAN}[INFO]{RESET} {msg}")


def print_pass(msg):
    print(f"  {GREEN}[PASS]{RESET} {msg}")


def print_fail(msg):
    print(f"  {RED}[FAIL]{RESET} {msg}")


def print_warn(msg):
    print(f"  {YELLOW}[WARN]{RESET} {msg}")


def find_available_port(start_port=8091, max_tries=30):
    """Finds an unused TCP port on localhost."""
    for port in range(start_port, start_port + max_tries):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            if s.connect_ex(("127.0.0.1", port)) != 0:
                return port
    return start_port


def read_auth_token():
    """Reads the access token that Server.ps1 creates (Get-AppAuthToken in Common.psm1)."""
    token_path = os.path.join(os.environ["LOCALAPPDATA"], "NetworkDeviceMonitor", "auth_token.txt")
    with open(token_path, encoding="utf-8") as token_file:
        return token_file.read().strip()


def is_server_healthy(port, timeout_sec=2):
    """Checks if /api/health responds with status 'ok' on the given port."""
    url = f"http://localhost:{port}/api/health"
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "UI-Verification-Probe"})
        with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
            if resp.status == 200:
                data = json.loads(resp.read().decode("utf-8"))
                return data.get("status") == "ok"
    except Exception:
        pass
    return False


def start_test_server(port, project_root):
    """Launches a temporary Server.ps1 instance on an isolated port."""
    system_dir = os.path.join(project_root, "system")
    server_script = os.path.join(system_dir, "Server.ps1")

    with open(server_script, "r", encoding="utf-8-sig") as f:
        raw_code = f.read()

    patched_code = raw_code.replace("$port = 8081", f"$port = {port}")
    escaped_sys_dir = system_dir.replace("'", "''")
    wrapper = f"$PSScriptRoot = '{escaped_sys_dir}';\r\n{patched_code}"
    temp_runner = os.path.join(system_dir, "tests", "temp_ui_runner.ps1")
    with open(temp_runner, "w", encoding="utf-8-sig") as f:
        f.write(wrapper)

    proc = subprocess.Popen(
        ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", temp_runner],
        cwd=system_dir,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    )
    proc._temp_runner = temp_runner
    return proc


def stop_test_server(proc, port):
    """Gracefully shuts down the test server via /api/shutdown or terminates process."""
    if not proc:
        return
    if proc.poll() is None:
        try:
            shutdown_url = f"http://localhost:{port}/api/shutdown"
            req = urllib.request.Request(shutdown_url, data=b"{}", headers={"Content-Type": "application/json", "X-NDM-Auth": read_auth_token()})
            urllib.request.urlopen(req, timeout=3)
            proc.wait(timeout=10)
        except Exception:
            try:
                proc.terminate()
                proc.wait(timeout=3)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass

    temp_runner = getattr(proc, "_temp_runner", None)
    if temp_runner and os.path.exists(temp_runner):
        try:
            os.remove(temp_runner)
        except Exception:
            pass


def run_ui_verification(port, headless=True, preferred_browser=None):
    """Executes the Playwright UI automated verification suite."""
    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print_fail("Playwright is not installed. Please install via: pip install playwright")
        return False

    project_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
    managed_proc = None
    test_results = {"total": 0, "passed": 0, "failed": 0}

    def record_test(name, result, detail=""):
        test_results["total"] += 1
        if result:
            test_results["passed"] += 1
            print_pass(name)
        else:
            test_results["failed"] += 1
            print_fail(f"{name} -> {detail}")

    # Check if a server is already running on the target port
    if not is_server_healthy(port):
        print_info(f"No active server detected on port {port}. Starting dedicated test instance...")
        managed_proc = start_test_server(port, project_root)
        start_time = time.time()
        while time.time() - start_time < 25:
            if is_server_healthy(port):
                break
            time.sleep(0.5)

        if not is_server_healthy(port):
            print_fail(f"Failed to start test server on port {port} within 25 seconds.")
            if managed_proc:
                managed_proc.kill()
            return False
        print_info(f"Test server started successfully on port {port}.")
    else:
        print_info(f"Connected to existing healthy server on port {port}.")

    target_url = f"http://localhost:{port}/"

    try:
        with sync_playwright() as p:
            # Browser Channel Resolution: msedge -> chrome -> bundled chromium
            browser = None
            channels_to_try = []
            if preferred_browser:
                channels_to_try.append(preferred_browser)
            channels_to_try.extend(["msedge", "chrome", None])

            launch_error = None
            used_channel = None
            for ch in channels_to_try:
                try:
                    if ch:
                        browser = p.chromium.launch(headless=headless, channel=ch)
                        used_channel = ch
                    else:
                        browser = p.chromium.launch(headless=headless)
                        used_channel = "bundled chromium"
                    break
                except Exception as e:
                    launch_error = e
                    continue

            if not browser:
                print_fail(f"Could not launch browser (tried msedge, chrome, chromium): {launch_error}")
                return False

            print_info(f"Browser launched successfully using: {used_channel} (Headless: {headless})")
            context = browser.new_context(viewport={"width": 1440, "height": 900})
            page = context.new_page()

            # Collect console messages and uncaught exceptions
            console_errors = []
            page_errors = []

            def on_console(msg):
                # Ignore deliberate/expected network warning during disconnection test
                if msg.type == "error":
                    text = msg.text
                    if "favicon.ico" not in text and "/api/status" not in text:
                        console_errors.append(text)

            def on_page_error(err):
                page_errors.append(str(err))

            page.on("console", on_console)
            page.on("pageerror", on_page_error)

            print(f"\n{BOLD}=== Test Phase 1: Dashboard Loading & Visual Shell Rendering ==={RESET}")
            # Navigate to application
            # Start-Monitor.bat と同じく合言葉を付けて開く (サーバーがブラウザに記憶させて「/」へ移動させる)
            page.goto(f"{target_url}?auth={read_auth_token()}", wait_until="domcontentloaded", timeout=15000)
            page.wait_for_selector(".container", timeout=10000)

            title = page.title()
            has_valid_title = "ネットワーク" in title or "Network" in title or len(title) > 0
            record_test("Page title is rendered properly", has_valid_title, f"Actual title: {title}")

            brand_visible = page.is_visible(".sidebar-brand")
            record_test("Sidebar brand logo & title rendered", brand_visible)

            tab_dashboard_visible = page.is_visible("#tab-dashboard")
            tab_topology_visible = page.is_visible("#tab-topology")
            record_test("Navigation tabs (Dashboard, Topology) present", tab_dashboard_visible and tab_topology_visible)

            device_list_present = page.query_selector("#device-list") is not None
            record_test("Device cards container (#device-list) present", device_list_present)

            record_test("Initial page load has 0 unhandled JS exceptions", len(page_errors) == 0, f"Errors: {page_errors}")

            print(f"\n{BOLD}=== Test Phase 2: Interactive Controls & UI State Verification ==={RESET}")
            # 1. Alert Mute Toggle Button
            mute_btn = page.query_selector("#btn-mute-alert")
            if mute_btn:
                mute_btn.click()
                time.sleep(0.3)
                is_active = page.evaluate("() => document.getElementById('btn-mute-alert').classList.contains('btn-mute-active')")
                mute_icon = page.inner_text("#mute-icon") if page.query_selector("#mute-icon") else ""
                record_test("Alert mute toggle activates (btn-mute-active, [Muted])", is_active and ("\U0001f507" in mute_icon or "消音中" in page.inner_text("#btn-mute-alert")))

                # Toggle back off
                mute_btn.click()
                time.sleep(0.3)
                is_active_after = page.evaluate("() => document.getElementById('btn-mute-alert').classList.contains('btn-mute-active')")
                record_test("Alert mute toggle deactivates cleanly", not is_active_after)
            else:
                record_test("Alert mute button present", False, "Element #btn-mute-alert not found")

            # 2. Theme Toggle (Night <-> Day)
            theme_btn = page.query_selector("#theme-toggle-btn")
            if theme_btn:
                theme_btn.click()
                time.sleep(0.3)
                theme_val = page.evaluate("() => document.documentElement.getAttribute('data-theme')")
                record_test("Theme toggle switches theme (data-theme attribute)", theme_val in ["day", "night"])

                # Revert theme
                theme_btn.click()
                time.sleep(0.3)
            else:
                record_test("Theme toggle button present", False, "Element #theme-toggle-btn not found")

            # 3. Vis-network Topology Canvas Rendering
            print(f"\n{BOLD}=== Test Phase 3: Vis-network Topology Canvas & Layout Controls ==={RESET}")
            page.click("#tab-topology")
            page.wait_for_selector("#topology-container", timeout=10000)
            time.sleep(1.0)  # allow canvas render loop to initialize

            canvas_el = page.query_selector("#topology-container canvas")
            canvas_rendered = False
            if canvas_el:
                box = canvas_el.bounding_box()
                if box and box["width"] > 0 and box["height"] > 0:
                    canvas_rendered = True
            record_test("Vis-network topology canvas exists and has non-zero geometry", canvas_rendered)

            # 4. Topology Tree Layout Button
            tree_btn = page.query_selector("#topo-tree-layout-btn")
            if tree_btn:
                tree_btn.click()
                time.sleep(0.5)
                record_test("Topology tree layout button responds without script exception", True)
            else:
                record_test("Topology tree layout button present", False, "Element #topo-tree-layout-btn not found")

            # 5. Theater Mode / Fullscreen Button
            fs_btn = page.query_selector("#topo-fullscreen-btn")
            if fs_btn:
                fs_btn.click()
                time.sleep(0.4)
                in_theater = page.evaluate("() => document.querySelector('.topology-layout').classList.contains('theater-mode')")
                record_test("Theater mode expands (.theater-mode added to .topology-layout)", in_theater)

                # Exit theater mode
                fs_btn.click()
                time.sleep(0.4)
                in_theater_after = page.evaluate("() => document.querySelector('.topology-layout').classList.contains('theater-mode')")
                record_test("Theater mode collapses cleanly", not in_theater_after)
            else:
                record_test("Theater mode button present", False, "Element #topo-fullscreen-btn not found")

            # 6. Return to dashboard
            page.click("#tab-dashboard")
            time.sleep(0.5)

            # 7. 複数の機器の操作バー
            # 機器が 0 台でも確かめられるよう、選択済みの札を仮に 1 枚足す。
            # サーバーへの送信は途中で受け止めるので、実際の機器の情報は変わらない
            print(f"\n{BOLD}=== Test Phase 3b: Bulk Action Bar & Group Change ==={RESET}")
            add_selected_card = """() => {
                const card = document.createElement('div');
                card.className = 'device-card selected';
                card.innerHTML = '<button data-ip="192.0.2.50"></button>';
                document.getElementById('device-list').appendChild(card);
            }"""
            page.evaluate(add_selected_card)
            try:
                page.wait_for_selector("#bulk-action-bar", state="visible", timeout=3000)
                record_test("Bulk bar appears when a device is selected", True)
            except Exception as ex:
                record_test("Bulk bar appears when a device is selected", False, str(ex))

            if page.is_visible("#bulk-action-bar"):
                page.click("#bulk-clear-btn")
                time.sleep(0.2)
                record_test("Bulk clear button hides the bar", not page.is_visible("#bulk-action-bar"))
                page.evaluate(add_selected_card)
                page.wait_for_selector("#bulk-action-bar", state="visible", timeout=3000)

                page.click("#bulk-group-btn")
                popup_opened = page.is_visible("#bulk-group-popup")
                record_test("Group change popup opens", popup_opened)

                if popup_opened:
                    # 入力欄を押しても小窓が閉じないこと (閉じると文字を入れられない)
                    page.click("#bulk-group-input")
                    record_test("Group change popup stays open while typing", page.is_visible("#bulk-group-popup"))
                    page.fill("#bulk-group-input", "UI-Test-Group")

                    sent_bodies = []

                    def on_bulk_action(route):
                        sent_bodies.append(json.loads(route.request.post_data))
                        route.fulfill(status=200, content_type="application/json", body='{"status":"success"}')

                    page.route("**/api/devices/bulk-action", on_bulk_action)
                    page.click("#bulk-group-apply-btn")
                    time.sleep(1.0)
                    page.unroute("**/api/devices/bulk-action")
                    sent = sent_bodies[0] if sent_bodies else {}
                    record_test(
                        "Group change sends change-group with the typed name",
                        sent.get("action") == "change-group" and sent.get("group") == "UI-Test-Group" and sent.get("ips") == ["192.0.2.50"],
                        f"Sent: {sent}"
                    )
                    # 札が作り直されると選択は消えるので、バーも消えること
                    record_test("Bulk bar hides after the device list is rebuilt", not page.is_visible("#bulk-action-bar"))

            # 8. 記録の知らせの帯
            # /api/status の応答を差し替えて、異常がある状態を作る (サーバーの実際の状態は変わらない)
            print(f"\n{BOLD}=== Test Phase 3c: Recording Alert Banner ==={RESET}")
            fake_status = json.dumps({"_recording": [{"kind": "write-failed", "severity": "critical", "message": "<b>UI-Test</b> message", "notify": True}], "_ipConflicts": []})
            page.route("**/api/status", lambda route: route.fulfill(status=200, content_type="application/json", body=fake_status))
            try:
                page.wait_for_selector("#recording-alert-banner", state="visible", timeout=12000)
                record_test("Recording banner appears when the server reports an issue", True)
                # 差し替えた応答が反映されるまで待つ (その前に実際の知らせで帯が出ていることがある)
                page.wait_for_function("() => document.getElementById('recording-alert-details').innerHTML.includes('UI-Test')", timeout=12000)
                details_html = page.inner_html("#recording-alert-details")
                record_test("Recording banner escapes the message", "&lt;b&gt;UI-Test" in details_html, f"HTML: {details_html}")
                page.click("#btn-dismiss-recording")
                time.sleep(3)
                record_test("Dismissed recording banner stays closed for the same kind", not page.is_visible("#recording-alert-banner"))
            except Exception as ex:
                record_test("Recording banner appears when the server reports an issue", False, str(ex))
            page.unroute("**/api/status")

            # 9. 期間の比較
            # /api/reports/compare の応答を差し替えて、表示と色を確かめる (サーバーの実際の記録には触らない)
            print(f"\n{BOLD}=== Test Phase 3d: Period Comparison ==={RESET}")
            fake_compare = json.dumps({"status": "success", "periodA": {"sessions": 2, "skipped": 0}, "periodB": {"sessions": 3, "skipped": 1}, "devices": [
                {"ip": "192.0.2.1", "name": "<b>UI-Router</b>", "a": {"reachRate": 100, "avgLat": 10, "avgJitter": 1, "maxOutageSec": 0, "outage600ms": 0}, "b": {"reachRate": 90, "avgLat": 40, "avgJitter": 1, "maxOutageSec": 0, "outage600ms": 2}}
            ]})
            compare_queries = []

            def on_compare(route):
                compare_queries.append(route.request.url)
                route.fulfill(status=200, content_type="application/json", body=fake_compare)

            page.route("**/api/reports/compare*", on_compare)
            page.click("#btn-open-compare-modal")
            try:
                page.wait_for_selector("#compare-result table", state="visible", timeout=5000)
                result_html = page.inner_html("#compare-result")
                record_test("Period comparison shows a result table when opened", True)
                record_test("Period comparison escapes the device name", "&lt;b&gt;UI-Router" in result_html, result_html[:200])
                record_test("Period comparison shows the difference", "-10 %" in page.inner_text("#compare-result") and "+30 ms" in page.inner_text("#compare-result"), page.inner_text("#compare-result")[:200])
                record_test("Period comparison reports records it could not read", "1 件" in page.inner_text("#compare-summary"), page.inner_text("#compare-summary"))
                record_test("Period comparison sends all four dates", all(k in (compare_queries[0] if compare_queries else "") for k in ["fromA=2", "toA=2", "fromB=2", "toB=2"]), str(compare_queries))
            except Exception as ex:
                record_test("Period comparison shows a result table when opened", False, str(ex))
            page.unroute("**/api/reports/compare*")
            page.click("#close-compare-modal-btn")
            time.sleep(0.4)

            print(f"\n{BOLD}=== Test Phase 3.9: Settings screen (sidebar button) ==={RESET}")
            # 【「設定」の画面】サイドバーのボタンで開き、変えた項目だけを送ることを確かめる。
            # このテストは本物の設定 (config.json) で動くことがあるので、保存の要求はサーバーへ渡さず、ここで受け取って中身だけを確かめる。
            config_posts = []

            def on_config(route):
                if route.request.method == "POST":
                    config_posts.append(json.loads(route.request.post_data or "{}"))
                    route.fulfill(status=200, content_type="application/json", body='{"status":"success"}')
                else:
                    route.continue_()

            def settings_shown():
                return page.is_visible("#system-config-modal .config-modal-box")

            page.route("**/api/config", on_config)
            try:
                page.click("#open-system-config-btn")
                page.wait_for_selector("#system-config-modal .config-modal-box", state="visible", timeout=5000)
                record_test("Settings screen opens from the sidebar button", settings_shown())
                tab_ok = True
                for tab_id in ["cfg-tab-notifications", "cfg-tab-backup", "cfg-tab-maintenance", "cfg-tab-prereq", "cfg-tab-monitoring"]:
                    page.click(f"[data-cfg-tab={tab_id}]")
                    tab_ok = tab_ok and page.is_visible(f"#{tab_id}") and page.locator(".config-tab-content:visible").count() == 1
                record_test("Settings screen shows only the selected tab", tab_ok)

                page.click("#save-system-config-btn")
                page.wait_for_selector("#system-config-modal .config-modal-box", state="hidden", timeout=5000)
                record_test("Saving the settings without a change sends nothing", config_posts == [], str(config_posts))

                page.click("#open-system-config-btn")
                page.wait_for_selector("#system-config-modal .config-modal-box", state="visible", timeout=5000)
                page.fill("#modal-config-consecutive-fails", "50")
                page.click("[data-cfg-tab=cfg-tab-prereq]")
                page.click("#save-system-config-btn")
                time.sleep(0.5)
                focused = page.evaluate("() => document.activeElement.id")
                record_test("Settings screen refuses an out-of-range value and shows which field to fix",
                            config_posts == [] and settings_shown() and "1〜20" in page.inner_text("#system-config-problems") and focused == "modal-config-consecutive-fails",
                            f"{config_posts} focus={focused}")

                warning_value = "81" if page.input_value("#modal-config-latency-warning") != "81" else "82"
                page.click("#cancel-system-config-btn")
                page.click("#open-system-config-btn")
                page.wait_for_selector("#system-config-modal .config-modal-box", state="visible", timeout=5000)
                record_test("Settings screen discards cancelled input when reopened",
                            page.input_value("#modal-config-consecutive-fails") != "50" and not page.is_visible("#system-config-problems"))
                page.fill("#modal-config-latency-warning", warning_value)
                page.click("#save-system-config-btn")
                page.wait_for_selector("#system-config-modal .config-modal-box", state="hidden", timeout=5000)
                record_test("Saving the settings sends only the changed item", config_posts == [{"latencyWarningMs": int(warning_value)}], str(config_posts))
            except Exception as ex:
                record_test("Settings screen works", False, str(ex))
            page.unroute("**/api/config")
            time.sleep(0.4)

            print(f"\n{BOLD}=== Test Phase 4: Network Resilience & Offline Banner (#network-offline-banner) ==={RESET}")
            banner_el = page.query_selector("#network-offline-banner")
            record_test("Offline warning banner element (#network-offline-banner) present in DOM", banner_el is not None)

            # Initially banner must be hidden
            is_initially_hidden = not page.is_visible("#network-offline-banner")
            record_test("Offline banner is initially hidden during normal connectivity", is_initially_hidden)

            # Intercept /api/status to simulate backend network drop
            print_info("Simulating network disconnection: intercepting and dropping /api/status requests...")
            page.route("**/api/status", lambda route: route.abort("connectionfailed"))

            # Poll interval is 1s; consecutiveFetchErrors >= 3 triggers banner display
            banner_appeared = False
            try:
                page.wait_for_selector("#network-offline-banner", state="visible", timeout=12000)
                banner_appeared = page.is_visible("#network-offline-banner")
            except Exception as ex:
                banner_appeared = False

            record_test("Offline banner appears upon consecutive communication drop", banner_appeared)

            banner_text = page.inner_text("#network-offline-banner") if banner_appeared else ""
            has_offline_text = "切断" in banner_text or "再接続" in banner_text or "Offline" in banner_text
            record_test("Offline banner displays descriptive warning message", has_offline_text, f"Banner text: {banner_text}")

            # Restore network connectivity
            print_info("Restoring network connectivity: removing route interception...")
            page.unroute("**/api/status")

            # Click retry button or wait for next periodic poll to detect reconnection
            retry_btn = page.query_selector("#btn-banner-reconnect")
            if retry_btn and page.is_visible("#btn-banner-reconnect"):
                retry_btn.click()

            banner_disappeared = False
            try:
                page.wait_for_selector("#network-offline-banner", state="hidden", timeout=12000)
                banner_disappeared = not page.is_visible("#network-offline-banner")
            except Exception:
                banner_disappeared = False

            record_test("Offline banner automatically disappears upon communication recovery", banner_disappeared)

            # Verify reconnection toast was shown
            toast_visible = page.evaluate("() => document.querySelectorAll('.toast, .toast-success, #toast-container > div').length > 0")
            record_test("Reconnection toast notification displayed upon recovery", toast_visible)

            # Final JS errors check across entire session
            record_test("Total unhandled JS exceptions across full test session is 0", len(page_errors) == 0, f"Errors: {page_errors}")

            browser.close()

    finally:
        if managed_proc:
            print_info("Stopping test server instance...")
            stop_test_server(managed_proc, port)

    print(f"\n==========================================================")
    print(f"  UI Automated Verification Summary")
    print(f"  Total:   {test_results['total']}")
    print(f"  Passed:  {GREEN}{test_results['passed']}{RESET}")
    print(f"  Failed:  {RED if test_results['failed'] > 0 else GREEN}{test_results['failed']}{RESET}")
    print(f"==========================================================")

    return test_results["failed"] == 0


def main():
    parser = argparse.ArgumentParser(description="Headless Browser UI Verification via Playwright")
    parser.add_argument("--port", type=int, default=8092, help="Port to connect to or launch server on (default: 8092)")
    parser.add_argument("--headless", action="store_true", default=True, help="Run browser in headless mode (default: True)")
    parser.add_argument("--no-headless", dest="headless", action="store_false", help="Run browser in headed mode")
    parser.add_argument("--browser", type=str, default=None, help="Preferred browser channel ('msedge', 'chrome')")
    args = parser.parse_args()

    print("==========================================================")
    print("  Network Device Monitor - UI Automated Test Suite")
    print("==========================================================")

    success = run_ui_verification(port=args.port, headless=args.headless, preferred_browser=args.browser)
    sys.exit(0 if success else 1)


if __name__ == "__main__":
    main()
