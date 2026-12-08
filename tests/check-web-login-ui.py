#!/usr/bin/env python3
"""Exercise production WKWebView login against loopback-only synthetic pages.

Requires Xcode, xcodegen and an available iOS 18+ simulator. No real accounts,
V2EX requests, or private browser captures are used. This is not a full app build.
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
NAV = '<div id="Top"><a class="account-link" href="/member/fixture_user">Account</a></div>'


class FixtureHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        pass  # Do not log request headers, cookies or page data.

    def do_GET(self) -> None:
        parts = urlsplit(self.path)
        scenario = parse_qs(parts.query).get("case", ["same-path"])[0]
        status = 200
        body = NAV
        if parts.path == "/signin":
            if scenario == "same-path":
                change = "document.cookie='PB3_SESSION=fixture;path=/';document.body.innerHTML=" + json.dumps(NAV)
                body = '<form action="/signin"><input type="password"></form>'
                body += '<button type="button" id="complete">Complete fixture login</button>'
                body += '<script>document.getElementById("complete").onclick=function(){' + change + '};</script>'
            elif scenario == "challenge":
                body = '<title>Just a moment...</title><form id="challenge-form"></form>' + NAV
            elif scenario == "two-factor":
                self.send_response(302)
                self.send_header("Location", "/2fa?case=two-factor")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            elif scenario == "content-author":
                body = '<div class="reply_content">' + NAV + '</div>'
        elif parts.path == "/2fa":
            body = NAV + '<form action="/2fa"><input name="code"></form>'
        elif parts.path == "/settings":
            if scenario == "http-error":
                status = 403
            elif scenario == "account-change":
                body = NAV.replace("fixture_user", "other")
            if "PB3_SESSION=fixture" not in self.headers.get("Cookie", ""):
                status = 401
            body += '<section><h1>Settings</h1><p>General settings without a profile form</p></section>'
        else:
            status = 404
            body = "Not found"
        content = ('<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head><body>' + body + '</body></html>').encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        if parts.path == "/signin":
            value = "" if scenario == "same-path" else "fixture"
            self.send_header("Set-Cookie", f"PB3_SESSION={value}; Path=/")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    args = parser.parse_args()
    if shutil.which("xcodegen") is None:
        parser.error("xcodegen is required")
    scratch = str(Path(os.environ["CLAUDE_JOB_DIR"]) / "tmp") if os.environ.get("CLAUDE_JOB_DIR") else None
    server = ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with tempfile.TemporaryDirectory(prefix="web-login-ui-", dir=scratch) as directory:
            work = Path(directory)
            (work / "UITests").mkdir()
            fixtures = ROOT / "tests/fixtures/web-login-ui"
            shutil.copy2(fixtures / "Probe.swift", work / "Probe.swift")
            shutil.copy2(fixtures / "ProbeUITests.swift", work / "UITests/ProbeUITests.swift")
            (work / "ProbeConfig.swift").write_text(f"enum ProbeConfig {{ static let port = {server.server_port} }}\n")
            sources = [str(ROOT / "V2EX/Features/Settings" / name) for name in ["WebLoginView.swift", "WebLoginState.swift"]]
            spec = {
                "name": "WebLoginProbe", "options": {"deploymentTarget": {"iOS": "18.0"}},
                "settings": {"base": {"SWIFT_VERSION": "5.0", "CURRENT_PROJECT_VERSION": "1", "MARKETING_VERSION": "1.0",
                    "CODE_SIGNING_ALLOWED": False, "GENERATE_INFOPLIST_FILE": True, "TARGETED_DEVICE_FAMILY": "1"}},
                "targets": {
                    "WebLoginProbe": {"type": "application", "platform": "iOS", "sources": ["Probe.swift", "ProbeConfig.swift"] + sources,
                        "info": {"path": "Info.plist", "properties": {"NSAppTransportSecurity": {"NSAllowsLocalNetworking": True}}},
                        "settings": {"base": {"PRODUCT_BUNDLE_IDENTIFIER": "local.weblogin.probe", "INFOPLIST_KEY_UILaunchScreen_Generation": True}}},
                    "WebLoginProbeUITests": {"type": "bundle.ui-testing", "platform": "iOS", "sources": ["UITests"],
                        "dependencies": [{"target": "WebLoginProbe"}],
                        "settings": {"base": {"PRODUCT_BUNDLE_IDENTIFIER": "local.weblogin.probe.uitests", "TEST_TARGET_NAME": "WebLoginProbe"}}},
                },
                "schemes": {"WebLoginProbe": {"build": {"targets": {"WebLoginProbe": "all"}},
                    "test": {"targets": ["WebLoginProbeUITests"], "gatherCoverageData": False}}},
            }
            spec_path = work / "project.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            subprocess.run(["xcodegen", "generate", "--spec", str(spec_path), "--project", str(work)], check=True)
            subprocess.run(["xcodebuild", "test", "-project", str(work / "WebLoginProbe.xcodeproj"), "-scheme", "WebLoginProbe",
                "-destination", f"platform=iOS Simulator,id={args.device}", "-derivedDataPath", str(work / "build"),
                "-parallel-testing-enabled", "NO", "-maximum-concurrent-test-simulator-destinations", "1"], check=True)
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


if __name__ == "__main__":
    main()
